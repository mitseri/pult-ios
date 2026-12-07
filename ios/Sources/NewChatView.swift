import SwiftUI

struct NewChatView: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    let opened: (String) -> Void
    @State private var projects: [Project] = []
    @State private var pick: Project?
    @State private var text = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Проект") {
                    Picker("Папка", selection: $pick) {
                        Text("Выбери").tag(Project?.none)
                        ForEach(projects) { p in Text(p.name).tag(Project?.some(p)) }
                    }
                }
                Section("Первое сообщение") {
                    TextField("Что сделать?", text: $text, axis: .vertical).lineLimit(3...10)
                }
                if let error { Text(error).foregroundStyle(Color.pCoral) }
            }
            .navigationTitle("Новый чат")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Начать") { Task { await create() } }
                        .disabled(busy || pick == nil || text.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .task {
                if store.demo { projects = Demo.projects; return }
                do {
                    let r: ProjectsReply = try await store.api.get("/api/projects")
                    projects = r.items.sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
                } catch {
                    self.error = error.localizedDescription
                }
            }
        }
    }

    private func create() async {
        guard let pick else { return }
        busy = true
        defer { busy = false }
        do {
            struct R: Decodable { var chat: String }
            let r: R = try await store.api.post("/api/new", ["cwd": pick.cwd, "text": text, "cid": UUID().uuidString,
                                                             "chat": UUID().uuidString.lowercased()])
            await store.loadChats()
            opened(r.chat)
        } catch {
            self.error = error.localizedDescription
        }
    }
}
