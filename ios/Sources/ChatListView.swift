import SwiftUI

struct ChatListView: View {
    @Environment(Store.self) private var store
    @AppStorage("layout") private var layout = "tiles"   // tiles / panel
    @AppStorage("theme") private var theme = "system"
    @AppStorage("listMode") private var mode = "projects"   // projects / mine / all
    @AppStorage("favChats") private var favRaw = ""
    @AppStorage("openGroups") private var openRaw = ""      // раскрытые проекты помнятся между запусками
    @AppStorage("lastChat") private var lastChat = ""        // открытый чат помнится между запусками
    private var openGroups: Set<String> {
        get { Set((try? JSONDecoder().decode([String].self, from: Data(openRaw.utf8))) ?? []) }
        nonmutating set { openRaw = (try? JSONEncoder().encode(newValue.sorted())).flatMap { String(data: $0, encoding: .utf8) } ?? "" }
    }
    @State private var showArchive = false
    @State private var editingChat: ChatItem?
    @State private var askUnpair = false
    @State private var query = CommandLine.arguments.contains("-search") ? "чат" : ""
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var path: [String] = []
    static let pcPage = "#pc", rulesPage = "#rules", newPage = "#new", notifyPage = "#notify", invitePage = "#invite", linksPage = "#links", managePage = "#manage", settingsPage = "#settings", boardPage = "#board", ideasPage = "#ideas", filesPage = "#files", helperPage = "#helper", helpPage = "#help", controlPage = "#control"

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if store.showOffline && !store.demo && !store.chats.isEmpty {
                        OfflineBanner().padding(.horizontal, 10)
                    }
                    if let e = store.lastError, store.online || (store.showOffline && store.chats.isEmpty) {
                        Text(e).font(.footnote).foregroundStyle(Color.pCoral).padding(.horizontal, 16)
                    }
                    if store.demo && !CommandLine.arguments.contains("-demo") { DemoBanner() }
                    if query.trimmingCharacters(in: .whitespaces).isEmpty {
                        Summary()
                        modePicker
                        content
                    } else {
                        SearchResults(query: query.trimmingCharacters(in: .whitespaces))
                    }
                }
                .padding(.bottom, 20)
                .background(SideSwipe { step in swipeMode(step) })
            }
            .background { GlassBackdrop() }
            .refreshable { await store.loadChats() }
            .searchable(text: $query, prompt: "Поиск по чатам")
            .scrollDismissesKeyboard(.immediately)
            .navigationTitle("Чаты")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: String.self) { id in
                switch id {
                case Self.pcPage: ComputerView()
                case Self.rulesPage: RulesView()
                case Self.notifyPage: NotifyView()
                case Self.linksPage: LinksView()
                case Self.filesPage: FilesView()
                case Self.boardPage: BoardView { id in path.append(id) }
                case Self.ideasPage: IdeasView { text, project in
                    PushHub.shared.draft = text
                    path.append(project.isEmpty ? Self.newPage : Self.newPage + ":" + project)
                }
                case Self.helperPage: HelperView { id in path = [id] }
                case Self.helpPage: HelpView()
                case Self.controlPage: ControlView { id in path = [id] }
                case Self.invitePage: InviteView()
                case Self.managePage: ManageView()
                case Self.settingsPage: SettingsView(unpair: { askUnpair = true })
                case Self.newPage: NewChatView { id in path = [id] }
                case _ where id.hasPrefix(Self.newPage + ":"): NewChatView(preset: String(id.dropFirst(Self.newPage.count + 1))) { id in path = [id] }
                default: ChatView(chatID: id)
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !store.online && !store.showOffline && !store.demo {
                        ProgressView().controlSize(.mini).accessibilityLabel("подключаюсь")
                    } else {
                        Circle().fill(store.online ? Color.pMint : Color.pDim.opacity(0.5)).frame(width: 9, height: 9)
                            .accessibilityLabel(store.online ? "комп на связи" : "нет связи")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { path.append(Self.pcPage) } label: { Image(systemName: "desktopcomputer") }.accessibilityLabel("Компьютер")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { path.append(Self.newPage) } label: { Image(systemName: "plus") }
                }
                ToolbarItem(placement: .topBarTrailing) { menu }
            }
            .sheet(item: $editingChat) { c in ChatEditor(chat: c, projects: projectNames(store.chats)) }
            .confirmationDialog("Отвязать этот телефон?", isPresented: $askUnpair, titleVisibility: .visible) {
                Button("Отвязать", role: .destructive) { Task { await store.unpair() } }
            } message: { Text("Чтобы вернуться, нужно будет снова отсканировать QR на компьютере.") }
        }
        .onChange(of: PushHub.shared.openChat) { _, id in
            if let id { path = [id]; PushHub.shared.openChat = nil }
        }
        .onChange(of: PushHub.shared.newTask) { _, t in if t != nil { path = [Self.newPage] } }
        .onChange(of: path) { _, p in
            if store.demo { return }
            lastChat = p.count == 1 && store.chats.contains(where: { $0.id == p[0] }) ? p[0] : ""
        }
        .task {
            if PushHub.shared.newTask != nil { path = [Self.newPage] }
            if let id = PushHub.shared.openChat { path = [id]; PushHub.shared.openChat = nil }
            else if path.isEmpty, !store.demo, !lastChat.isEmpty, store.chats.contains(where: { $0.id == lastChat }) { path = [lastChat] }
            store.start(); await store.loadChats()
            let a = CommandLine.arguments
            if store.demo { theme = a.contains("-dark") ? "dark" : "light" }
            if store.demo, a.contains("-panel") { layout = "panel" }
            if store.demo, a.contains("-tiles") { layout = "tiles" }
            if store.demo, a.contains("-chat"), let c = store.chats.first { path = [c.id] }
            if store.demo, a.contains("-new") { path = [Self.newPage] }
            if store.demo, a.contains("-helper") { path = [Self.helperPage] }
            if store.demo, a.contains("-help") { path = [Self.helpPage] }
            if store.demo, a.contains("-control") { path = [Self.controlPage] }
            if store.demo, a.contains("-pc") { path = [Self.pcPage] }
            if store.demo, a.contains("-board") { path = [Self.boardPage] }
            if store.demo, a.contains("-ideas") { path = [Self.ideasPage] }
            if store.demo, a.contains("-files") { path = [Self.filesPage] }
            if store.demo, a.contains("-rules") { path = [Self.rulesPage] }
            if store.demo, a.contains("-notify") { path = [Self.notifyPage] }
            if store.demo, a.contains("-settings") { path = [Self.settingsPage] }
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
            Button { store.markAllRead() } label: { Label("Прочитать всё", systemImage: "checkmark.circle") }
            Button { path.append(Self.controlPage) } label: { Label("Контроль", systemImage: "bell.badge") }
            Button { path.append(Self.helpPage) } label: { Label("Инструкция", systemImage: "book") }
            Button { path.append(Self.helperPage) } label: { Label("Помощник", systemImage: "questionmark.bubble") }
            Button { path.append(Self.settingsPage) } label: { Label("Настройки", systemImage: "gearshape") }
            Button { path.append(Self.managePage) } label: { Label("Проекты и чаты", systemImage: "folder.badge.gearshape") }
            Button { path.append(Self.rulesPage) } label: { Label("Правила", systemImage: "text.badge.checkmark") }
            Button { path.append(Self.filesPage) } label: { Label("Файлы", systemImage: "folder") }
            Button { path.append(Self.boardPage) } label: { Label("Доска", systemImage: "checklist") }
            Button { path.append(Self.ideasPage) } label: { Label("Идеи", systemImage: "lightbulb") }
            Button { path.append(Self.linksPage) } label: { Label("Ссылки", systemImage: "link") }
            Button { path.append(Self.notifyPage) } label: { Label("Уведомления", systemImage: "bell.badge") }
            Button { path.append(Self.invitePage) } label: { Label("Пригласи друга — −50%", systemImage: "gift") }
            Divider()
            Button("Отвязать телефон", role: .destructive) { askUnpair = true }
        } label: { Image(systemName: "slider.horizontal.3") }
    }

    // MARK: - Проекты / Мои / Все

    private var favs: Set<String> { Set(favRaw.split(separator: ",").map(String.init)) }
    private func toggleFav(_ id: String) {
        var f = favs
        if f.contains(id) { f.remove(id) } else { f.insert(id) }
        favRaw = f.sorted().joined(separator: ",")
    }

    private func swipeMode(_ step: Int) {
        guard query.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        let all = ["projects", "mine", "all"]
        let i = (all.firstIndex(of: mode) ?? 0) + step
        if all.indices.contains(i) { withAnimation(.snappy) { mode = all[i] } }
    }

    private var modePicker: some View {
        Picker("Показ", selection: $mode.animation(.snappy)) {
            Text("Проекты").tag("projects")
            Text("Мои").tag("mine")
            Text("Все").tag("all")
        }
        .pickerStyle(.segmented)
        .padding(.horizontal, 16)
    }

    @ViewBuilder private var content: some View {
        if mode == "projects" {
            groups
        } else {
            let live = store.chats.filter { ($0.archive ?? 0) == 0 }
            let fv = favs
            let list = mode == "mine" ? live.filter { fv.contains($0.id) } : live
            if list.isEmpty && mode == "mine" {
                Text("Здесь пока пусто. Зажми любой чат и выбери «В мои» — он появится в этой вкладке.")
                    .font(.footnote).foregroundStyle(Color.pDim).padding(.horizontal, 20).padding(.top, 8)
            } else {
                chatList(list, fv)
            }
            if mode != "mine" { archive }
        }
    }

    @ViewBuilder private var archive: some View {
        let old = store.chats.filter { ($0.archive ?? 0) > 0 }
        if !old.isEmpty {
            Button { withAnimation(.snappy) { showArchive.toggle() } } label: {
                Label("Архив (\(old.count))", systemImage: showArchive ? "chevron.down" : "archivebox")
                    .font(.footnote.weight(.medium)).foregroundStyle(Color.pDim)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            if showArchive { chatList(old, favs) }
        }
    }

    @State private var projectAsk: ProjectAsk?

    private var groups: some View {
        let d = Dictionary(grouping: store.chats.filter { ($0.archive ?? 0) == 0 }) { ($0.project ?? "").isEmpty ? "Без проекта" : $0.project! }
        var latest: [String: Double] = [:]
        for (k, v) in d { latest[k] = v.map { $0.last_at ?? 0 }.max() ?? 0 }
        let names = d.keys.sorted { (latest[$0] ?? 0) > (latest[$1] ?? 0) }
        let opened = openGroups, fv = favs          // читаем настройки один раз за перерисовку, а не на каждый проект и чат
        return LazyVStack(spacing: 8) {
            ForEach(names, id: \.self) { name in
                let items = d[name]!
                let isOpen = opened.contains(name)
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        Button {
                            withAnimation(.snappy) { if isOpen { openGroups.remove(name) } else { openGroups.insert(name) } }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: isOpen ? "folder.fill" : "folder").foregroundStyle(Color.pBlue)
                                Text(name).font(.body.weight(.semibold)).foregroundStyle(Color.pText).lineLimit(1)
                                Spacer(minLength: 6)
                                let busy = items.filter { store.status($0) != .free }.count
                                if busy > 0 { Circle().fill(Color.pMint).frame(width: 7, height: 7) }
                                let fresh = items.filter { store.unread($0) }.count
                                if fresh > 0 { NewMark(text: "\(fresh) нов.") }
                                Text("\(items.count)").font(.caption.monospacedDigit()).foregroundStyle(Color.pDim)
                            }
                            .padding(.leading, 14).padding(.vertical, 12)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .contextMenu { if name != "Без проекта" { ProjectButtons(name: name, closed: false, ask: $projectAsk) } }
                        Button { path.append(name == "Без проекта" ? Self.newPage : Self.newPage + ":" + name) } label: {
                            Image(systemName: "plus.circle.fill").font(.title3).foregroundStyle(Color.pBlue)
                                .padding(.leading, 12).padding(.trailing, 6).padding(.vertical, 8).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).accessibilityLabel("Новый чат в проекте \(name)")
                        Button {
                            withAnimation(.snappy) { if isOpen { openGroups.remove(name) } else { openGroups.insert(name) } }
                        } label: {
                            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Color.pDim)
                                .rotationEffect(.degrees(isOpen ? 90 : 0))
                                .frame(width: 36, height: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).padding(.trailing, 4)
                        .accessibilityLabel(isOpen ? "Свернуть \(name)" : "Развернуть \(name)")
                    }
                    if isOpen {
                        chatList(items, fv).padding(.bottom, 10)
                            .transition(.opacity)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .pGlass(18)
                // тап по свободному месту проекта сворачивает и разворачивает; кнопки и чаты внутри забирают свой тап сами
                .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .onTapGesture {
                    withAnimation(.snappy) { if isOpen { openGroups.remove(name) } else { openGroups.insert(name) } }
                }
                .padding(.horizontal, 16)
            }
        }
        .modifier(ProjectDialogs(ask: $projectAsk))
    }

    @ViewBuilder private func chatList(_ list: [ChatItem], _ fv: Set<String>) -> some View {
        if layout == "tiles" {
            GlassGroup {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: typeSize.isAccessibilitySize ? 1 : 2), spacing: 10) {
                    ForEach(list) { c in
                        NavigationLink(value: c.id) { ChatTile(chat: c, fav: fv.contains(c.id)) }.buttonStyle(GlassPress())
                            .contextMenu { favButton(c) }
                    }
                }
            }
            .padding(.horizontal, 10)
        } else {
            LazyVStack(spacing: 0) {
                ForEach(list) { c in
                    NavigationLink(value: c.id) { ChatRow(chat: c, fav: fv.contains(c.id)) }.buttonStyle(GlassPress())
                        .contextMenu { favButton(c) }
                    Rectangle().fill(Color.pLine).frame(height: 1)
                }
            }
            .overlay(alignment: .top) { Rectangle().fill(Color.pLine).frame(height: 1) }
        }
    }

    @ViewBuilder private func favButton(_ c: ChatItem) -> some View {
        Button { editingChat = c } label: { Label("Изменить", systemImage: "pencil") }
        Button { toggleFav(c.id) } label: {
            Label(favs.contains(c.id) ? "Убрать из «Мои»" : "В мои", systemImage: favs.contains(c.id) ? "star.slash" : "star")
        }
    }
}

