import SwiftUI

/// Редактор проектов и чатов: переименовать, перенести в другой проект, закрепить, убрать в архив.
enum ManageAPI {
    struct Ok: Decodable { var ok: Bool? }

    @MainActor static func editChat(_ store: Store, id: String, name: String, project: String, pin: Bool, archive: Bool) async throws {
        if store.demo { return }
        let _: Ok = try await store.api.post("/api/edit", ["chat": id, "name": name, "project": project, "pin": pin, "archive": archive])
        await store.loadChats()
    }
    @MainActor static func renameProject(_ store: Store, from: String, to: String) async throws {
        if store.demo { return }
        let _: Ok = try await store.api.post("/api/project/rename", ["from": from, "to": to])
        await store.loadChats()
    }
    /// action: archive, restore или delete (вместе с чатами)
    @MainActor static func projectState(_ store: Store, name: String, action: String) async throws {
        if store.demo { return }
        let _: Ok = try await store.api.post("/api/project/state", ["name": name, "a": action])
        try? await Task.sleep(for: .seconds(1.5))     // компьютеру нужно перестроить список
        await store.loadChats()
    }
    @MainActor static func newProject(_ store: Store, name: String) async throws {
        if store.demo { return }
        let _: Ok = try await store.api.post("/api/project/new", ["name": name])
    }
}

let noProject = "Без проекта"

struct ProjectAsk: Equatable {
    enum Kind { case rename, archive, restore, delete }
    var name: String
    var kind: Kind
}

/// Пункты меню проекта. Само действие выполняет ProjectDialogs.
struct ProjectButtons: View {
    let name: String
    let closed: Bool
    @Binding var ask: ProjectAsk?

    var body: some View {
        Button { ask = ProjectAsk(name: name, kind: .rename) } label: { Label("Переименовать", systemImage: "pencil") }
        Button { ask = ProjectAsk(name: name, kind: closed ? .restore : .archive) } label: {
            Label(closed ? "Вернуть из архива" : "Закрыть, в архив", systemImage: closed ? "tray.and.arrow.up" : "archivebox")
        }
        Button(role: .destructive) { ask = ProjectAsk(name: name, kind: .delete) } label: { Label("Удалить с чатами", systemImage: "trash") }
    }
}

struct ProjectDialogs: ViewModifier {
    @Environment(Store.self) private var store
    @AppStorage("extraProjects") private var extraRaw = ""
    @Binding var ask: ProjectAsk?
    @State private var name = ""
    @State private var newName = ""
    @State private var showRename = false
    @State private var showDelete = false
    @State private var showError = false
    @State private var error = ""

    private var extra: [String] { extraRaw.split(separator: "|").map(String.init) }

    func body(content: Content) -> some View {
        content
            .onChange(of: ask) { _, a in
                guard let a else { return }
                ask = nil
                name = a.name
                switch a.kind {
                case .rename: newName = a.name; showRename = true
                case .delete: showDelete = true
                case .archive: run { try await ManageAPI.projectState(store, name: a.name, action: "archive") }
                case .restore: run { try await ManageAPI.projectState(store, name: a.name, action: "restore") }
                }
            }
            .alert("Переименовать проект", isPresented: $showRename) {
                TextField("Название", text: $newName)
                Button("Сохранить") {
                    let old = name, n = newName.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !n.isEmpty, n != old else { return }
                    run {
                        try await ManageAPI.renameProject(store, from: old, to: n)
                        if extra.contains(old) { extraRaw = extra.map { $0 == old ? n : $0 }.joined(separator: "|") }
                    }
                }
                Button("Отмена", role: .cancel) {}
            }
            .alert("Удалить проект «\(name)»?", isPresented: $showDelete) {
                Button("Удалить с чатами", role: .destructive) {
                    let old = name
                    run {
                        try await ManageAPI.projectState(store, name: old, action: "delete")
                        extraRaw = extra.filter { $0 != old }.joined(separator: "|")
                    }
                }
                Button("Отмена", role: .cancel) {}
            } message: { Text("Проект и все его чаты исчезнут из пульта. Файлы на компьютере останутся.") }
            .alert("Не получилось", isPresented: $showError) {
                Button("Понятно", role: .cancel) {}
            } message: { Text(error) }
    }

    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        Task { @MainActor in
            do { try await work() } catch { self.error = error.localizedDescription; showError = true }
        }
    }
}

func projectNames(_ chats: [ChatItem], extra: [String] = []) -> [String] {
    var s = Set(extra)
    for c in chats { if let p = c.project, !p.isEmpty { s.insert(p) } }
    return s.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
}

struct ManageView: View {
    @Environment(Store.self) private var store
    @AppStorage("extraProjects") private var extraRaw = ""
    @State private var editing: ChatItem?
    @State private var projectAsk: ProjectAsk?
    @State private var newName = ""
    @State private var askNew = false
    @State private var error: String?
    @State private var showArchived = false

