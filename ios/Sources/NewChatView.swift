import SwiftUI

struct NewChatView: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    var preset: String? = nil
    let opened: (String) -> Void
    @State private var projects: [Project] = []
    @State private var pick: Project?
    @State private var text = ""
    @State private var busy = false
    @State private var error: String?
    @State private var rules: [Rule] = []
    @State private var ruleOn: Set<String> = []

    var body: some View {
            Form {
                Section("Проект") {
                    if let preset {
                        LabeledContent("Чат в проекте", value: preset)
                    } else {
                        Picker("Папка", selection: $pick) {
                            Text("Определить самому").tag(Project?.none)
                            ForEach(projects) { p in Text(p.name).tag(Project?.some(p)) }
                        }
                    }
                }
                Section("Первое сообщение") {
                    TextField("Что сделать?", text: $text, axis: .vertical).lineLimit(3...10)
                }
                if !rules.isEmpty {
                    Section { RulePicker(rules: rules, project: preset ?? pick?.name ?? "", on: $ruleOn) } header: { Text("Правила") } footer: { Text("Отмеченные правила чат будет соблюдать с первого сообщения.") }
                }
                if let error { Text(error).foregroundStyle(Color.pCoral) }
            }
            .scrollContentBackground(.hidden)
            .background { GlassBackdrop(animated: false) }
            .navigationTitle("Новый чат")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Начать") { Task { await create() } }
                        .disabled(busy || text.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .task {
                if let t = PushHub.shared.newTask { text = t; PushHub.shared.newTask = nil }
                if let t = PushHub.shared.draft { text = t; PushHub.shared.draft = nil }
                rules = (try? await RulesAPI.list(store)) ?? []
                if preset != nil { return }          // проект уже известен — папку определит компьютер
                if store.demo { projects = Demo.projects; return }
                do {
                    let r: ProjectsReply = try await store.api.get("/api/projects")
                    projects = r.items.sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
                } catch {
                    self.error = error.localizedDescription
                }
            }
    }

    private func create() async {
        busy = true
        defer { busy = false }
        do {
            struct R: Decodable { var chat: String }
            let id = UUID().uuidString.lowercased()
            if !ruleOn.isEmpty { try await RulesAPI.setChat(store, chat: id, ids: Array(ruleOn)) }   // до первого сообщения
            let r: R = try await store.api.post("/api/new", ["cwd": pick?.cwd ?? "", "project": preset ?? "", "text": text, "cid": UUID().uuidString, "chat": id])
            if r.chat != id, !ruleOn.isEmpty { try? await RulesAPI.setChat(store, chat: r.chat, ids: Array(ruleOn)) }
            await store.loadChats()
            opened(r.chat)
        } catch {
            self.error = error.localizedDescription
        }
    }
}
