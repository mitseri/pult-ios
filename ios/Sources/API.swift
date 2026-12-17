import Foundation
import Security

// MARK: - Хранение адреса и ключа устройства (Keychain)

enum Keychain {
    static let service = "ua.pultclaude.app"

    static func set(_ value: String?, for key: String) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecAttrAccount as String: key]
        SecItemDelete(q as CFDictionary)
        guard let value, let data = value.data(using: .utf8) else { return }
        var add = q
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }

    static func get(_ key: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecAttrAccount as String: key,
                                kSecReturnData as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
}

// MARK: - Модели (как отвечает пульт core2)

struct ChatItem: Codable, Identifiable, Hashable {
    let id: String
    var last_sid: String?
    var title: String?
    var project: String?
    var pin: Int?
    var archive: Int?
    var last_at: Double?
    var last_text: String?
    var last_who: String?
    var read_at: Double?
    var state: String?
    var note: String?
    var msgs: Int?
}

struct ChatsReply: Decodable {
    var same: Bool?
    var items: [ChatItem]?
    var state: IndexState?
}

struct IndexState: Decodable { var rev: Int }

struct FeedItem: Codable, Identifiable, Hashable {
    let k: String
    let who: String
    var at: Double?
    var text: String?
    var items: [String]?
    var count: Int?
    var mid: Bool?
    var id: String { k }
}

struct FeedReply: Decodable {
    var items: [FeedItem]
    var older: Bool?
}

struct Project: Decodable, Identifiable, Hashable {
    let cwd: String
    let name: String
    var id: String { cwd }
}

struct ProjectsReply: Decodable { var items: [Project] }

struct RunEvent: Decodable {
    var type: String
    var sid: String?
    var state: String?
    var note: String?
    var rev: Int?
    var chat: String?
    var items: [ChatItem]?      // событие «chats»: только изменившиеся чаты
    var gone: [String]?
    var text: String?           // событие «partial»: текст, который Claude пишет прямо сейчас
    var tools: [String]?
}

extension RunEvent {
    private enum Key: String, CodingKey { case type, sid, state, note, rev, chat, items, gone, text, tools }

    // В приветствии («hello») комп кладёт в state не строку, а объект. Раньше из-за этого всё приветствие
    // не разбиралось, и приложение считало, что связи нет, пока на компе что-нибудь не менялось.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        type = try c.decode(String.self, forKey: .type)
        sid = try? c.decode(String.self, forKey: .sid)
        state = try? c.decode(String.self, forKey: .state)
        note = try? c.decode(String.self, forKey: .note)
        rev = try? c.decode(Int.self, forKey: .rev)
        chat = try? c.decode(String.self, forKey: .chat)
        items = try? c.decode([ChatItem].self, forKey: .items)
        gone = try? c.decode([String].self, forKey: .gone)
        text = try? c.decode(String.self, forKey: .text)
        tools = try? c.decode([String].self, forKey: .tools)
    }
}

struct APIError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

// MARK: - Запросы к пульту: через ретранслятор (relay != nil) или напрямую (Tailscale)

@MainActor
final class API {
    var base: URL
    var key: String?
    var relay: RelayConn?

    init(base: URL, key: String?, relay: RelayConn? = nil) {
        self.base = base
        self.key = key
        self.relay = relay
    }

