import SwiftUI

struct ChatListView: View {
    @Environment(Store.self) private var store
    @AppStorage("layout") private var layout = "tiles"   // tiles / panel
    @AppStorage("theme") private var theme = "system"
    @State private var showNew = false
    @State private var showRules = false
    @State private var showPC = false
    @State private var askUnpair = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var path: [String] = []

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if !store.online && !store.demo && !store.chats.isEmpty {
                        OfflineBanner().padding(.horizontal, 10)
                    }
                    if let e = store.lastError {
                        Text(e).font(.footnote).foregroundStyle(Color.pCoral).padding(.horizontal, 16)
                    }
                    Summary()
                    if layout == "tiles" { tiles } else { panel }
                }
                .padding(.bottom, 20)
            }
            .background { GlassBackdrop() }
            .refreshable { await store.loadChats() }
            .navigationTitle("Чаты")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: String.self) { id in ChatView(chatID: id) }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Circle().fill(store.online ? Color.pMint : Color.pDim.opacity(0.5)).frame(width: 9, height: 9)
                        .accessibilityLabel(store.online ? "комп на связи" : "нет связи")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showPC = true } label: { Image(systemName: "desktopcomputer") }.accessibilityLabel("Компьютер")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showNew = true } label: { Image(systemName: "plus") }
                }
                ToolbarItem(placement: .topBarTrailing) { menu }
            }
            .sheet(isPresented: $showRules) {
                NavigationStack {
                    RulesView().toolbar { ToolbarItem(placement: .cancellationAction) { Button("Закрыть") { showRules = false } } }
                }
            }
            .sheet(isPresented: $showPC) { ComputerView().preferredColorScheme(theme == "light" ? .light : theme == "dark" ? .dark : nil) }
            .confirmationDialog("Отвязать этот телефон?", isPresented: $askUnpair, titleVisibility: .visible) {
                Button("Отвязать", role: .destructive) { store.logout() }
            } message: { Text("Чтобы вернуться, нужно будет снова отсканировать QR на компьютере.") }
            .sheet(isPresented: $showNew) {
                NewChatView { id in showNew = false; path.append(id) }
            }
        }
        .onChange(of: PushHub.shared.openChat) { _, id in
            if let id { path = [id]; PushHub.shared.openChat = nil }
        }
        .task {
            if let id = PushHub.shared.openChat { path = [id]; PushHub.shared.openChat = nil }
            store.start(); await store.loadChats()
            let a = CommandLine.arguments
            if store.demo { theme = a.contains("-dark") ? "dark" : "light" }
            if store.demo, a.contains("-panel") { layout = "panel" }
            if store.demo, a.contains("-tiles") { layout = "tiles" }
            if store.demo, a.contains("-chat"), let c = store.chats.first { path = [c.id] }
            if store.demo, a.contains("-new") { showNew = true }
            if store.demo, a.contains("-pc") { showPC = true }
            if store.demo, a.contains("-rules") { showRules = true }
        }
    }

    private var menu: some View {
        Menu {
            Picker("Вид", selection: $layout) {
                Label("Плитки", systemImage: "square.grid.2x2").tag("tiles")
                Label("Пульт", systemImage: "list.bullet").tag("panel")
            }
            Picker("Тема", selection: $theme) {
                Text("Как в системе").tag("system")
                Text("Светлая").tag("light")
                Text("Тёмная").tag("dark")
            }
            Button { showRules = true } label: { Label("Правила", systemImage: "text.badge.checkmark") }
            Divider()
            Button("Отвязать телефон", role: .destructive) { askUnpair = true }
        } label: { Image(systemName: "slider.horizontal.3") }
    }

    private var tiles: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: typeSize.isAccessibilitySize ? 1 : 2), spacing: 10) {
            ForEach(store.chats) { c in
                NavigationLink(value: c.id) { ChatTile(chat: c) }.buttonStyle(GlassPress()).pScroll3D()
            }
        }
        .padding(.horizontal, 14)
    }

    private var panel: some View {
        LazyVStack(spacing: 0) {
            ForEach(store.chats) { c in
                NavigationLink(value: c.id) { ChatRow(chat: c) }.buttonStyle(GlassPress())
                Rectangle().fill(Color.pLine).frame(height: 1)
            }
        }
        .overlay(alignment: .top) { Rectangle().fill(Color.pLine).frame(height: 1) }
    }
}

/// Плашка: комп не отвечает.
struct OfflineBanner: View {
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "wifi.exclamationmark").foregroundStyle(Color.pAmber)
            VStack(alignment: .leading, spacing: 2) {
                Text("Компьютер не на связи").font(.subheadline.weight(.semibold)).foregroundStyle(Color.pText)
                Text("Проверь, что он включён и «Пульт» запущен. Переподключаюсь сам.").font(.caption).foregroundStyle(Color.pDim)
            }
            Spacer(minLength: 0)
            ProgressView().controlSize(.small).tint(Color.pDim)
        }
        .padding(12)
        .pGlass(16, tint: .pAmber)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Сводка «работает / ждёт / ошибка»

struct Summary: View {
    @Environment(Store.self) private var store