    private var extra: [String] { extraRaw.split(separator: "|").map(String.init) }

    var body: some View {
        let names = projectNames(store.chats, extra: extra)
        List {
            Section {
                Text("Нажми на чат, чтобы изменить название, проект, закреп или архив. Проект можно переименовать, закрыть в архив или удалить кнопкой «…» в его заголовке.")
                    .font(.footnote).foregroundStyle(Color.pFog)
                    .listRowBackground(Color.clear).listRowInsets(EdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 4))
                Toggle("Показывать архив", isOn: $showArchived).font(.subheadline)
            }
            if let error { Text(error).font(.footnote).foregroundStyle(Color.pCoral) }
            ForEach(names + [noProject], id: \.self) { name in
                let all = store.chats.filter { name == noProject ? ($0.project ?? "").isEmpty : $0.project == name }
                let closed = !all.isEmpty && all.allSatisfy { ($0.archive ?? 0) > 0 }
                let items = all.filter { showArchived || ($0.archive ?? 0) == 0 }
                if !items.isEmpty || (name != noProject && !showArchived && !closed) {
                    Section {
                        if items.isEmpty { Text("Пока пусто").font(.footnote).foregroundStyle(Color.pDim) }
                        ForEach(items) { c in
                            Button { editing = c } label: {
                                HStack(spacing: 8) {
                                    if (c.pin ?? 0) > 0 { Image(systemName: "pin.fill").font(.caption2).foregroundStyle(Color.pDim) }
                                    Text(c.title ?? "Без названия").foregroundStyle(Color.pText).lineLimit(1)
                                    Spacer(minLength: 4)
                                    if (c.archive ?? 0) > 0 { Text("архив").font(.caption2).foregroundStyle(Color.pDim) }
                                    Image(systemName: "pencil").font(.caption).foregroundStyle(Color.pDim)
                                }
                            }
                        }
                    } header: {
                        HStack {
                            Text(name).textCase(nil)
                            Spacer()
                            Text("\(items.count)").font(.caption.monospacedDigit())
                            if name != noProject {
                                Menu { ProjectButtons(name: name, closed: closed, ask: $projectAsk) } label: {
                                    Image(systemName: "ellipsis.circle").font(.body).frame(width: 32, height: 28)
                                }
                                .accessibilityLabel("Изменить проект \(name)")
                            }
                        }
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background { GlassBackdrop() }
        .navigationTitle("Проекты и чаты")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { newName = ""; askNew = true } label: { Image(systemName: "folder.badge.plus") }.accessibilityLabel("Новый проект")
            }
        }
        .sheet(item: $editing) { c in ChatEditor(chat: c, projects: names) }
        .alert("Новый проект", isPresented: $askNew) {
            TextField("Название", text: $newName)
            Button("Создать") { Task { await create() } }
            Button("Отмена", role: .cancel) {}
        } message: { Text("Создастся папка на компьютере. Потом перенеси в него чаты или начни новый.") }
        .modifier(ProjectDialogs(ask: $projectAsk))
    }

    private func create() async {
        let n = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return }
        do {
            try await ManageAPI.newProject(store, name: n)
            if !extra.contains(n) { extraRaw = (extra + [n]).joined(separator: "|") }
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}

struct ChatEditor: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    let chat: ChatItem
    let projects: [String]
    @State private var name = ""
    @State private var project = ""
    @State private var custom = ""
    @State private var pin = false
    @State private var archive = false
    @State private var busy = false
    @State private var error: String?
    private static let other = "\u{1}new"

    var body: some View {
        NavigationStack {
            Form {
                Section("Название чата") { TextField("Название", text: $name) }
                Section("Проект") {
                    Picker("Проект", selection: $project) {
                        Text(noProject).tag("")
                        ForEach(projects, id: \.self) { Text($0).tag($0) }
                        Text("Новый проект…").tag(Self.other)
                    }
                    if project == Self.other { TextField("Название нового проекта", text: $custom) }
                }
                Section {
                    Toggle("Закрепить", isOn: $pin)
                    Toggle("В архив", isOn: $archive)
                }
                if let error { Text(error).font(.footnote).foregroundStyle(Color.pCoral) }
            }
            .navigationTitle("Изменить чат")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Сохранить") { Task { await save() } }.disabled(busy || name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear {
                name = chat.title ?? ""
                project = chat.project ?? ""
                pin = (chat.pin ?? 0) > 0
                archive = (chat.archive ?? 0) > 0
                if !project.isEmpty && !projects.contains(project) { custom = project; project = Self.other }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func save() async {
        busy = true; defer { busy = false }
        let p = project == Self.other ? custom.trimmingCharacters(in: .whitespacesAndNewlines) : project
        do {
            try await ManageAPI.editChat(store, id: chat.id, name: name.trimmingCharacters(in: .whitespaces), project: p, pin: pin, archive: archive)
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}
