import CryptoKit
import Foundation
import UIKit

// Связь через ретранслятор (Cloudflare) со сквозным шифрованием — как pc/e2e.py и pc/link.py.
// Ретранслятор видит только шифр; ключ ПК телефон берёт из QR.

/// Что лежит в QR: pult://pair?v=1&u=<relay>&r=<комната>&k=<ключ ПК>&o=<разовый код>&n=<имя ПК>
struct RelayPair: Codable {
    var u: String
    var r: String
    var k: String
    var n: String

    static func parse(_ text: String) -> (RelayPair, otp: String)? {
        guard let c = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              c.scheme == "pult", c.host == "pair" else { return nil }
        var q: [String: String] = [:]
        for it in c.queryItems ?? [] { q[it.name] = it.value ?? "" }
        guard q["v"] == "1", let u = q["u"], u.hasPrefix("wss://"), let r = q["r"], !r.isEmpty,
              let k = q["k"], B64.dec(k)?.count == 32, let o = q["o"], !o.isEmpty else { return nil }
        return (RelayPair(u: u, r: r, k: k, n: q["n"] ?? "ПК"), o)
    }
}

/// Вход по короткому коду с экрана ПК: ретранслятор хранит ссылку сопряжения, зашифрованную ключом из кода.
enum PairCode {
    static let relay = "https://pult-relay.laau-site.workers.dev"
    static let abc = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")

    static func normalize(_ s: String) -> String? {
        var out = ""
        for ch in s.uppercased() {
            if ch == " " || ch == "-" { continue }
            let c: Character = ch == "O" ? "0" : (ch == "I" || ch == "L") ? "1" : ch
            guard abc.contains(c) else { return nil }
            out.append(c)
        }
        return out.count == 10 ? out : nil
    }

    static func fetch(_ input: String) async throws -> String {
        guard let code = normalize(input) else { throw APIError(message: "Код — 10 букв и цифр с экрана компьютера.") }
        let id = SHA256.hash(data: Data(("pult-code-id:" + code).utf8)).map { String(format: "%02x", $0) }.joined()
        let key = SymmetricKey(data: SHA256.hash(data: Data(("pult-code-key:" + code).utf8)))
        var req = URLRequest(url: URL(string: "\(relay)/v1/code/\(id)")!)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
            throw APIError(message: "Код не найден или устарел — покажи на ПК новый.")
        }
        guard let blob = B64.dec(String(decoding: data, as: UTF8.self)),
              let box = try? ChaChaPoly.SealedBox(combined: blob),
              let plain = try? ChaChaPoly.open(box, using: key) else {
            throw APIError(message: "Код не подошёл.")
        }
        return String(decoding: plain, as: UTF8.self)
    }
}

enum B64 {
    static func enc(_ d: Data) -> String {
        d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func dec(_ s: String) -> Data? {
        var t = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while t.count % 4 != 0 { t += "=" }
        return Data(base64Encoded: t)
    }
}

/// Ключи одного подключения: X25519 (стат.+разовые) -> HKDF-SHA256 -> ChaCha20-Poly1305, счётчик в nonce.
/// tx/ntx трогает только очередь отправки, rx/nrx — только цикл чтения, поэтому класс можно передавать между потоками.
final class E2ESession: @unchecked Sendable {
    private let tx: SymmetricKey
    private let rx: SymmetricKey
    private var ntx: UInt64 = 0
    private var nrx: UInt64 = 0