/// Плашка: комп не отвечает.
struct OfflineBanner: View {
    @Environment(Store.self) private var store

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "wifi.exclamationmark").foregroundStyle(Color.pAmber)
            VStack(alignment: .leading, spacing: 2) {
                Text(store.offlineTitle).font(.subheadline.weight(.semibold)).foregroundStyle(Color.pText)
                Text(store.offlineHint + " Переподключаюсь сам.").font(.caption).foregroundStyle(Color.pDim)
            }
            Spacer(minLength: 0)
            ProgressView().controlSize(.small).tint(Color.pDim)
        }
        .padding(12)
        .pGlass(16, tint: .pAmber)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Сводка «работает / ждёт / ошибка»; нажатие раскрывает состояние: лимиты, ПК, идущие чаты

struct Summary: View {
    @Environment(Store.self) private var store
    @State private var lim: LimitsReply?
    @State private var open = CommandLine.arguments.contains("-status")   // -status: раскрыто для скриншота сборки

    var body: some View {
        let live = store.chats.filter { ($0.archive ?? 0) == 0 }
        let st = live.map { store.status($0) }
        let busy = zip(live, st).filter { $0.1 != .free }.map { $0.0 }
        VStack(spacing: 0) {
            Button { withAnimation(.snappy) { open.toggle() } } label: {
                HStack(spacing: 12) {
                    cell(st.filter { $0 == .working || $0 == .queued }.count, "работает", .pMint)
                    cell(st.filter { $0 == .waiting }.count, "ждёт", .pAmber)
                    cell(st.filter { $0 == .error }.count, "ошибка", .pCoral)
                    Spacer(minLength: 0)
                    if let w = lim?.seven_day?.used_percentage, !open {
                        Text("лимит \(w)%").font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(w >= 90 ? Color.pCoral : w >= 75 ? Color.pAmber : Color.pDim)
                            .lineLimit(1).fixedSize()
                    }
                    Image(systemName: "chevron.down").font(.caption.weight(.semibold)).foregroundStyle(Color.pDim)
                        .rotationEffect(.degrees(open ? 180 : 0))
                }
                .padding(.horizontal, 14).padding(.vertical, 9)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(open ? "Свернуть состояние" : "Показать состояние: лимиты Claude, компьютер и идущие чаты")

            if open {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 0) {
                        Ring(value: lim?.seven_day?.used_percentage, title: "неделя", sub: reset(lim?.seven_day?.resets_at), hint: "Недельный лимит Claude")
                        Ring(value: lim?.five_hour?.used_percentage, title: "5 часов", sub: reset(lim?.five_hour?.resets_at), hint: "Лимит Claude за 5 часов")
                        Ring(value: lim?.pc?.cpu, title: "процессор", sub: "ПК", hint: "Загрузка процессора компьютера")
                        Ring(value: lim?.pc?.ram, title: "память", sub: "ПК", hint: "Занятая память компьютера")
                    }
                    if busy.isEmpty {
                        Text("Сейчас ни один чат не работает.").font(.caption).foregroundStyle(Color.pDim)
                    } else {
                        Rectangle().fill(Color.pLine).frame(height: 1)
                        ForEach(busy) { c in
                            let s = store.status(c)
                            NavigationLink(value: c.id) {
                                HStack(spacing: 8) {
                                    Circle().fill(s.color).frame(width: 7, height: 7)
                                    Text(c.title ?? c.project ?? "Чат").font(.subheadline).foregroundStyle(Color.pText).lineLimit(1)
                                    Spacer(minLength: 6)
                                    Text(s.label ?? "").font(.caption).foregroundStyle(s.color).lineLimit(1).fixedSize()
                                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(Color.pDim)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.horizontal, 14).padding(.bottom, 12)
                .transition(.opacity)
            }
        }
        .task(id: open) {
            // свёрнуто — раз в минуту; раскрыто — каждые 5 секунд
            repeat {
                if let l = await LimitsReply.load(store) { lim = l }
                if store.demo { break }
                try? await Task.sleep(for: .seconds(open ? 5 : 60))
            } while !Task.isCancelled
        }
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .pGlass(20)
        .padding(.horizontal, 16)
    }

    private func reset(_ t: Double?) -> String? {
        guard let t else { return nil }
        let s = t - Date().timeIntervalSince1970
        if s <= 0 { return "сброс сейчас" }
        if s < 3600 { return "сброс \(Int(s / 60)) мин" }
        if s < 86_400 { return "сброс \(Int(s / 3600)) ч" }
        return "сброс \(Int(s / 86_400)) дн"
    }

    private func cell(_ n: Int, _ t: String, _ c: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(n > 0 ? c : Color.pDim.opacity(0.4)).frame(width: 7, height: 7)
            Text("\(n)").font(.subheadline.weight(.bold).monospacedDigit()).foregroundStyle(n > 0 ? c : Color.pText)
            Text(t).font(.caption).foregroundStyle(Color.pDim).lineLimit(1).minimumScaleFactor(0.8)
        }
    }
}

/// Кольцо с процентом: зелёное, жёлтое от 75, красное от 90; нет данных — прочерк.
struct Ring: View {
    let value: Int?, title: String, sub: String?, hint: String

    var body: some View {
        let v = value ?? 0
        let c: Color = v >= 90 ? .pCoral : v >= 75 ? .pAmber : .pMint
        VStack(spacing: 4) {
            ZStack {
                Circle().stroke(Color.pDim.opacity(0.2), lineWidth: 5)
                Circle().trim(from: 0, to: CGFloat(min(max(v, 0), 100)) / 100)
                    .stroke(c, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.easeOut(duration: 0.5), value: v)
                Text(value.map { "\($0)" } ?? "—").font(.subheadline.weight(.bold).monospacedDigit()).foregroundStyle(Color.pText)
            }
            .frame(width: 54, height: 54)
            Text(title).font(.caption).foregroundStyle(Color.pText).lineLimit(1).minimumScaleFactor(0.7)
            if let sub { Text(sub).font(.caption2).foregroundStyle(Color.pDim).lineLimit(1).minimumScaleFactor(0.7) }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(value.map { "\(hint): \($0) процентов" } ?? "\(hint): нет данных")
    }
}

/// Плашка демо-режима: что это и как подключить свой компьютер.
struct DemoBanner: View {
    @Environment(Store.self) private var store
    @State private var paywall = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "play.rectangle").foregroundStyle(Color.pBlue)
            VStack(alignment: .leading, spacing: 2) {
                Text("Компьютер не подключён").font(.subheadline.weight(.semibold)).foregroundStyle(Color.pText)
                Text("Это чаты для примера, писать нельзя. Подключи Windows или Mac — откроются все функции.").font(.caption).foregroundStyle(Color.pDim)
            }
            Spacer(minLength: 0)
            VStack(spacing: 6) {
                Button("Подключить") { store.logout() }.font(.caption.weight(.semibold)).buttonStyle(.bordered)
                Button("Подписка") { paywall = true }.font(.caption2).foregroundStyle(Color.pBlue)
            }
        }
        .padding(12)
        .pGlass(16, tint: .pBlue)
        .sheet(isPresented: $paywall) { NavigationStack { PaywallView() } }
        .padding(.horizontal, 10)
    }
}

