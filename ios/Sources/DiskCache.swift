import Foundation

/// Копия списка чатов и лент на телефоне: приложение открывается сразу, свежее дочитывается следом.
enum DiskCache {
    private static var dir: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("pult", isDirectory: true)
    }

    private static func file(_ name: String) -> URL {
        dir.appendingPathComponent(name.replacingOccurrences(of: "/", with: "_") + ".json")
    }

    /// Запись идёт в фоне и по очереди: сохранение ленты не должно подвешивать экран.
    private static let queue = DispatchQueue(label: "pult.diskcache", qos: .utility)

    static func save<T: Encodable>(_ value: T, _ name: String) {
        queue.async {
            guard let data = try? JSONEncoder().encode(value) else { return }
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? data.write(to: file(name), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }

    static func load<T: Decodable>(_ name: String) -> T? {
        guard let data = try? Data(contentsOf: file(name)) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    static func clear() { queue.async { try? FileManager.default.removeItem(at: dir) } }
}
