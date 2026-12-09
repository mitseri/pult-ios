import SwiftUI

/// Правило пользователя: текст, который Claude соблюдает в выбранных чатах.
struct Rule: Codable, Identifiable, Hashable {
    var id: String
    var title: String
    var text: String
    var all: Bool
    var projects: [String]
    var chats: [String]

    enum Scope { case all, projects, chats }
    var scope: Scope { all ? .all : !projects.isEmpty ? .projects : .chats }

    var scopeText: String {
        if all { return "Все чаты" }
        var p: [String] = []
        if !projects.isEmpty { p.append(projects.count == 1 ? "Проект \(projects[0])" : "Проектов: \(projects.count)") }
        if !chats.isEmpty { p.append("чатов: \(chats.count)") }
        return p.isEmpty ? "Выключено" : p.joined(separator: " · ")
    }
}

/// Правило с компьютера: общий CLAUDE.md или файл из ~/.claude/rules.
struct PCRule: Decodable, Identifiable, Hashable {
    var id: String
    var title: String
    var file: String?
    var text: String
    var ver: String?
    var ro: Bool?
}

struct RulesReply: Decodable { var items: [Rule]; var pc: [PCRule]? }

@MainActor
enum RulesAPI {
    static func list(_ store: Store) async throws -> [Rule] {
        if store.demo { return Demo.rules }
        let r: RulesReply = try await store.api.get("/api/rules")
        return r.items
    }
    static func listAll(_ store: Store) async throws -> (mine: [Rule], pc: [PCRule]) {
        if store.demo { return (Demo.rules, []) }
        let r: RulesReply = try await store.api.get("/api/rules")
        return (r.items, r.pc ?? [])
    }
    static func savePC(_ store: Store, id: String, text: String, ver: String?) async throws {
        struct R: Decodable { var ok: Bool? }
        let _: R = try await store.api.post("/api/rules/pc", ["id": id, "text": text, "ver": ver ?? ""])
    }
    @discardableResult
    static func save(_ store: Store, _ r: Rule) async throws -> String {
        struct R: Decodable { var id: String }
        let x: R = try await store.api.post("/api/rules/save", ["id": r.id, "title": r.title, "text": r.text, "all": r.all,
                                                               "projects": r.projects, "chats": r.chats])
        return x.id
    }
    static func delete(_ store: Store, _ id: String) async throws {
        struct R: Decodable { var ok: Bool? }
        let _: R = try await store.api.post("/api/rules/del", ["id": id])
    }
    static func setChat(_ store: Store, chat: String, ids: [String]) async throws {
        struct R: Decodable { var ok: Bool? }
        let _: R = try await store.api.post("/api/rules/chat", ["chat": chat, "ids": ids])
    }
}

// MARK: - Список правил

struct RulesView: View {
    @Environment(Store.self) private var store
    @State private var rules: [Rule] = []
    @State private var pc: [PCRule] = []
    @State private var editPC: PCRule?
    @State private var edit: Rule?
    @State private var error: String?
    @State private var loaded = false