struct LimitsReply: Decodable {
    struct Part: Decodable { var used_percentage: Int?; var resets_at: Double? }
    struct PC: Decodable { var cpu: Int?; var ram: Int? }
    var five_hour: Part?
    var seven_day: Part?
    var pc: PC?

    @MainActor static func load(_ store: Store) async -> LimitsReply? {
        if store.demo {
            let now = Date().timeIntervalSince1970
            return LimitsReply(five_hour: .init(used_percentage: 31, resets_at: now + 7_400), seven_day: .init(used_percentage: 67, resets_at: now + 260_000), pc: .init(cpu: 23, ram: 58))
        }
        return try? await store.api.get("/api/limits")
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
    var fav = false

    var body: some View {
        let st = store.status(chat)
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Text(chat.project ?? "").font(.caption2).foregroundStyle(Color.pDim).lineLimit(1)
                Spacer(minLength: 2)
                Text(ago(chat.last_at)).font(.caption2.monospacedDigit()).foregroundStyle(Color.pDim).lineLimit(1).fixedSize()
                if fav { Image(systemName: "star.fill").font(.caption2).foregroundStyle(Color.pAmber) }
                if (chat.pin ?? 0) > 0 { Image(systemName: "pin.fill").font(.caption2).foregroundStyle(Color.pDim) }
            }
            Text(chat.title ?? "Без названия").font(.subheadline.weight(.bold)).foregroundStyle(Color.pText).lineLimit(1)
            HStack(spacing: 6) {
                if store.unread(chat) { NewMark() }
                StatusBadge(status: st)
            }
            if let t = chat.last_text, !t.isEmpty {
                Text((chat.last_who == "me" ? "Ты: " : "") + t).font(.caption).foregroundStyle(Color.pFog).lineLimit(2)
            }
        }
        .padding(13)
        .frame(maxWidth: .infinity, minHeight: 116, alignment: .topLeading)
        .pGlass(18, tint: st == .free || st == .queued ? nil : st.color.opacity(0.3))
        .overlay { if store.unread(chat) { RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.pBlue, lineWidth: 2) } }
        .contentShape(RoundedRectangle(cornerRadius: 18))
    }
}