    init(myStatic: Curve25519.KeyAgreement.PrivateKey, pcStatic: Data, myEph: Curve25519.KeyAgreement.PrivateKey,
         pcEph: Data, nPhone: Data, nPc: Data) throws {
        let ss = try myStatic.sharedSecretFromKeyAgreement(with: .init(rawRepresentation: pcStatic))
        let ee = try myEph.sharedSecretFromKeyAgreement(with: .init(rawRepresentation: pcEph))
        var ikm = ss.withUnsafeBytes { Data($0) }
        ikm.append(ee.withUnsafeBytes { Data($0) })
        let okm = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: ikm), salt: nPhone + nPc,
                                         info: Data("pult/1".utf8), outputByteCount: 64)
        let b = okm.withUnsafeBytes { Data($0) }
        tx = SymmetricKey(data: b.prefix(32))      // телефон -> ПК
        rx = SymmetricKey(data: b.suffix(32))      // ПК -> телефон
    }

    private static func nonce(_ i: UInt64) throws -> ChaChaPoly.Nonce {
        var d = Data(count: 4)
        withUnsafeBytes(of: i.bigEndian) { d.append(contentsOf: $0) }
        return try ChaChaPoly.Nonce(data: d)
    }

    func seal(_ obj: [String: Any]) throws -> String {
        let pt = try JSONSerialization.data(withJSONObject: obj)
        let box = try ChaChaPoly.seal(pt, using: tx, nonce: Self.nonce(ntx))
        ntx += 1
        let frame = try JSONSerialization.data(withJSONObject: ["c": B64.enc(box.ciphertext + box.tag)])
        return String(decoding: frame, as: UTF8.self)
    }

    func open(_ frame: String) throws -> [String: Any] {
        guard let o = try JSONSerialization.jsonObject(with: Data(frame.utf8)) as? [String: Any],
              let c = o["c"] as? String, let ct = B64.dec(c), ct.count >= 16 else { throw APIError(message: "Битый кадр") }
        let box = try ChaChaPoly.SealedBox(nonce: Self.nonce(nrx), ciphertext: ct.dropLast(16), tag: ct.suffix(16))
        let pt = try ChaChaPoly.open(box, using: rx)
        nrx += 1
        guard let obj = try JSONSerialization.jsonObject(with: pt) as? [String: Any] else { throw APIError(message: "Битый кадр") }
        return obj
    }
}

/// Одно WebSocket-подключение к ретранслятору. Запросы и поток событий идут по нему вперемешку, по id.
@MainActor
final class RelayConn {
    static let unpaired = "Телефон отвязан на компьютере."
    static let pcAway = "не в сети"

    let pair: RelayPair
    private var otp: String?
    private let sk: Curve25519.KeyAgreement.PrivateKey
    private var ws: URLSessionWebSocketTask?
    private var web = URLSession(configuration: .default)   // после неудачи берём новую — как перезапуск приложения
    private var sess: E2ESession?
    private var connecting: Task<Void, Error>?
    private var dialing: [URLSessionWebSocketTask] = []   // идут рукопожатия
    private var nextId = 1
    private var lastSeen = Date()               // когда от ретранслятора последний раз что-то пришло
    // Замер подключения: уходит на ПК строкой в его журнал (только цифры, без содержимого).
    var activeAt = Date()                       // когда приложение открыли или вернулись в него
    private var fails = 0                       // неудачных подключений подряд
    private var attempts = 0
    private var helloMs = 0
    private var stage = ""                      // на чём остановилось последнее подключение
    private var why = ""                        // и из-за чего
    private var flushing = false
    private var waiters: [Int: CheckedContinuation<(Int, Data), Error>] = [:]
    private var parts: [Int: [Int: String]] = [:]
    private var streams: [Int: AsyncThrowingStream<String, Error>.Continuation] = [:]
    private var greeted: Set<Int> = []