    static func url(from text: String) -> URL? {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return nil }
        if !t.contains("://") { t = "https://" + t }
        return URL(string: t.hasSuffix("/") ? String(t.dropLast()) : t)
    }

    private func request(_ path: String, method: String = "GET", body: Data? = nil,
                         ctype: String? = nil, headers: [String: String] = [:]) -> URLRequest {
        var r = URLRequest(url: URL(string: base.absoluteString + path)!)
        r.httpMethod = method
        r.httpBody = body
        r.timeoutInterval = 60
        r.cachePolicy = .reloadIgnoringLocalCacheData
        if let key { r.setValue(key, forHTTPHeaderField: "X-Desk-Key") }
        if let ctype { r.setValue(ctype, forHTTPHeaderField: "Content-Type") }
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        return r
    }

    /// Один запрос любым путём. Ошибка сервера — APIError с его текстом.
    private func call(_ path: String, method: String = "GET", body: Data? = nil,
                      ctype: String? = nil, headers: [String: String] = [:]) async throws -> Data {
        let code: Int
        let data: Data
        if let relay {
            (code, data) = try await relay.request(method: method, path: path, body: body, ctype: ctype, headers: headers)
        } else {
            let (d, resp) = try await URLSession.shared.data(for: request(path, method: method, body: body, ctype: ctype, headers: headers))
            (code, data) = ((resp as? HTTPURLResponse)?.statusCode ?? 0, d)
        }
        if !(200..<300).contains(code) {
            let msg = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
            throw APIError(message: msg ?? "Ошибка \(code)")
        }
        return data
    }

    /// Разбор ответа — не на потоке экрана: длинная лента не должна подвешивать прокрутку.
    nonisolated private static func decode<T: Decodable>(_ data: Data) async throws -> T {
        try await Task.detached(priority: .userInitiated) { Box(v: try JSONDecoder().decode(T.self, from: data)) }.value.v
    }
    private struct Box<V>: @unchecked Sendable { let v: V }

    func get<T: Decodable>(_ path: String) async throws -> T {
        try await Self.decode(try await call(path))
    }

    /// Ответ как словарь (страницы выбора — свободный JSON).
    func json(_ path: String) async throws -> [String: Any] {
        let d = try await data(path)
        guard let o = try JSONSerialization.jsonObject(with: d) as? [String: Any] else { throw APIError(message: "Странный ответ") }
        return o
    }

    func data(_ path: String) async throws -> Data {
        try await call(path)
    }

    func post<T: Decodable>(_ path: String, _ body: [String: Any]) async throws -> T {
        let data = try JSONSerialization.data(withJSONObject: body)
        return try await Self.decode(try await call(path, method: "POST", body: data, ctype: "application/json"))
    }

    func raw<T: Decodable>(_ path: String, _ data: Data, ctype: String, headers: [String: String] = [:]) async throws -> T {
        try await Self.decode(try await call(path, method: "POST", body: data, ctype: ctype, headers: headers))
    }

    /// Поток событий. Каждое событие — JSON, как строка «data: …» в SSE.
    func events(window: String) -> AsyncThrowingStream<RunEvent, Error> {
        if let relay {
            let src = relay.events(path: "/api/events?w=" + window)
            return AsyncThrowingStream { cont in
                let task = Task {
                    do {
                        for try await line in src {
                            if let ev = try? JSONDecoder().decode(RunEvent.self, from: Data(line.utf8)) { cont.yield(ev) }
                        }
                        cont.finish()
                    } catch {
                        cont.finish(throwing: error)
                    }
                }
                cont.onTermination = { _ in task.cancel() }
            }
        }
        var r = request("/api/events?w=" + window)
        r.timeoutInterval = 90
        let req = r
        return AsyncThrowingStream { cont in
            let task = Task {
                do {
                    let (bytes, resp) = try await URLSession.shared.bytes(for: req)
                    guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw APIError(message: "нет доступа") }
                    for try await line in bytes.lines where line.hasPrefix("data: ") {
                        if let ev = try? JSONDecoder().decode(RunEvent.self, from: Data(line.dropFirst(6).utf8)) {
                            cont.yield(ev)
                        }
                    }
                    cont.finish()
                } catch {
                    cont.finish(throwing: error)
                }
            }
            cont.onTermination = { _ in task.cancel() }
        }
    }

    /// Файл на комп кусками (напрямую 4 МБ, через ретранслятор 480 КБ — предел кадра 1 МиБ). Возвращает путь на компе.
    func upload(_ data: Data, name: String) async throws -> String {
        struct Up: Decodable { var path: String? }
        let id = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(24)
        let chunk = relay == nil ? 4 * 1024 * 1024 : 480 * 1024
        var off = 0
        var path = ""
        repeat {
            let end = min(off + chunk, data.count)
            let part = data.subdata(in: off..<end)
            let up: Up = try await raw("/api/upload", part, ctype: "application/octet-stream", headers: [
                "X-Upload-Id": String(id), "X-Offset": String(off), "X-Last": end >= data.count ? "1" : "0",
                "X-Name": name.addingPercentEncoding(withAllowedCharacters: .pultSafe) ?? "photo.jpg"])
            if let p = up.path { path = p }
            off = end
        } while off < data.count
        if path.isEmpty { throw APIError(message: "Файл не сохранился на компе.") }
        return path
    }
}

extension CharacterSet {
    /// Только латиница, цифры и -_.~ : кириллица и пробелы уходят как %XX (иначе мост на ПК падает).
    static let pultSafe = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.~")
}