/// Строка пульта: огонёк состояния, моноширинные подписи.
struct ChatRow: View {
    @Environment(Store.self) private var store
    let chat: ChatItem
    var fav = false

    var body: some View {
        let st = store.status(chat)
        HStack(alignment: .top, spacing: 10) {
            Circle().fill(st.color).frame(width: 9, height: 9)
                .padding(.top, 6)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if fav { Image(systemName: "star.fill").font(.caption2).foregroundStyle(Color.pAmber) }
                    if (chat.pin ?? 0) > 0 { Image(systemName: "pin.fill").font(.caption2).foregroundStyle(Color.pDim) }
                    Text(chat.title ?? "Без названия").font(.body.weight(.semibold)).foregroundStyle(Color.pText).lineLimit(1)
                    Spacer(minLength: 4)
                    if store.unread(chat) { NewMark() }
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

/// Метка непрочитанного.
struct NewMark: View {
    var text = "НОВОЕ"
    var body: some View {
        Text(text).font(.caption2.weight(.heavy)).foregroundStyle(.white).lineLimit(1).fixedSize()
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(Color.pBlue, in: Capsule())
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

/// Свайп влево/вправо по списку. UIKit-жест начинается только на горизонтальном движении:
/// прокрутке не мешает, а начавшись, отменяет нажатие на строку под пальцем.
private struct SideSwipe: UIViewRepresentable {
    var on: (Int) -> Void   // +1 — вкладка правее (палец влево), -1 — левее

    func makeCoordinator() -> Coordinator { Coordinator(on: on) }
    func makeUIView(context: Context) -> Probe {
        let v = Probe()
        v.isUserInteractionEnabled = false
        v.pan.addTarget(context.coordinator, action: #selector(Coordinator.moved(_:)))
        v.pan.delegate = context.coordinator
        return v
    }
    func updateUIView(_ v: Probe, context: Context) { context.coordinator.on = on }
    static func dismantleUIView(_ v: Probe, coordinator: Coordinator) { v.pan.view?.removeGestureRecognizer(v.pan) }

    final class Probe: UIView {
        let pan = UIPanGestureRecognizer()
        override func didMoveToWindow() {
            super.didMoveToWindow()
            var s = superview
            while let v = s, !(v is UIScrollView) { s = v.superview }
            s?.addGestureRecognizer(pan)
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var on: (Int) -> Void
        init(on: @escaping (Int) -> Void) { self.on = on }

        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard let p = g as? UIPanGestureRecognizer else { return true }
            let v = p.velocity(in: p.view)
            return abs(v.x) > abs(v.y) * 1.5
        }

        @objc func moved(_ p: UIPanGestureRecognizer) {
            guard p.state == .ended else { return }
            let t = p.translation(in: p.view), v = p.velocity(in: p.view)
            if abs(t.x) > abs(t.y), abs(t.x) > 60 || abs(v.x) > 700 { on(t.x < 0 ? 1 : -1) }
        }
    }
}
