import Foundation
import Observation
import UIKit
import UserNotifications

/// Всё состояние приложения: вход, список чатов, живые состояния из потока событий.
@MainActor @Observable
final class Store {
    var address: String = UserDefaults.standard.string(forKey: "address") ?? ""
    var paired: Bool
    var chats: [ChatItem] = [] { didSet { updateBadge() } }
    /// Ответ, который пишется прямо сейчас: sid -> текст и последние действия. Читает только строка «печатает» в чате.
    struct Live: Equatable { var text: String; var tools: [String] }
    var live: [String: Live] = [:]
    @ObservationIgnored private var liveAt: [String: Date] = [:]
    var run: [String: String] = [:]          // sid -> working / queued / waiting_user / error
    var online = false { didSet { watchOnline() } }
    var showOffline = false                  // связи нет дольше нескольких секунд — только тогда говорим об этом
    var pcOffline = false                    // сервер сам сказал: комп не в сети (иначе неизвестно, где обрыв)

    var offlineTitle: String { pcOffline ? "Компьютер не на связи" : "Нет связи" }
    var offlineHint: String {
        pcOffline ? "Проверь, что он включён и «Пульт» запущен." : "Не получается соединиться. Проверь интернет на телефоне."
    }
    var feedSid: String?                     // чей чат изменился (nil — неизвестно, дочитать любой)
    var feedTick = 0                         // растёт, когда в каком-то чате что-то закончилось — лента дочитывается
    var lastError: String?
    var logoutReason: String?
    var demo = CommandLine.arguments.contains("-demo")   // показ без компа: скриншоты сборки и кнопка «Посмотреть без компьютера»

    /// Демо без компьютера: для знакомства и для проверки в App Store.
    func startDemo() { demo = true; chats = Demo.chats; run = ["s1": "working"]; paired = true }
    var askPC = false                        // в демо попытались написать — показать «Подключи компьютер»

    private(set) var api: API
    private var rev = -1
    private var stream: Task<Void, Never>?
    private let window = "ios" + String(UUID().uuidString.prefix(8))

    init() {
        let key = Keychain.get("deviceKey")
        let base = API.url(from: UserDefaults.standard.string(forKey: "address") ?? "") ?? URL(string: "https://localhost")!
        var relay: RelayConn?
        if let s = Keychain.get("relayPair"), let p = try? JSONDecoder().decode(RelayPair.self, from: Data(s.utf8)) {
            relay = RelayConn(pair: p)
        }
        api = API(base: base, key: key, relay: relay)
        paired = key != nil || relay != nil
        if paired { chats = DiskCache.load("chats") ?? [] }      // прошлый список виден сразу, пока идёт подключение
        if demo || (!paired && !CommandLine.arguments.contains("-pair")) { demo = true; paired = true; chats = Demo.chats; run = ["s1": "working"] }   // без компа — сразу демо, писать нельзя
    }

    /// Имя компьютера, к которому привязан телефон (через ретранслятор).
    var pcName: String? { api.relay?.pair.n }

    // MARK: вход по QR с экрана компьютера (основной способ, без Tailscale)

    func pairCode(_ code: String) async throws {
        try await pairQR(try await PairCode.fetch(code))
    }

    func pairQR(_ text: String) async throws {
        guard let parsed = RelayPair.parse(text) else { throw APIError(message: "Это не QR пульта.") }
        let pair = parsed.0
        let conn = RelayConn(pair: pair, otp: parsed.otp)
        try await conn.ensure()                               // рукопожатие + привязка разовым кодом
        Keychain.set(String(decoding: try JSONEncoder().encode(pair), as: UTF8.self), for: "relayPair")
        Keychain.set(nil, for: "deviceKey")
        api.relay?.drop()
        api = API(base: api.base, key: nil, relay: conn)
        paired = true
        start()
        await loadChats()
    }

    // MARK: вход по коду (первая версия: код приходит в Telegram владельца ПК)

    func pairStart() async throws {
        guard let url = API.url(from: address) else { throw APIError(message: "Впиши адрес компа.") }
        UserDefaults.standard.set(address, forKey: "address")
        api = API(base: url, key: nil)
        struct Ok: Decodable { var ok: Bool? }
        let _: Ok = try await api.post("/api/pair/start", ["name": UIDevice.current.name + " (приложение)"])
    }

