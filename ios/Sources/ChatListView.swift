import SwiftUI

struct ChatListView: View {
    @Environment(Store.self) private var store
    @AppStorage("layout") private var layout = "tiles"   // tiles / panel
    @AppStorage("theme") private var theme = "system"
    @State private var askUnpair = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var path: [String] = []
    static let pcPage = "#pc", rulesPage = "#rules", newPage = "#new", notifyPage = "#notify", invitePage = "#invite"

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
            .navigationDestination(for: String.self) { id in
                switch id {
                case Self.pcPage: ComputerView()
                case Self.rulesPage: RulesView()
                case Self.notifyPage: NotifyView()
                case Self.invitePage: InviteView()
                case Self.newPage: NewChatView { id in path = [id] }
                default: ChatView(chatID: id)
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Circle().fill(store.online ? Color.pMint : Color.pDim.opacity(0.5)).frame(width: 9, height: 9)
                        .accessibilityLabel(store.online ? "комп на связи" : "нет связи")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { path.append(Self.pcPage) } label: { Image(systemName: "desktopcomputer") }.accessibilityLabel("Компьютер")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { path.append(Self.newPage) } label: { Image(systemName: "plus") }
                }
                ToolbarItem(placement: .topBarTrailing) { menu }
            }
            .confirmationDialog("Отвязать этот телефон?", isPresented: $askUnpair, titleVisibility: .visible) {
                Button("Отвязать", role: .destructive) { store.logout() }
            } message: { Text("Чтобы вернуться, нужно будет снова отсканировать QR на компьютере.") }
        }
        .onChange(of: PushHub.shared.openChat) { _, id in
            if let id { path = [id]; PushHub.shared.openChat = nil }
        }
        .onChange(of: PushHub.shared.newTask) { _, t in if t != nil { path = [Self.newPage] } }
        .task {
            if PushHub.shared.newTask != nil { path = [Self.newPage] }
            if let id = PushHub.shared.openChat { path = [id]; PushHub.shared.openChat = nil }
            store.start(); await store.loadChats()
            let a = CommandLine.arguments
            if store.demo { theme = a.contains("-dark") ? "dark" : "light" }
            if store.demo, a.contains("-panel") { layout = "panel" }
            if store.demo, a.contains("-tiles") { layout = "tiles" }
            if store.demo, a.contains("-chat"), let c = store.chats.first { path = [c.id] }
            if store.demo, a.contains("-new") { path = [Self.newPage] }
            if store.demo, a.contains("-pc") { path = [Self.pcPage] }
            if store.demo, a.contains("-rules") { path = [Self.rulesPage] }
            if store.demo, a.contains("-notify") { path = [Self.notifyPage] }
            if store.demo, a.contains("-invite") { path = [Self.invitePage] }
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
            Button { path.append(Self.rulesPage) } label: { Label("Правила", systemImage: "text.badge.checkmark") }
            Button { path.append(Self.notifyPage) } label: { Label("Уведомления", systemImage: "bell.badge") }
            Button { path.append(Self.invitePage) } label: { Label("Пригласи друга — −50%", systemImage: "gift") }
            Divider()
            Button("Отвязать телефон", role: .destructive) { askUnpair = true }
        } label: { Image(systemName: "slider.horizontal.3") }
    }

    private var tiles: some View {
        GlassGroup {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: typeSize.isAccessibilitySize ? 1 : 2), spacing: 10) {
                ForEach(store.chats) { c in
                    NavigationLink(value: c.id) { ChatTile(chat: c) }.buttonStyle(GlassPress()).pScroll3D()
                }
            }
        }
        .padding(.horizontal, 16)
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
    @State private var lim: LimitsReply?

    var body: some View {
        let st = store.chats.map { store.status($0) }
        HStack(spacing: 12) {
            cell(st.filter { $0 == .working || $0 == .queued }.count, "работает", .pMint)
            cell(st.filter { $0 == .waiting }.count, "ждёт", .pAmber)
            cell(st.filter { $0 == .error }.count, "ошибка", .pCoral)
            Spacer(minLength: 0)
            if let w = lim?.seven_day?.used_percentage {
                // Недельный лимит Claude: сколько уже потрачено.
                Text("лимит \(w)%").font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(w >= 90 ? Color.pCoral : w >= 75 ? Color.pAmber : Color.pDim)
                    .lineLimit(1).fixedSize()
                    .accessibilityLabel("Недельный лимит Claude потрачен на \(w) процентов"
                                        + ((lim?.five_hour?.used_percentage).map { ", за 5 часов на \($0)" } ?? ""))
            }
        }
        .task(id: store.chats.count) {
            if store.demo { lim = LimitsReply(five_hour: .init(used_percentage: 31), seven_day: .init(used_percentage: 67)); return }
            lim = try? await store.api.get("/api/limits")
        }
        .padding(.horizontal, 14).padding(.vertical, 7)
        .pGlassCapsule()
        .padding(.horizontal, 16)
    }

    private func cell(_ n: Int, _ t: String, _ c: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(n > 0 ? c : Color.pDim.opacity(0.4)).frame(width: 7, height: 7)
            Text("\(n)").font(.subheadline.weight(.bold).monospacedDigit()).foregroundStyle(n > 0 ? c : Color.pText)
            Text(t).font(.caption).foregroundStyle(Color.pDim).lineLimit(1).minimumScaleFactor(0.8)
        }
    }
}

struct LimitsReply: Decodable {
    struct Part: Decodable { var used_percentage: Int? }
    var five_hour: Part?
    var seven_day: Part?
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
        .pGlass(18, tint: st == .free || st == .queued ? nil : st.color.opacity(0.3))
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