    init(pair: RelayPair, otp: String? = nil) {
        self.pair = pair
        self.otp = otp
        if let s = Keychain.get("phoneKey"), let d = B64.dec(s), let k = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: d) {
            sk = k
        } else {
            sk = Curve25519.KeyAgreement.PrivateKey()
            Keychain.set(B64.enc(sk.rawRepresentation), for: "phoneKey")
        }
        if let pc = B64.dec(pair.k) { PushBox.save(mine: sk, pc: pc) }
    }

    // MARK: подключение

    func ensure() async throws {
        if sess != nil, ws != nil { return }
        if let c = connecting { return try await c.value }
        let t = Task { try await connect() }
        connecting = t
        defer { if connecting == t { connecting = nil } }
        try await t.value
    }

    private func recv(_ ws: URLSessionWebSocketTask) async throws -> String {
        while true {
            let m = try await ws.receive()
            lastSeen = Date()
            switch m {
            case .string(let s): if s != "pong" { return s }
            case .data(let d): return String(decoding: d, as: UTF8.self)
            @unknown default: break
            }
        }
    }

    private func recvJSON(_ ws: URLSessionWebSocketTask) async throws -> [String: Any] {
        let s = try await recv(ws)
        return (try? JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any]) ?? [:]
    }

    private typealias Link = (ws: URLSessionWebSocketTask, sess: E2ESession)

    @MainActor private final class Race {
        var left = 0
        var over = false
    }

    private func connect() async throws {
        guard let url = URL(string: "\(pair.u)/v1/ph/\(pair.r)"), let pcKey = B64.dec(pair.k) else {
            throw APIError(message: "Неверный QR")
        }
        let started = Date()
        attempts = 0
        stage = ""
        why = ""
        let link: Link
        do { link = try await fastest(url: url, pcKey: pcKey) } catch {
            fails += 1
            ProblemLog.add("не подключился: \(error.localizedDescription) · этап: \(stage) · \(why) · попыток \(attempts)")
            web.finishTasksAndInvalidate()
            web = URLSession(configuration: .default)
            throw error
        }
        dialing.filter { $0 !== link.ws }.forEach { $0.cancel(with: .goingAway, reason: nil) }
        dialing = []
        ws = link.ws
        sess = link.sess
        Task { await self.readLoop(link.ws) }
        Task { await self.pingLoop(link.ws) }
        let took = Date().timeIntervalSince(started)
        if took > 3 { ProblemLog.add("долго подключался: \(Int(took)) с · попыток \(attempts) · \(why)") }
        report(total: started)
        Task { await self.flush() }
    }

    func flushSoon() { Task { await self.flush() } }

    /// Отдать записанные проблемы на ПК. Стираются только когда ПК подтвердил, что записал.
    private func flush() async {
        let lines = ProblemLog.pending()
        guard !lines.isEmpty, !flushing, sess != nil,
              let body = try? JSONSerialization.data(withJSONObject: ["lines": lines]) else { return }
        flushing = true
        defer { flushing = false }
        if let r = try? await once(method: "POST", path: "/link/log", body: body, ctype: "application/json", headers: [:]), r.0 == 200 {
            ProblemLog.sent(lines)
        }
    }

    /// Старая программа на ПК просто запишет эту строку в журнал и ответит «нет такого» — ответ никто не ждёт.
    private func report(total started: Date) {
        let ms = { (d: Date) in Int(Date().timeIntervalSince(d) * 1000) }
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        let path = "/link/stat?b=\(build)&ms=\(ms(started))&hello=\(helloMs)&try=\(attempts)&fail=\(fails)&open=\(ms(activeAt))"
        fails = 0
        let id = nextId
        nextId += 1
        Task { try? await self.send(["id": id, "m": "POST", "p": path]) }
    }

    /// Первая попытка молчит (мобильная сеть после простоя «просыпается» не сразу) — не ждём её,
    /// а пробуем рядом ещё одну и берём ту, что ответит первой.
    private func fastest(url: URL, pcKey: Data) async throws -> Link {
        let race = Race()
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Link, Error>) in
            @MainActor func attempt() {
                race.left += 1
                self.attempts += 1
                Task { @MainActor in
                    do {
                        let link = try await self.handshake(url: url, pcKey: pcKey)
                        if race.over {
                            link.ws.cancel(with: .goingAway, reason: nil)
                        } else {
                            race.over = true
                            cont.resume(returning: link)
                        }
                    } catch {
                        race.left -= 1
                        if race.left == 0, !race.over {
                            race.over = true
                            cont.resume(throwing: error)
                        }
                    }
                }
            }
            attempt()
            // Молчит — каждые 2 с пробуем ещё, уже новым соединением; берём ту попытку, что ответит первой.
            // Через 10 с сдаёмся в любом случае: зависшая попытка не должна держать «нет связи» до перезапуска.
            Task { @MainActor in
                for n in 1...5 {
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    if race.over { return }
                    // При привязке по QR код одноразовый — тут только одна попытка.
                    if n < 5, self.otp == nil {
                        self.web.finishTasksAndInvalidate()
                        self.web = URLSession(configuration: .default)
                        attempt()
                    }
                }
                race.over = true
                self.dialing.forEach { $0.cancel(with: .goingAway, reason: nil) }
                self.dialing = []
                cont.resume(throwing: APIError(message: "Компьютер не ответил"))
            }
        }
    }

    private func handshake(url: URL, pcKey: Data) async throws -> Link {
        let ws = web.webSocketTask(with: url)
        ws.maximumMessageSize = 4 << 20
        let began = Date()
        ws.resume()
        dialing.append(ws)
        stage = "ретранслятор не отвечает"
        // Рукопожатие не должно висеть: без этого «Подключаюсь…» могло тянуться минутами и держало все запросы.
        let watchdog = Task {
            try await Task.sleep(nanoseconds: 10_000_000_000)
            ws.cancel(with: .goingAway, reason: nil)
        }
        defer { watchdog.cancel() }
        do {
            let eph = Curve25519.KeyAgreement.PrivateKey()
            let n = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
            let hi: [String: Any] = ["t": "hi", "v": 1, "pk": B64.enc(sk.publicKey.rawRepresentation),
                                     "e": B64.enc(eph.publicKey.rawRepresentation), "n": B64.enc(n)]
            // Своё приветствие шлём сразу, не дожидаясь ретранслятора: на один круг по сети меньше.
            try await ws.send(.string(String(decoding: try JSONSerialization.data(withJSONObject: hi), as: UTF8.self)))
            let hello = try await recvJSON(ws)
            let answered = Int(Date().timeIntervalSince(began) * 1000)
            stage = "ретранслятор ответил, компьютер — нет"
            guard hello["t"] as? String == "hello" else { throw APIError(message: "Ретранслятор не ответил") }
            if hello["pc"] as? Bool != true { throw APIError(message: "Компьютер «\(pair.n)» \(Self.pcAway)") }
            let back = try await recvJSON(ws)
            guard back["t"] as? String == "hi", let pe = (back["e"] as? String).flatMap(B64.dec), pe.count == 32,
                  let pn = (back["n"] as? String).flatMap(B64.dec), pn.count == 16 else { throw APIError(message: "Компьютер не ответил") }
            let s = try E2ESession(myStatic: sk, pcStatic: pcKey, myEph: eph, pcEph: pe, nPhone: n, nPc: pn)
            let ready = try s.open(try await recv(ws))
            if ready["paired"] as? Bool != true {
                guard let o = otp else { throw APIError(message: Self.unpaired) }
                try await ws.send(.string(try s.seal(["t": "pair", "o": o, "name": UIDevice.current.name])))
                let r = try s.open(try await recv(ws))
                guard r["ok"] as? Bool == true else { throw APIError(message: r["error"] as? String ?? "Компьютер не принял QR") }
                otp = nil
            }
            helloMs = answered
            return (ws, s)
        } catch {
            if let code = (ws.response as? HTTPURLResponse)?.statusCode, code != 101 {
                why = "ретранслятор отказал: \(code)"
            } else if (error as NSError).code != NSURLErrorCancelled {
                why = "\(error.localizedDescription) (\((error as NSError).code))"
            }
            ws.cancel(with: .goingAway, reason: nil)
            throw error
        }
    }

    private func pingLoop(_ ws: URLSessionWebSocketTask) async {
        while self.ws === ws {
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            await probe(ws)
        }
    }

    /// Ответа на ping нет — связь мёртвая (сменилась сеть, телефон спал): рвём, подключимся заново.
    private func probe(_ ws: URLSessionWebSocketTask, wait: Double = 5) async {
        guard self.ws === ws else { return }
        let sent = Date()
        Task { try? await ws.send(.string("ping")) }
        try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
        if self.ws === ws, lastSeen < sent {
            ProblemLog.add("связь замолчала: нет ответа \(wait) с")
            drop()
        }
    }

    /// Вернулись в приложение: быстро проверить, жива ли старая связь.
    func check() {
        if let w = ws { Task { await probe(w, wait: 2.5); await flush() } }
    }

    private func readLoop(_ ws: URLSessionWebSocketTask) async {
        do {
            while true {
                let frame = try await recv(ws)
                guard let s = sess, self.ws === ws else { return }
                // Расшифровка и разбор — не на потоке экрана: большой ответ не должен подвешивать прокрутку.
                let m = try await Task.detached(priority: .userInitiated) { try Self.unpack(frame, s) }.value
                guard self.ws === ws else { return }
                if case .pcGone = m {
                    // ПК вышел или переподключился: старое рукопожатие больше не действует
                    return drop(APIError(message: "Компьютер переподключается"))
                }
                dispatch(m)
            }
        } catch {
            if self.ws === ws {                      // старое, уже брошенное соединение не должно рвать новое
                ProblemLog.add("связь оборвалась: \(error.localizedDescription)")
                drop(error)
            }
        }
    }

    private enum Incoming: Sendable {
        case pcGone, skip
        case event(Int, String)
        case end(Int)
        case json(Int, Int, Data)
        case part(Int, Int, Int, Int, String)      // id, статус, номер, всего, кусок
    }

    /// Кадр -> готовое сообщение. Вызывается строго по одному из цикла чтения, поэтому счётчик кадров идёт по порядку.
    nonisolated private static func unpack(_ frame: String, _ s: E2ESession) throws -> Incoming {
        if frame.utf8.count < 400,
           (try? JSONSerialization.jsonObject(with: Data(frame.utf8)) as? [String: Any])?["t"] as? String == "pc" {
            return .pcGone
        }
        let m = try s.open(frame)
        guard let id = m["id"] as? Int else { return .skip }
        if let ev = m["ev"] as? String { return .event(id, ev) }
        if m["end"] != nil { return .end(id) }
        let status = m["s"] as? Int ?? 0
        if let j = m["j"] as? String { return .json(id, status, Data(j.utf8)) }
        if let raw = m["raw"] as? String, let i = m["part"] as? Int, let of = m["of"] as? Int {
            return .part(id, status, i, of, raw)
        }
        return .skip
    }

    private func dispatch(_ m: Incoming) {
        switch m {
        case .pcGone, .skip:
            return
        case .event(let id, let ev):
            greeted.insert(id)
            streams[id]?.yield(ev)
        case .end(let id):
            streams.removeValue(forKey: id)?.finish(throwing: APIError(message: "поток закрыт"))
        case .json(let id, let status, let data):
            waiters.removeValue(forKey: id)?.resume(returning: (status, data))
        case .part(let id, let status, let i, let of, let raw):
            var got = parts[id] ?? [:]
            got[i] = raw
            if got.count < of { parts[id] = got; return }
            parts[id] = nil
            guard let waiter = waiters.removeValue(forKey: id) else { return }
            Task.detached(priority: .userInitiated) {          // склейка и base64 — тоже не на потоке экрана
                let joined = (0..<of).map { got[$0] ?? "" }.joined()
                waiter.resume(returning: (status, Data(base64Encoded: joined) ?? Data()))
            }
        }
    }

    /// Связь оборвалась: все ждущие запросы и потоки получают ошибку, следующее обращение подключится заново.
    func drop(_ error: Error = APIError(message: "Связь прервалась")) {
        ws?.cancel(with: .goingAway, reason: nil)
        // Недоделанное рукопожатие (начато до того, как телефон уснул) тоже бросаем, чтобы не ждать его.
        if !dialing.isEmpty {
            dialing.forEach { $0.cancel(with: .goingAway, reason: nil) }
            dialing = []
            connecting = nil
        }
        ws = nil
        sess = nil
        parts = [:]
        let w = waiters
        waiters = [:]
        w.values.forEach { $0.resume(throwing: error) }
        let st = streams
        streams = [:]
        st.values.forEach { $0.finish(throwing: error) }
    }

    /// Одна очередь на всю отправку: шифрование и передача сокету идут строго по порядку, но не на потоке экрана.
    private static let sendQ = DispatchQueue(label: "pult.relay.send", qos: .userInitiated)

    private func send(_ obj: [String: Any], body: Data? = nil) async throws {
        guard let ws, let sess else { throw APIError(message: "Нет связи") }
        let q = Self.sendQ
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            q.async {
                do {
                    var o = obj
                    if let body { o["raw"] = body.base64EncodedString() }
                    // Сокету отдаём сразу после шифрования, в той же очереди: номера кадров должны идти по порядку.
                    let frame = try sess.seal(o)
                    ws.send(.string(frame)) { e in
                        if let e { c.resume(throwing: e) } else { c.resume() }
                    }
                } catch {
                    c.resume(throwing: error)
                }
            }
        }
    }

    // MARK: запросы

    func request(method: String, path: String, body: Data?, ctype: String?, headers: [String: String]) async throws -> (Int, Data) {
        do {
            try await ensure()
        } catch {
            // Подключиться не вышло — ничего ещё не отправлено, можно спокойно попробовать ещё раз.
            if (error as? APIError)?.message == Self.unpaired { throw error }
            try await Task.sleep(nanoseconds: 1_000_000_000)
            try await ensure()
        }
        do {
            return try await once(method: method, path: path, body: body, ctype: ctype, headers: headers)
        } catch {
            // Чтение можно спокойно повторить: связь моргнула — человек этого не увидит.
            // Отправку не повторяем, чтобы сообщение не ушло дважды.
            guard method == "GET", sess == nil else { throw error }
            try await Task.sleep(nanoseconds: 1_500_000_000)
            return try await once(method: method, path: path, body: body, ctype: ctype, headers: headers)
        }
    }

    private func once(method: String, path: String, body: Data?, ctype: String?, headers: [String: String]) async throws -> (Int, Data) {
        try await ensure()
        // Связь давно молчала — сразу проверить, жива ли, а не ждать ответа две минуты.
        if let w = ws, Date().timeIntervalSince(lastSeen) > 8 { Task { await self.probe(w) } }
        let id = nextId
        nextId += 1
        var msg: [String: Any] = ["id": id, "m": method, "p": path]
        if let body {
            msg["ct"] = ctype ?? "application/octet-stream"
        }
        if !headers.isEmpty { msg["h"] = headers }
        return try await withCheckedThrowingContinuation { cont in
            waiters[id] = cont
            Task {
                do {
                    try await self.send(msg, body: body)
                } catch {
                    self.waiters.removeValue(forKey: id)?.resume(throwing: error)
                }
            }
            Task {                                               // не ждать вечно
                try? await Task.sleep(nanoseconds: 120_000_000_000)
                guard let waiting = self.waiters.removeValue(forKey: id) else { return }
                ProblemLog.add("2 минуты нет ответа: \(method) \(path.prefix { $0 != "?" })")
                waiting.resume(throwing: APIError(message: "Компьютер не ответил"))
            }
        }
    }

    /// Поток событий пульта: строки JSON, как «data: …» в SSE.
    func events(path: String) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { cont in
            let t = Task {
                do {
                    try await self.ensure()
                    let id = self.nextId
                    self.nextId += 1
                    self.streams[id] = cont
                    cont.onTermination = { _ in Task { @MainActor in self.streams[id] = nil } }
                    try await self.send(["id": id, "m": "EVENTS", "p": path])
                    // Комп сразу отвечает приветствием. Молчит — связь пустая (ping отвечает сам ретранслятор), заново.
                    Task {
                        try? await Task.sleep(nanoseconds: 7_000_000_000)
                        if self.streams[id] != nil, !self.greeted.contains(id) {
                            ProblemLog.add("компьютер 7 с не отвечал после подключения")
                            self.drop(APIError(message: "Компьютер не отвечает"))
                        }
                    }
                } catch {
                    cont.finish(throwing: error)
                }
            }
            _ = t
        }
    }
}
