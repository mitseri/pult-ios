import SwiftUI

/// Поиск: по названиям чатов (сразу, в телефоне) и по тексту переписки (спрашиваем комп).
struct SearchResults: View {
    @Environment(Store.self) private var store
    let query: String
    @State private var found: [Hit] = []
    @State private var searched = ""
    @State private var failed = false

    struct Hit: Decodable, Identifiable { let id: String; let text: String }
    private struct Reply: Decodable { let items: [Hit] }

    private var byName: [ChatItem] {
        store.chats.filter {
            ($0.title ?? "").localizedCaseInsensitiveContains(query) || ($0.project ?? "").localizedCaseInsensitiveContains(query)
        }
    }

    /// Совпадения в тексте — только для чатов, которых нет среди найденных по названию.
    private var byText: [(ChatItem, String)] {
        let named = Set(byName.map(\.id))
        return found.compactMap { h in
            guard !named.contains(h.id), let c = store.chats.first(where: { $0.id == h.id }) else { return nil }
            return (c, h.text)
        }
    }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(byName) { c in row(c, c.last_text ?? "") }
            ForEach(byText, id: \.0.id) { c, text in row(c, text) }
            if query.count >= 3 && searched != query && !store.demo {
                HStack(spacing: 8) { ProgressView(); Text("Ищу в переписке…") }
                    .font(.footnote).foregroundStyle(Color.pDim).padding(16)
            } else if byName.isEmpty && byText.isEmpty {
                Text(failed ? "Компьютер не ответил — ищу только по названиям, и там пусто."
                            : query.count < 3 ? "По названиям пусто. Для поиска в переписке нужно хотя бы 3 буквы." : "Ничего не нашёл.")
                    .font(.footnote).foregroundStyle(Color.pDim).padding(16)
            }
        }
        .task(id: query) { await search() }
    }

    private func row(_ c: ChatItem, _ text: String) -> some View {
        VStack(spacing: 0) {
            NavigationLink(value: c.id) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(c.title ?? "Без названия").font(.body.weight(.semibold)).foregroundStyle(Color.pText).lineLimit(1)
                    if let p = c.project, !p.isEmpty { Text(p).font(.caption).foregroundStyle(Color.pBlue).lineLimit(1) }
                    if !text.isEmpty { Text(text).font(.footnote).foregroundStyle(Color.pFog).lineLimit(2).multilineTextAlignment(.leading) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16).padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(GlassPress())
            Rectangle().fill(Color.pLine).frame(height: 1)
        }
    }

    private func search() async {
        found = []; failed = false
        guard query.count >= 3, !store.demo else { return }
        try? await Task.sleep(for: .milliseconds(350))      // ждём, пока допишут слово
        if Task.isCancelled { return }
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let q = query.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        do {
            let r: Reply = try await store.api.get("/api/search?q=" + q)
            if Task.isCancelled { return }
            found = r.items
        } catch {
            if Task.isCancelled { return }
            failed = true
        }
        searched = query
    }
}
