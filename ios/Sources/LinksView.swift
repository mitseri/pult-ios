import SwiftUI

/// Сохранённая ссылка на сайт или страницу.
struct SavedLink: Codable, Identifiable, Hashable {
    var id = UUID().uuidString
    var url: String
    var title: String
    var folder: String
    var date: Double = Date().timeIntervalSince1970
}

struct PCLink: Decodable { var url: String; var title: String; var folder: String }
struct PCLinks: Decodable { var items: [PCLink] }

/// Хранилище ссылок на телефоне (UserDefaults), общее для страницы «Ссылки» и меню в чате.
@MainActor
@Observable
final class LinksStore {
    static let shared = LinksStore()
    private let key = "savedLinks"
    var items: [SavedLink] = []

    init() {
        if let d = UserDefaults.standard.data(forKey: key), let a = try? JSONDecoder().decode([SavedLink].self, from: d) { items = a }
    }
    private func persist() {
        if let d = try? JSONEncoder().encode(items) { UserDefaults.standard.set(d, forKey: key) }
    }
    var folders: [String] {
        let f = Set(items.map(\.folder).filter { !$0.isEmpty })
        return f.sorted { $0.localizedCompare($1) == .orderedAscending }
    }
    func has(_ url: String) -> Bool { items.contains { $0.url == url } }
    func add(url: String, title: String = "", folder: String = "") {
        let u = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !u.isEmpty, !has(u) else { return }
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        items.insert(SavedLink(url: u, title: t.isEmpty ? (URL(string: u)?.host ?? u) : t, folder: folder), at: 0)
        persist()
    }
    func update(_ l: SavedLink) {
        if let i = items.firstIndex(where: { $0.id == l.id }) { items[i] = l; persist() }
    }
    func remove(_ l: SavedLink) { items.removeAll { $0.id == l.id }; persist() }

    /// Ссылки с компьютера берём один раз: удалённая на телефоне не возвращается.
    func importPC(_ list: [PCLink]) {
        var seen = Set(UserDefaults.standard.stringArray(forKey: "importedLinks") ?? [])
        for l in list.reversed() where !seen.contains(l.url) {
            add(url: l.url, title: l.title, folder: l.folder)
            seen.insert(l.url)
        }
        UserDefaults.standard.set(Array(seen), forKey: "importedLinks")
    }

    /// Ссылки из текста сообщения.
    static func urls(in s: String) -> [String] {
        guard let det = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return [] }
        let r = det.matches(in: s, range: NSRange(s.startIndex..., in: s))
        var out: [String] = []
        for m in r { if let u = m.url?.absoluteString, u.hasPrefix("http"), !out.contains(u) { out.append(u) } }
        return Array(out.prefix(6))
    }
}

/// Страница «Ссылки»: сайты, которые сделал или нашёл Claude. Добавить: «+», из буфера или удержанием ссылки в чате.
struct LinksView: View {
    @Environment(Store.self) private var store
    @Environment(\.openURL) private var openURL
    @State private var links = LinksStore.shared
    @State private var edit: SavedLink?
    @State private var adding = false
    @State private var folderFilter = ""

    private var shown: [SavedLink] { folderFilter.isEmpty ? links.items : links.items.filter { $0.folder == folderFilter } }

    var body: some View {
        List {
            if !links.folders.isEmpty {
                Section {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            chip("Все", "")
                            ForEach(links.folders, id: \.self) { chip($0, $0) }
                        }
                    }
                    .listRowBackground(Color.clear).listRowInsets(EdgeInsets())
                }
            }
            if links.items.isEmpty {
                Section {
                    VStack(spacing: 10) {
                        Image(systemName: "link.badge.plus").font(.largeTitle).foregroundStyle(Color.pDim)
                        Text("Ссылок пока нет").font(.headline).foregroundStyle(Color.pText)
                        Text("Удержи ссылку в сообщении Claude и выбери «Добавить в Ссылки», либо нажми «+».")
                            .font(.footnote).foregroundStyle(Color.pFog).multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 24)
                }
            }
            ForEach(shown) { l in
                Button { if let u = URL(string: l.url) { openURL(u) } } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(l.title).font(.body.weight(.semibold)).foregroundStyle(Color.pText).lineLimit(2)
                        Text(l.url).font(.footnote).foregroundStyle(Color.pFog).lineLimit(1)
                        if !l.folder.isEmpty { Text(l.folder).font(.caption.weight(.medium)).foregroundStyle(Color.pBlue) }
                    }.padding(.vertical, 2)
                }
                .contextMenu {
                    Button { edit = l } label: { Label("Изменить", systemImage: "pencil") }
                    Button { UIPasteboard.general.string = l.url } label: { Label("Скопировать", systemImage: "doc.on.doc") }
                    Button(role: .destructive) { links.remove(l) } label: { Label("Удалить", systemImage: "trash") }
                }
                .swipeActions { Button("Удалить", role: .destructive) { links.remove(l) } }
            }
        }
        .scrollContentBackground(.hidden)
        .background { GlassBackdrop(animated: false) }
        .navigationTitle("Ссылки")
        .task { if let r: PCLinks = try? await store.api.get("/api/links") { links.importPC(r.items) } }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    if let s = UIPasteboard.general.string, let u = LinksStore.urls(in: s).first { links.add(url: u) } else { adding = true }
                } label: { Image(systemName: "doc.on.clipboard") }.accessibilityLabel("Добавить из буфера")
                Button { adding = true } label: { Image(systemName: "plus") }.accessibilityLabel("Добавить ссылку")
            }
        }
        .sheet(isPresented: $adding) { LinkEditor(link: SavedLink(url: "", title: "", folder: ""), isNew: true) }
        .sheet(item: $edit) { l in LinkEditor(link: l, isNew: false) }
    }

    private func chip(_ name: String, _ v: String) -> some View {
        Button(name) { folderFilter = v }
            .buttonStyle(.bordered).tint(folderFilter == v ? Color.pAmber : Color.pFog)
            .font(.footnote.weight(.semibold))
    }
}

struct LinkEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var link: SavedLink
    let isNew: Bool
    private let store = LinksStore.shared

    var body: some View {
        NavigationStack {
            Form {
                Section("Адрес") {
                    TextField("https://…", text: $link.url).textInputAutocapitalization(.never).keyboardType(.URL).autocorrectionDisabled()
                }
                Section("Название") { TextField("Например: Сайт для заказов", text: $link.title) }
                Section {
                    TextField("Например: Мои сайты", text: $link.folder)
                    ForEach(store.folders, id: \.self) { f in Button(f) { link.folder = f }.foregroundStyle(Color.pBlue) }
                } header: { Text("Раздел") } footer: { Text("Необязательно. Разделы помогают сортировать ссылки.") }
            }
            .navigationTitle(isNew ? "Новая ссылка" : "Ссылка").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Сохранить") {
                        if isNew { store.add(url: link.url, title: link.title, folder: link.folder) } else { store.update(link) }
                        dismiss()
                    }.disabled(link.url.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}