    var body: some View {
        List {
            Section {
                Text("Правила — это инструкции, которые Claude соблюдает. Включите правило для всех чатов, для проекта или для отдельных чатов.")
                    .font(.footnote).foregroundStyle(Color.pFog)
                    .listRowBackground(Color.clear).listRowInsets(EdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 4))
            }
            if loaded {
                Section {
                    if pc.isEmpty {
                        Text("Файлы правил с компьютера не пришли. Обнови программу на ПК и потяни список вниз.").font(.footnote).foregroundStyle(Color.pAmber)
                    }
                    ForEach(pc) { r in
                        Button { editPC = r } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(r.title).font(.body.weight(.semibold)).foregroundStyle(Color.pText)
                                Text(r.text).font(.footnote).foregroundStyle(Color.pFog).lineLimit(2)
                            }.padding(.vertical, 2)
                        }
                    }
                } header: { Text("На компьютере") } footer: { Text("Общие правила Claude на ПК: CLAUDE.md и файлы из папки rules. Их можно читать и править.") }
            }
            if loaded && rules.isEmpty {
                Section {
                    VStack(spacing: 10) {
                        Image(systemName: "text.badge.checkmark").font(.largeTitle).foregroundStyle(Color.pDim)
                        Text("Правил пока нет").font(.headline).foregroundStyle(Color.pText)
                        Button("Создать правило") { edit = Rule.blank }.buttonStyle(.borderedProminent)
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 24)
                }
            }
            ForEach(rules) { r in
                Button { edit = r } label: { RuleRow(r: r) }
                    .swipeActions {
                        Button("Удалить", role: .destructive) { Task { await remove(r) } }
                    }
            }
            if let error { Text(error).font(.footnote).foregroundStyle(Color.pCoral) }
        }
        .scrollContentBackground(.hidden)
        .background { GlassBackdrop() }
        .navigationTitle("Правила")
        .sheet(item: $editPC) { r in PCRuleEditor(rule: r) { await load() } }
        .toolbar { ToolbarItem(placement: .topBarTrailing) { Button { edit = Rule.blank } label: { Image(systemName: "plus") } } }
        .navigationDestination(item: $edit) { r in RuleEditor(rule: r) { await load() } }
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        do { let a = try await RulesAPI.listAll(store); rules = a.mine; pc = a.pc; error = nil } catch { self.error = error.localizedDescription }
        loaded = true
    }

    private func remove(_ r: Rule) async {
        withAnimation { rules.removeAll { $0.id == r.id } }
        do { try await RulesAPI.delete(store, r.id) } catch { self.error = error.localizedDescription; await load() }
    }
}

extension Rule {
    static var blank: Rule { Rule(id: "", title: "", text: "", all: true, projects: [], chats: []) }
}

private struct RuleRow: View {
    let r: Rule
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: r.all ? "globe" : r.scope == .projects ? "folder" : "bubble.left.and.bubble.right")
                .font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.pBlue)
                .frame(width: 30, height: 30).background(Color.pBlue.opacity(0.12)).clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 3) {
                Text(r.title).font(.body.weight(.semibold)).foregroundStyle(Color.pText)
                Text(r.text).font(.footnote).foregroundStyle(Color.pFog).lineLimit(2)
                Text(r.scopeText).font(.caption.weight(.medium)).foregroundStyle(Color.pDim)
            }
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Редактор