    var body: some View {
        let st = store.chats.map { store.status($0) }
        HStack(spacing: 12) {
            cell(st.filter { $0 == .working || $0 == .queued }.count, "работает", .pMint)
            cell(st.filter { $0 == .waiting }.count, "ждёт", .pAmber)
            cell(st.filter { $0 == .error }.count, "ошибка", .pCoral)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14).padding(.vertical, 7)
        .pGlassCapsule()
        .padding(.horizontal, 10)
    }

    private func cell(_ n: Int, _ t: String, _ c: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(n > 0 ? c : Color.pDim.opacity(0.4)).frame(width: 7, height: 7)
            Text("\(n)").font(.subheadline.weight(.bold).monospacedDigit()).foregroundStyle(n > 0 ? c : Color.pText)
            Text(t).font(.caption).foregroundStyle(Color.pDim).lineLimit(1).minimumScaleFactor(0.8)
        }
    }
}

// MARK: - Состояния

extension Store.Status {
    var label: String? {
        switch self {
        case .working: "работает"
        case .queued: "в очереди"
        case .waiting: "ждёт ответа"
        case .error: "ошибка"
        case .free: nil
        }
    }
    var color: Color {
        switch self {
        case .working: .pMint
        case .queued: .pDim
        case .waiting: .pAmber
        case .error: .pCoral
        case .free: Color.pDim.opacity(0.4)
        }
    }
    var tile: Color {
        switch self {
        case .working: .pMintSoft
        case .waiting: .pAmberSoft
        case .error: .pCoralSoft
        default: .pPanel
        }
    }
}

struct StatusBadge: View {
    let status: Store.Status
    var body: some View {
        if let l = status.label {
            Text(l.uppercased()).font(.caption2.weight(.bold).monospaced()).foregroundStyle(status.color).lineLimit(1).truncationMode(.tail)
        }
    }
}

/// Плитка: цвет фона = состояние чата.
struct ChatTile: View {
    @Environment(Store.self) private var store
    let chat: ChatItem

    var body: some View {
        let st = store.status(chat)
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Text(chat.project ?? "").font(.caption2).foregroundStyle(Color.pDim).lineLimit(1)
                Spacer(minLength: 2)
                Text(ago(chat.last_at)).font(.caption2.monospacedDigit()).foregroundStyle(Color.pDim).lineLimit(1).fixedSize()
                if (chat.pin ?? 0) > 0 { Image(systemName: "pin.fill").font(.caption2).foregroundStyle(Color.pDim) }
                if store.unread(chat) { Circle().fill(Color.pBlue).frame(width: 8, height: 8) }
            }
            Text(chat.title ?? "Без названия").font(.subheadline.weight(.bold)).foregroundStyle(Color.pText).lineLimit(1)
            StatusBadge(status: st)
            if let t = chat.last_text, !t.isEmpty {
                Text((chat.last_who == "me" ? "Ты: " : "") + t).font(.caption).foregroundStyle(Color.pFog).lineLimit(2)
            }
        }
        .padding(13)
        .frame(maxWidth: .infinity, minHeight: 116, alignment: .topLeading)
        .clipShape(RoundedRectangle(cornerRadius: 18))
        .pGlass(18, tint: st == .free || st == .queued ? nil : st.color)
        .contentShape(RoundedRectangle(cornerRadius: 18))
    }
}

/// Строка пульта: огонёк состояния, моноширинные подписи.
struct ChatRow: View {
    @Environment(Store.self) private var store
    let chat: ChatItem

    var body: some View {
        let st = store.status(chat)
        HStack(alignment: .top, spacing: 10) {
            Circle().fill(st.color).frame(width: 9, height: 9)
                .overlay(Circle().stroke(st.color.opacity(st == .working ? 0.25 : 0), lineWidth: 6))
                .padding(.top, 6)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if (chat.pin ?? 0) > 0 { Image(systemName: "pin.fill").font(.caption2).foregroundStyle(Color.pDim) }
                    Text(chat.title ?? "Без названия").font(.body.weight(.semibold)).foregroundStyle(Color.pText).lineLimit(1)
                    Spacer(minLength: 4)
                    if store.unread(chat) { Circle().fill(Color.pBlue).frame(width: 7, height: 7) }
                    Text(ago(chat.last_at)).font(.caption.monospaced()).foregroundStyle(Color.pDim).lineLimit(1).fixedSize()
                }
                HStack(spacing: 8) {
                    StatusBadge(status: st)
                    Text((chat.project ?? "").uppercased()).font(.caption2.monospaced()).foregroundStyle(Color.pDim).lineLimit(1)
                }
                if let t = chat.last_text, !t.isEmpty {
                    Text((chat.last_who == "me" ? "Ты: " : "") + t).font(.subheadline).foregroundStyle(Color.pFog).lineLimit(1)
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .contentShape(Rectangle())
    }
}

func ago(_ t: Double?) -> String {
    guard let t, t > 0 else { return "" }
    let d = Date(timeIntervalSince1970: t)
    let s = Date().timeIntervalSince(d)
    if s < 60 { return "сейчас" }
    if s < 3600 { return "\(Int(s / 60)) мин" }
    if Calendar.current.isDateInToday(d) { return d.formatted(date: .omitted, time: .shortened) }
    if Calendar.current.isDateInYesterday(d) { return "вчера" }
    return d.formatted(.dateTime.day().month(.abbreviated))
}
