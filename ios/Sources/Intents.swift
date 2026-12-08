import AppIntents

/// Siri и «Команды»: «Новая задача в Пульте» — открывает новый чат с надиктованным текстом.
struct NewTaskIntent: AppIntent {
    static let title: LocalizedStringResource = "Новая задача"
    static let description = IntentDescription("Открыть Пульт с новой задачей для Claude.")
    static let openAppWhenRun = true

    @Parameter(title: "Задача", requestValueDialog: "Что сделать?")
    var task: String

    func perform() async throws -> some IntentResult {
        let t = task
        await MainActor.run { PushHub.shared.newTask = t }
        return .result()
    }
}

struct PultShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: NewTaskIntent(),
                    phrases: ["Новая задача в \(.applicationName)", "Задача для \(.applicationName)"],
                    shortTitle: "Новая задача", systemImageName: "plus.bubble")
    }
}