struct RuleEditor: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State var rule: Rule
    let saved: () async -> Void
    @State private var projects: [Project] = []
    @State private var busy = false
    @State private var error: String?
    @State private var scope: Rule.Scope = .all

    var body: some View {
            Form {
                Section("Название") {
                    TextField("Например: Пиши коротко", text: $rule.title)
                }
                Section {
                    TextField("Что Claude должен соблюдать", text: $rule.text, axis: .vertical).lineLimit(5...14)
                } header: { Text("Правило") } footer: { Text("Пишите как просьбу человеку: «Отвечай по-русски», «Перед правками делай копию».") }
                Section {
                    Picker("Где действует", selection: $scope) {
                        Text("Все чаты").tag(Rule.Scope.all)
                        Text("Проекты").tag(Rule.Scope.projects)
                        Text("Отдельные чаты").tag(Rule.Scope.chats)
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear).listRowInsets(EdgeInsets())
                } footer: {
                    Text(scope == .all ? "Действует во всех чатах, в том числе новых."
                         : scope == .projects ? "Действует во всех чатах выбранных проектов, в том числе новых."
                         : "Включается для чата в его настройках или при создании нового чата.")
                }
                if scope == .projects {
                    Section("Проекты") {
                        ForEach(projects) { p in
                            Button { toggle(p.name) } label: {
                                HStack {
                                    Text(p.name).foregroundStyle(Color.pText)
                                    Spacer()
                                    if rule.projects.contains(p.name) { Image(systemName: "checkmark").foregroundStyle(Color.pBlue) }
                                }
                            }
                        }
                    }
                }
                if let error { Text(error).foregroundStyle(Color.pCoral) }
            }
            .navigationTitle(rule.id.isEmpty ? "Новое правило" : "Правило")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Сохранить") { Task { await save() } }
                        .disabled(busy || rule.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                  || (scope == .projects && rule.projects.isEmpty))
                }
            }
            .task {
                scope = rule.scope
                if store.demo { projects = Demo.projects; return }
                if let r: ProjectsReply = try? await store.api.get("/api/projects") {
                    projects = r.items.sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
                }
            }
    }

    private func toggle(_ name: String) {
        if let i = rule.projects.firstIndex(of: name) { rule.projects.remove(at: i) } else { rule.projects.append(name) }
    }

    private func save() async {
        busy = true; defer { busy = false }
        var r = rule
        r.all = scope == .all
        if scope != .projects { r.projects = [] }
        if r.title.trimmingCharacters(in: .whitespaces).isEmpty { r.title = String(r.text.prefix(40)) }
        do {
            if !store.demo { try await RulesAPI.save(store, r) }
            await saved()
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

// MARK: - Выбор правил для одного чата

/// Галочки «отдельных» правил. Правила «для всех» и «для проекта» показаны, но включены сами.
struct RulePicker: View {
    let rules: [Rule]
    let project: String
    @Binding var on: Set<String>

    var body: some View {
        ForEach(rules) { r in
            let auto = r.all || (!project.isEmpty && r.projects.contains(project))
            Button {
                if auto { return }
                if on.contains(r.id) { on.remove(r.id) } else { on.insert(r.id) }
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(r.title).foregroundStyle(Color.pText)
                        if auto { Text(r.all ? "для всех чатов" : "для этого проекта").font(.caption).foregroundStyle(Color.pDim) }
                    }
                    Spacer()
                    Image(systemName: auto || on.contains(r.id) ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(auto ? Color.pDim : on.contains(r.id) ? Color.pBlue : Color.pLine)
                        .font(.title3)
                }
            }
        }
    }
}

struct ChatRulesView: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    let chatID: String
    let project: String
    @State private var rules: [Rule] = []
    @State private var on: Set<String> = []
    @State private var error: String?

    var body: some View {
            Form {
                if rules.isEmpty {
                    Text("Правил пока нет. Создайте их в разделе «Правила» в меню списка чатов.").foregroundStyle(Color.pFog)
                } else {
                    Section { RulePicker(rules: rules, project: project, on: $on) } footer: { Text("Новое правило Claude получит со следующим сообщением.") }
                }
                if let error { Text(error).foregroundStyle(Color.pCoral) }
            }
            .navigationTitle("Правила чата")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Готово") { Task { await save() } } }
            }
            .task {
                do {
                    rules = try await RulesAPI.list(store)
                    on = Set(rules.filter { $0.chats.contains(chatID) }.map(\.id))
                } catch { self.error = error.localizedDescription }
            }
    }

    private func save() async {
        do {
            if !store.demo { try await RulesAPI.setChat(store, chat: chatID, ids: Array(on)) }
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}


/// Правка файла правил на компьютере (перед записью старая копия сохраняется рядом как .bak).
struct PCRuleEditor: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    let rule: PCRule
    let saved: () async -> Void
    @State private var text = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 8) {
                TextEditor(text: $text).font(.system(.footnote, design: .monospaced)).padding(.horizontal, 8)
                if rule.ro == true { Text("Файл большой — на телефоне показано начало, сохранять нельзя. Открой его на компьютере.").font(.footnote).foregroundStyle(Color.pAmber).padding(.horizontal, 16) }
                else { Text("При сохранении на компьютере появится окно «Разрешить». Старая версия останется в папке rules_history.").font(.footnote).foregroundStyle(Color.pFog).padding(.horizontal, 16) }
                if let error { Text(error).font(.footnote).foregroundStyle(Color.pCoral).padding(.horizontal, 16) }
            }
            .navigationTitle(rule.title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Сохранить") { Task { await save() } }.disabled(busy || rule.ro == true) }
            }
            .onAppear { text = rule.text }
        }
    }

    private func save() async {
        busy = true; defer { busy = false }
        do { try await RulesAPI.savePC(store, id: rule.id, text: text, ver: rule.ver); await saved(); dismiss() }
        catch { self.error = error.localizedDescription }
    }
}
