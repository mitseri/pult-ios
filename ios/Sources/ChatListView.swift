import SwiftUI

struct ChatListView: View {
    @Environment(Store.self) private var store
    @State private var showNew = false
    @State private var path: [String] = []

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if let e = store.lastError {
                    Text(e).font(.footnote).foregroundStyle(Color.pCoral)
                }
                ForEach(store.chats) { c in
                    NavigationLink(value: c.id) { ChatRow(chat: c) }
                        .listRowBackground(Color.pPanel)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Color.pBg)
            .refreshable { await store.loadChats() }
            .navigationTitle("Чаты")
            .navigationDestination(for: String.self) { id in ChatView(chatID: id) }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Circle().fill(store.online ? Color.pMint : Color.pDim.opacity(0.5)).frame(width: 9, height: 9)
                        .accessibilityLabel(store.online ? "комп на связи" : "нет связи")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showNew = true } label: { Image(systemName: "square.and.pencil") }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Отвязать телефон", role: .destructive) { store.logout() }
                    } label: { Image(systemName: "ellipsis.circle") }
                }
            }
            .sheet(isPresented: $showNew) {
                NewChatView { id in showNew = false; path.append(id) }
            }
        }
        .task {
            store.start(); await store.loadChats()
            if store.demo, CommandLine.arguments.contains("-chat"), let c = store.chats.first { path = [c.id] }
            if store.demo, CommandLine.arguments.contains("-new") { showNew = true }
        }
    }
}

struct StatusBadge: View {
    let status: Store.Status
    var body: some View {
        switch status {
        case .working: label("работает", .pBlue)
        case .queued: label("в очереди", .pDim)
        case .waiting: label("ждёт ответа", .pAmber)
        case .error: label("ошибка", .pCoral)
        case .free: EmptyView()
        }
    }

    private func label(_ t: String, _ c: Color) -> some View {
        Text(t).font(.caption.weight(.semibold)).foregroundStyle(c)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(c.opacity(0.1)).clipShape(Capsule())
    }
}

struct ChatRow: View {
    @Environment(Store.self) private var store
    let chat: ChatItem

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                if (chat.pin ?? 0) > 0 { Image(systemName: "pin.fill").font(.caption2).foregroundStyle(Color.pDim) }
                Text(chat.title ?? "Без названия").font(.body.weight(store.unread(chat) ? .semibold : .regular))
                    .foregroundStyle(Color.pText).lineLimit(1)
                Spacer(minLength: 4)
                if store.unread(chat) { Circle().fill(Color.pBlue).frame(width: 8, height: 8) }
                Text(ago(chat.last_at)).font(.caption).foregroundStyle(Color.pDim)
            }
            HStack(spacing: 6) {
                StatusBadge(status: store.status(chat))
                Text(chat.project ?? "").font(.caption).foregroundStyle(Color.pDim).lineLimit(1)
            }
            if let t = chat.last_text, !t.isEmpty {
                Text((chat.last_who == "me" ? "Ты: " : "") + t).font(.subheadline).foregroundStyle(Color.pFog).lineLimit(2)
            }
        }
        .padding(.vertical, 4)
    }
}

func ago(_ t: Double?) -> String {
    guard let t, t > 0 else { return "" }
    let d = Date(timeIntervalSince1970: t)
    let s = Date().timeIntervalSince(d)
    if s < 60 { return "сейчас" }
    if s < 3600 { return "\(Int(s / 60)) мин" }
    if Calendar.current.isDateInToday(d) { return d.formatted(date: .omitted, time: .shortened) }
    return d.formatted(.dateTime.day().month(.abbreviated))
}