    func pairFinish(code: String) async throws {
        struct Reply: Decodable { var key: String? }
        let r: Reply = try await api.post("/api/pair/finish", ["code": code, "name": UIDevice.current.name + " (приложение)"])
        guard let key = r.key else { throw APIError(message: "Комп не выдал ключ.") }
        Keychain.set(key, for: "deviceKey")
        Keychain.set(nil, for: "relayPair")
        api.key = key
        paired = true
        start()
    }

    /// Отвязать по просьбе пользователя: сначала сказать компу забыть этот телефон.
    func unpair() async {
        if api.relay != nil, online {
            struct R: Decodable { let ok: Bool }
            let _: R? = try? await api.post("/link/unpair", [:])
        }
        logout()
    }

    func logout() {
        ChatDrafts.clear()
        Keychain.set(nil, for: "deviceKey")
        Keychain.set(nil, for: "relayPair")
        stream?.cancel()
        stream = nil
        api.relay?.drop()
        api.relay = nil
        api.key = nil
        paired = false
        demo = false
        chats = []
        run = [:]
        DiskCache.clear()
    }

    // MARK: push-уведомления (только через ретранслятор: их шлёт link.py на ПК)

    private func askPush() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { ok, _ in
            guard ok else { return }
            Task { @MainActor in UIApplication.shared.registerForRemoteNotifications() }
        }
    }

    private var sentToken: String?

    func sendPushToken(_ tok: String) async {
        guard api.relay != nil, sentToken != tok else { return }
        struct R: Decodable { let ok: Bool }
        if let r: R = try? await api.post("/link/push", ["tok": tok, "on": true, "opts": NotifyPrefs.opts()]), r.ok { sentToken = tok }
    }

    /// Настройки уведомлений поменялись — отправить их на ПК вместе с токеном.
    func sendPushPrefs() async -> Bool {
        guard api.relay != nil, let tok = PushHub.shared.token ?? sentToken else { return false }
        struct R: Decodable { let ok: Bool }
        let r: R? = try? await api.post("/link/push", ["tok": tok, "on": true, "opts": NotifyPrefs.opts()])
        if r?.ok == true { sentToken = tok; return true }
        sentToken = nil
        return false
    }

    // MARK: живая связь

    func start() {
        guard paired, stream == nil, !demo else { return }
        if api.relay != nil { askPush() }
        watchOnline()
        stream = Task { [weak self] in
            var delay: UInt64 = 1
            while !Task.isCancelled {
                guard let self else { return }
                do {
                    for try await ev in self.api.events(window: self.window) {
                        self.online = true
                        delay = 1
                        await self.handle(ev)
                    }
                } catch {
                    let m = (error as? APIError)?.message
                    if !Task.isCancelled { self.pcOffline = m?.hasSuffix(RelayConn.pcAway) == true }
                    if m == "нет доступа" || m == RelayConn.unpaired {
                        self.logout()
                        self.logoutReason = "Компьютер отвязал этот телефон. Подключи заново: отсканируй QR в окне программы «Пульт» на компе."
                        return
                    }
                }
                // Остановленный поток не трогает состояние: иначе свёрнутое приложение запускало отсчёт «нет связи»
                if Task.isCancelled { return }
                self.online = false
                try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
                delay = min(delay * 2, 2)         // компьютер только включился — не ждать лишнего
            }
        }
    }

    func stopStream() {
        stream?.cancel()
        stream = nil
        online = false
        offlineTimer?.cancel()
        offlineTimer = nil
        showOffline = false
        api.relay?.drop()
    }

    private var offlineTimer: Task<Void, Never>?
    private var shownAt: Date?                   // когда показали экран «Нет связи» — для журнала проблем

    private func watchOnline() {
        if online {
            offlineTimer?.cancel()
            offlineTimer = nil
            if showOffline, let t = shownAt { ProblemLog.add("экран «Нет связи» убрался через \(Int(Date().timeIntervalSince(t))) с") }
            showOffline = false
        } else if offlineTimer == nil {
            offlineTimer = Task { [weak self] in
                try? await Task.sleep(for: .seconds(6))
                // Причина неизвестна (мобильный интернет, смена сети) — даём подключиться, не пугаем зря.
                if self?.pcOffline == false { try? await Task.sleep(for: .seconds(8)) }
                guard !Task.isCancelled, let self else { return }
                self.showOffline = true
                self.shownAt = Date()
                ProblemLog.add("показан экран «Нет связи»\(self.pcOffline ? " (комп не в сети)" : "")")
            }
        }
    }

    // MARK: свернули / вернулись

    private var leftAt: Date?
    private var idle: Task<Void, Never>?
    private var bgTask = UIBackgroundTaskIdentifier.invalid
    private let keep = 25.0              // столько секунд держим связь после сворачивания (дольше iOS не даёт)

    func background() {
        leftAt = Date()
        guard stream != nil else { return }
        endBackgroundTask()
        bgTask = UIApplication.shared.beginBackgroundTask { [weak self] in
            MainActor.assumeIsolated {
                self?.stopStream()
                self?.endBackgroundTask()
            }
        }
        idle = Task { [weak self] in
            try? await Task.sleep(for: .seconds(self?.keep ?? 0))
            guard !Task.isCancelled else { return }
            self?.stopStream()
            self?.endBackgroundTask()
        }
    }

    /// Вышли ненадолго — связь та же, только проверяем, жива ли. Надолго — сразу подключаемся заново.
    func foreground() {
        api.relay?.activeAt = Date()
        idle?.cancel()
        idle = nil
        endBackgroundTask()
        if stream != nil, let t = leftAt, Date().timeIntervalSince(t) > keep { stopStream() }
        leftAt = nil
        // Время, пока приложение спало, в «нет связи» не считается — отсчёт заново с этой секунды
        offlineTimer?.cancel()
        offlineTimer = nil
        showOffline = false
        if stream == nil {
            start()
        } else {
            api.relay?.check()
        }
        watchOnline()
        Task { await loadChats() }
    }

    private func endBackgroundTask() {
        guard bgTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(bgTask)
        bgTask = .invalid
    }

    private func handle(_ ev: RunEvent) async {
        switch ev.type {
        case "hello":
            // комп мог не получить токен раньше (был выключен, переустановлен) — отдаём при каждом подключении
            if let t = PushHub.shared.token { sentToken = nil; Task { await sendPushToken(t) } }
            if ev.rev != rev { await loadChats() }
            // связь восстановилась (или вернулись в приложение) — открытый чат тоже перечитываем
            feedSid = nil
            feedTick += 1
        case "run":
            guard let sid = ev.sid else { return }
            if ev.state == "idle" { run[sid] = nil } else { run[sid] = ev.state }
            if ev.state != "working" && ev.state != "sending" && live[sid] != nil {
                // Ответ дописан: держим набранный текст ещё чуть-чуть, пока он не появится в ленте, — чтобы не мигнул.
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(2))
                    if self.run[sid] != "working" { self.live[sid] = nil; self.liveAt[sid] = nil }
                }
            }
        case "partial":
            guard let sid = ev.sid else { return }
            // Комп шлёт текст 8 раз в секунду — экрану хватит пяти.
            if let t = liveAt[sid], Date().timeIntervalSince(t) < 0.18 { return }
            liveAt[sid] = Date()
            let l = Live(text: ev.text ?? "", tools: ev.tools ?? [])
            if live[sid] != l { live[sid] = l }
            if ev.state == "idle" || ev.state == "error" || ev.state == "waiting_user" { feedSid = sid; feedTick += 1 }
        case "chats":
            // Комп присылает только изменившиеся чаты — подставляем их, не перекачивая весь список.
            let touched: [String]
            if ev.items != nil || ev.gone != nil {
                touched = applyChats(ev.items ?? [], gone: ev.gone ?? [])
                if let r = ev.rev { rev = r }
                clearReadPushes()
            } else {
                let old = chats
                await loadChats()
                touched = chats.filter { c in old.first { $0.id == c.id }.map { !Self.sameFeed($0, c) } ?? true }.map(\.id)
            }
            // Ленту открытого чата перечитываем, только если в чатах что-то поменялось по делу.
            guard !touched.isEmpty else { return }
            feedSid = touched.count == 1 ? touched[0] : nil
            feedTick += 1
        default:
            break
        }
    }

    /// Отметка «прочитано» ленту не меняет — её не считаем изменением.
    private static func sameFeed(_ a: ChatItem, _ b: ChatItem) -> Bool {
        var x = a
        x.read_at = b.read_at
        if x.state == "done", b.state == "waiting_user" || b.state == "done" { x.state = b.state }
        return x == b
    }

    /// Подставляет изменившиеся чаты в список. Возвращает id чатов, у которых могла измениться лента.
    private func applyChats(_ items: [ChatItem], gone: [String]) -> [String] {
        var list = chats
        var touched: [String] = []
        if !gone.isEmpty { list.removeAll { gone.contains($0.id) } }
        for c in items {
            if let i = list.firstIndex(where: { $0.id == c.id }) {
                if !Self.sameFeed(list[i], c) { touched.append(c.id) }
                list[i] = c
            } else {
                list.append(c)
                touched.append(c.id)
            }
        }
        list.sort { (($0.pin ?? 0), $0.last_at ?? 0) > (($1.pin ?? 0), $1.last_at ?? 0) }
        if list != chats {
            chats = list
            DiskCache.save(list, "chats")
        }
        return touched
    }

    func loadChats() async {
        if demo { return }
        do {
            let r: ChatsReply = try await api.get("/api/chats")
            if let items = r.items {
                let list = items
                    .sorted { (($0.pin ?? 0), $0.last_at ?? 0) > (($1.pin ?? 0), $1.last_at ?? 0) }
                if list != chats {                   // без изменений список не трогаем — экран не перерисовывается
                    chats = list
                    DiskCache.save(list, "chats")
                }
            }
            if let s = r.state { rev = s.rev }
            lastError = nil
            clearReadPushes()
        } catch {
            lastError = error.localizedDescription
        }
    }

    // MARK: состояние чата для списка

    enum Status { case working, queued, waiting, error, free }

    func status(_ c: ChatItem) -> Status {
        let s = run[c.last_sid ?? c.id] ?? c.state ?? ""
        switch s {
        case "working", "sending": return .working
        case "queued": return .queued
        case "waiting_user": return .waiting
        case "error": return .error
        default: return .free
        }
    }

    /// Цифра на значке приложения: чаты, которые ждут ответа или ещё не прочитаны (так же считает компьютер).
    /// Чат прочитан где угодно (и на компе) — его уведомления с экрана телефона убираем.
    /// Зовём только на свежих данных с компа: по старому списку можно стереть новое уведомление.
    private func clearReadPushes() {
        let read = Set(chats.filter { ($0.read_at ?? 0) >= ($0.last_at ?? 0) && $0.state != "waiting_user" }.map(\.id))
        guard !read.isEmpty else { return }
        let c = UNUserNotificationCenter.current()
        c.getDeliveredNotifications { list in
            let ids = list.filter { read.contains(($0.request.content.userInfo["chat"] as? String) ?? "") }.map { $0.request.identifier }
            if !ids.isEmpty { c.removeDeliveredNotifications(withIdentifiers: ids) }
        }
    }

    private func updateBadge() {
        let since = Date().timeIntervalSince1970 - 3 * 86400
        let n = demo ? 0 : chats.filter { unread($0) || ($0.state == "waiting_user" && ($0.archive ?? 0) == 0 && ($0.last_at ?? 0) > since) }.count
        UNUserNotificationCenter.current().setBadgeCount(n, withCompletionHandler: nil)
    }

    /// Новый ответ, который ещё не открывали (за 3 дня; пока чат работает — не считается).
    func unread(_ c: ChatItem) -> Bool {
        let st = status(c)
        return st != .working && st != .queued && (c.archive ?? 0) == 0 && c.last_who == "claude"
            && (c.read_at ?? 0) < (c.last_at ?? 0) && (c.last_at ?? 0) > Date().timeIntervalSince1970 - 3 * 86400
    }

    func markAllRead() {
        for c in chats where unread(c) || c.state == "waiting_user" { markRead(c.id, at: c.last_at ?? 0) }
    }

    func markRead(_ chat: String, at: Double) {
        if demo { return }
        // Уже отмечено до этого времени — не дёргаем ни комп, ни список чатов.
        if let c = chats.first(where: { $0.id == chat }), (c.read_at ?? 0) >= at, c.state != "waiting_user" { return }
        Task { struct Ok: Decodable { var ok: Bool? }; let _: Ok? = try? await api.post("/api/read", ["chat": chat, "at": at]) }
        if let i = chats.firstIndex(where: { $0.id == chat }) {
            var c = chats[i]
            c.read_at = at
            if c.state == "waiting_user", at >= (c.last_at ?? 0) - 1 { c.state = "done" }
            chats[i] = c
        }
    }
}
