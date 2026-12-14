import Foundation

/// Журнал проблем: что не получилось и почему. Копится на телефоне и при следующей связи уходит на компьютер
/// (файл problems.log). Только технические причины — без текстов сообщений, ключей и кодов.
enum ProblemLog {
    private static let key = "problems"
    private static let lock = NSLock()
    private static var last = ("", Date.distantPast)

    static func add(_ what: String) {
        lock.lock()
        defer { lock.unlock() }
        // Одно и то же подряд (комп выключен, попытки каждые 2 с) — не чаще раза в две минуты
        if last.0 == what, Date().timeIntervalSince(last.1) < 120 { return }
        last = (what, Date())
        let f = DateFormatter()
        f.dateFormat = "dd.MM HH:mm:ss"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        var all = UserDefaults.standard.stringArray(forKey: key) ?? []
        all.append("\(f.string(from: Date())) сб.\(build) \(what)")
        UserDefaults.standard.set(Array(all.suffix(100)), forKey: key)
    }

    static func pending() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return UserDefaults.standard.stringArray(forKey: key) ?? []
    }

    static func sent(_ lines: [String]) {
        lock.lock()
        defer { lock.unlock() }
        let gone = Set(lines)
        UserDefaults.standard.set((UserDefaults.standard.stringArray(forKey: key) ?? []).filter { !gone.contains($0) }, forKey: key)
    }
}

/// Замечает, что экран не отвечает дольше 2 секунд, и записывает это в журнал проблем.
final class HangWatch: @unchecked Sendable {
    static let shared = HangWatch()
    private let lock = NSLock()
    private var active = true
    private var turn = 0           // сменился — приложение сворачивали, замер не считается
    private var running = false

    func set(active: Bool) {
        lock.lock()
        self.active = active
        turn += 1
        lock.unlock()
    }

    private func state() -> (Bool, Int) {
        lock.lock()
        defer { lock.unlock() }
        return (active, turn)
    }

    func start() {
        guard !running else { return }
        running = true
        Thread.detachNewThread { [self] in
            while true {
                Thread.sleep(forTimeInterval: 1)
                let before = state()
                guard before.0 else { continue }
                let began = Date()
                let answered = DispatchSemaphore(value: 0)
                DispatchQueue.main.async { answered.signal() }
                if answered.wait(timeout: .now() + 2) == .success { continue }
                answered.wait()
                if state() == before {
                    ProblemLog.add("приложение зависло на \(Int(Date().timeIntervalSince(began))) с")
                }
            }
        }
    }
}
