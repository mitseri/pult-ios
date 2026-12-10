import SwiftUI

struct Idea: Decodable, Identifiable, Equatable {
    var id: String
    var text: String
    var project: String?
    var at: Double?
    var done: Bool?
}

struct IdeasReply: Decodable { var items: [Idea] }

/// «Идеи»: записал на ходу, потом одним нажатием отдал в работу новому чату.
struct IdeasView: View {
    @Environment(Store.self) private var store
    var startChat: (String, String) -> Void      // текст идеи, проект

    @State private var items: [Idea] = []
    @State private var loaded = false
    @State private var draft = ""
    @State private var project = ""
    @State private var editing: Idea?
    @State private var error: String?
    @State private var busy = false

    private var projects: [String] { projectNames(store.chats) }

    var body: some View {
        List {
            Section {
                TextField("Что пришло в голову", text: $draft, axis: .vertical).lineLimit(2...8)
                Picker("Проект", selection: $project) {
                    Text("Без проекта").tag("")
                    ForEach(projects, id: \.self) { Text($0).tag($0) }
                }
                Button { Task { await add() } } label: {
                    Label("Записать идею", systemImage: "lightbulb").font(.headline).frame(maxWidth: .infinity)
                }
                .disabled(busy || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } footer: {
                Text("Надиктовать можно микрофоном на клавиатуре.")
            }
            if let error { Text(error).font(.footnote).foregroundStyle(Color.pCoral) }
            section("Ждут своего часа", items.filter { !($0.done ?? false) })
            section("Сделано", items.filter { $0.done ?? false })
            if loaded && items.isEmpty {
                Text("Пока ни одной идеи").foregroundStyle(Color.pDim)
            }
        }
        .scrollContentBackground(.hidden)
        .background { GlassBackdrop(animated: false) }
        .navigationTitle("Идеи")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editing) { x in
            IdeaEditor(idea: x, projects: projects) { text, project in
                Task { await op(["op": "edit", "id": x.id, "text": text, "project": project]) }
            }
        }
        .refreshable { await load() }
        .task { await load() }
    }

    @ViewBuilder private func section(_ title: String, _ list: [Idea]) -> some View {
        if !list.isEmpty {
            Section(title) {
                ForEach(list) { x in row(x) }
            }
        }
    }

    private func row(_ x: Idea) -> some View {
        let done = x.done ?? false
        return HStack(alignment: .top, spacing: 10) {
            Button { editing = x } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(x.text).foregroundStyle(done ? Color.pDim : Color.pText).lineLimit(6)
                    if let p = x.project, !p.isEmpty { Text(p).font(.caption).foregroundStyle(Color.pDim) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            Menu {
                Button { startChat(x.text, x.project ?? "") } label: { Label("В работу — новый чат", systemImage: "paperplane") }
                Button { Task { await op(["op": "done", "id": x.id, "on": !done]) } } label: {
                    Label(done ? "Вернуть" : "Сделано", systemImage: done ? "arrow.uturn.backward" : "checkmark")
                }
                Button { editing = x } label: { Label("Изменить", systemImage: "pencil") }
                Button(role: .destructive) { Task { await op(["op": "del", "id": x.id]) } } label: { Label("Удалить", systemImage: "trash") }
            } label: {
                Image(systemName: "ellipsis.circle").font(.title3).foregroundStyle(Color.pAmber)
            }
            .accessibilityLabel("Действия с идеей")
        }
        .swipeActions {
            Button(role: .destructive) { Task { await op(["op": "del", "id": x.id]) } } label: { Label("Удалить", systemImage: "trash") }
        }
    }

    private func load() async {
        defer { loaded = true }
        if store.demo {
            items = [Idea(id: "d1", text: "Тёмная тема для страницы отчётов", project: projects.first, done: false),
                     Idea(id: "d2", text: "Раз в неделю присылать сводку по проектам", project: "", done: true)]
            return
        }
        do {
            let r: IdeasReply = try await store.api.get("/api/ideas")
            items = r.items
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    @discardableResult
    private func op(_ body: [String: Any]) async -> Bool {
        if store.demo { store.askPC = true; return false }
        do {
            let r: IdeasReply = try await store.api.post("/api/ideas", body)
            items = r.items
            error = nil
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    private func add() async {
        busy = true
        defer { busy = false }
        if await op(["op": "add", "text": draft, "project": project]) { draft = "" }
    }
}

private struct IdeaEditor: View {
    @Environment(\.dismiss) private var dismiss
    let idea: Idea
    let projects: [String]
    let save: (String, String) -> Void
    @State private var text = ""
    @State private var project = ""

    var body: some View {
        NavigationStack {
            Form {
                TextField("Идея", text: $text, axis: .vertical).lineLimit(3...12)
                Picker("Проект", selection: $project) {
                    Text("Без проекта").tag("")
                    ForEach(projects, id: \.self) { Text($0).tag($0) }
                }
            }
            .navigationTitle("Идея")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Сохранить") { save(text, project); dismiss() }
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear { text = idea.text; project = idea.project ?? "" }
        }
    }
}
