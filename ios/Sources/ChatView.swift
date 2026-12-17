import PhotosUI
import UniformTypeIdentifiers
import SwiftUI
import UserNotifications

/// Набранное, но не отправленное: переживает выход из чата и перезапуск приложения.
enum ChatDrafts {
    private static let prefix = "draft-"
    static func load(_ id: String) -> (text: String, files: [String]) {
        let d = UserDefaults.standard.dictionary(forKey: prefix + id)
        return (d?["t"] as? String ?? "", d?["f"] as? [String] ?? [])
    }
    static func save(_ id: String, _ text: String, _ files: [String]) {
        if text.isEmpty && files.isEmpty { UserDefaults.standard.removeObject(forKey: prefix + id) }
        else { UserDefaults.standard.set(["t": text, "f": files], forKey: prefix + id) }
    }
    static func clear() {
        for k in UserDefaults.standard.dictionaryRepresentation().keys where k.hasPrefix(prefix) {
            UserDefaults.standard.removeObject(forKey: k)
        }
    }
}

struct ChatView: View {
    @Environment(Store.self) private var store
    let chatID: String
    @State private var feed: [FeedItem] = []
    @State private var text = ""
    @State private var photos: [PhotosPickerItem] = []
    @State private var showGallery = false
    @State private var viewportH: CGFloat = 0
    @Environment(\.scenePhase) private var scenePhase
    @State private var showCamera = false
    @State private var showFiles = false
    @State private var attached: [String] = []        // пути файлов на компе
    @State private var uploading = 0
    @State private var sending = false
    @State private var sendTail: Task<Bool, Never>?   // очередь отправки: сообщения уходят по порядку, не мешая друг другу
    @State private var error: String?
    @State private var recorder = VoiceRecorder()
    @State private var voiceDraft: VoiceNote?
    @State private var transcribing = false
    @State private var cancelling = false
    @State private var locked = false
    @GestureState private var holding = false
    @State private var vybor: VyborRef?
    @State private var below = false      // конец ленты ушёл за экран
    @State private var loading = false    // запрос ленты в пути
    @State private var again = false      // пока шёл запрос, пришло новое событие
    @State private var synced = false     // лента уже скачана целиком — дальше дочитываем только новое
    @State private var draftJob: Task<Void, Never>?
    @State private var scrollJob: Task<Void, Never>?
    @State private var entered = false    // вниз при входе — только один раз, не при возврате с других экранов
    @State private var trace = ScrollTrace()
    @State private var skill: Skill?
    @State private var showSkills = false
    @State private var showRules = false
    @State private var showAccess = false
    @State private var drafts: [VyborRef] = []
    @State private var draftKey = ""
    @State private var showLater = false
    @State private var laterBody = ""
    @State private var laterCount = 0
    @State private var showPhrases = false
    @State private var model = ""                     // модель, которой отвечает чат
    @State private var effort = ""

    private var chat: ChatItem? { store.chats.first { $0.id == chatID } }
    private var status: Store.Status { chat.map { store.status($0) } ?? .free }

    var body: some View {
        screen
        .navigationDestination(isPresented: $showAccess) { ChatAccessView(chatID: chatID) }
        .navigationDestination(isPresented: $showRules) { ChatRulesView(chatID: chatID, project: chat?.project ?? "") }
        .navigationDestination(isPresented: $showSkills) { SkillPicker { s in withAnimation(.snappy) { skill = s; if text == "/" { text = "" } } } }
        .navigationDestination(item: $vybor) { v in VyborView(id: v.id) { msg in Task { await send(msg) } } }
        .navigationDestination(isPresented: $showLater) {
            LaterView(chatID: chatID, title: chat?.title ?? "", body0: laterBody) {
                text = ""; attached = []; skill = nil
            }
        }
        .onChange(of: showLater) { _, on in if !on { Task { await countLater() } } }
        .onChange(of: text) { old, new in
            if old.isEmpty && new == "/" { showSkills = true }
            // Черновик пишем не на каждую букву, а когда набор приостановился.
            draftJob?.cancel()
            draftJob = Task {
                try? await Task.sleep(for: .milliseconds(600))
                if !Task.isCancelled { ChatDrafts.save(chatID, text, attached) }
            }
        }
        .onChange(of: store.feedTick) { _, _ in
            // Событие чужого чата ленту этого не трогает.
            if let s = store.feedSid, s != chatID, s != chat?.last_sid { return }
            if store.feedSid == nil { synced = false }      // связь восстановилась — сверяем ленту целиком
            Task { await reload() }
        }
        // Страницы выбора ищем, только когда в ленте появилось новое сообщение, а не на каждую её правку.
        .onChange(of: "\(feed.count).\(feed.last?.k ?? "")") { _, _ in Task { await checkDrafts(force: false) } }
        .onChange(of: vybor) { _, v in if v == nil { Task { await checkDrafts(force: true) } } }
        .onChange(of: PushHub.shared.replyText) { _, _ in
            if let t = PushHub.shared.takeReply(for: chatID) { Task { await send(t) } }
        }
        .onDisappear {
            locked = false; _ = recorder.stop(keep: false); VoicePlayer.shared.stop()
            draftJob?.cancel(); ChatDrafts.save(chatID, text, attached)
        }
        .onChange(of: photos) { _, items in Task { await attach(items) } }
        .photosPicker(isPresented: $showGallery, selection: $photos, maxSelectionCount: 5, matching: .any(of: [.images, .videos]))
        .fullScreenCover(isPresented: $showCamera) {
            CameraPicker { img in
                Task {                                        // сжатие снимка — не на потоке экрана
                    let jpeg = await Task.detached(priority: .userInitiated) { img.jpegData(compressionQuality: 0.85) }.value
                    if let jpeg { await attachData(jpeg, name: "photo_\(Int(Date().timeIntervalSince1970)).jpg") }
                }
            }
            .ignoresSafeArea()
        }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { r in
            guard case .success(let urls) = r else { return }
            Task {
                for u in urls {
                    let ok = u.startAccessingSecurityScopedResource()
                    defer { if ok { u.stopAccessingSecurityScopedResource() } }
                    guard let data = await Task.detached(priority: .userInitiated, operation: { try? Data(contentsOf: u) }).value else { self.error = "Не удалось прочитать файл"; continue }
                    await attachData(data, name: u.lastPathComponent)
                }
            }
        }
        .onChange(of: attached) { _, a in ChatDrafts.save(chatID, text, a) }
    }

    private func sendTrace() {
        store.api.relay?.flushSoon()
    }

    /// Высота длинной ленты уточняется по ходу отрисовки — докручиваем несколько раз; новый вызов отменяет прежний.
    /// Палец на ленте тоже отменяет докрутку: человек листает — вниз не тянем.
    private func toEnd(_ proxy: ScrollViewProxy, why: String = "") {
        ProblemLog.add("лента: вниз по команде (\(why)), сообщений \(feed.count)")
        sendTrace()
        scrollJob?.cancel()
        scrollJob = Task { @MainActor in
            for ms in [0, 100, 350, 800] {
                try? await Task.sleep(for: .milliseconds(ms))
                if Task.isCancelled { return }
                proxy.scrollTo("end", anchor: .bottom)
            }
        }
    }

    private var screen: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    FeedList(feed: feed, working: status == .working, sid: chat.map { $0.last_sid ?? $0.id },
                             onPick: { pick in Task { await send(pick) } }, onVybor: { vybor = $0 },
                             onEnd: { _ in })
                        .equatable()
                        .environment(\.chatID, chatID)
                        // Низ ленты относительно экрана: измеряем сами, метка внизу в ленивом списке врёт.
                        .background(GeometryReader { g in
                            Color.clear.preference(key: FeedBottomKey.self, value: g.frame(in: .named("chatScroll")))
                        })
                }
                .coordinateSpace(name: "chatScroll")
                .background(GeometryReader { g in
                    Color.clear.onAppear { viewportH = g.size.height }.onChange(of: g.size.height) { _, h in viewportH = h }
                })
                .onPreferenceChange(FeedBottomKey.self) { frame in
                    if trace.move(frame, screen: viewportH) { sendTrace() }
                    let far = viewportH > 0 && frame.maxY > viewportH + 80
                    if far != below { withAnimation(.snappy) { below = far } }
                }
                // defaultScrollAnchor(.bottom) убран: на iOS 17 он тянет вниз при любом росте ленты (строка «работаю»). Вход в чат — toEnd в onAppear.
                .scrollDismissesKeyboard(.interactively)
                .modifier(OnUserScroll { scrollJob?.cancel() })
                .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in trace.note("клава+") }
                .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in trace.note("клава-") }
                .onChange(of: feed.last?.k) { _, _ in trace.note("новое \(feed.last?.who ?? "-") всего \(feed.count)") }
                .onChange(of: status == .working) { _, on in trace.note(on ? "работаю+" : "работаю-") }
                // Ниже есть сообщения — маленькая кнопка «в самый низ».
                .overlay(alignment: .bottomTrailing) {
                    if below {
                        Button { trace.press(); toEnd(proxy, why: "стрелка"); sendTrace() } label: {
                            Image(systemName: "chevron.down")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(Color.pText)
                                .frame(width: 38, height: 38)
                                .background(.ultraThinMaterial, in: Circle())
                                .overlay(Circle().stroke(Color.pLine, lineWidth: 1))
                                .contentShape(Circle())
                        }
                        .accessibilityLabel("В самый низ")
                        .padding(.trailing, 14).padding(.bottom, 10)
                        .transition(.opacity)
                    }
                }
                // Автопрокрутки нет: вниз только при входе в чат и по кнопке-стрелке.
                .onAppear {
                    PushClear.chat(chatID)
                    if entered { trace.note("экран снова виден"); ProblemLog.add("лента: экран снова виден"); sendTrace() } else { entered = true; trace.press(); toEnd(proxy, why: "вход в чат") }
                }
                .onChange(of: scenePhase) { _, p in
                    if p == .active { PushClear.chat(chatID) } else { draftJob?.cancel(); ChatDrafts.save(chatID, text, attached) }
                }
                .onChange(of: feed.count) { _, _ in PushClear.chat(chatID) }
            }
            if let error {
                Text(error).font(.footnote).foregroundStyle(Color.pCoral).padding(.horizontal).padding(.top, 6)
            } else if store.showOffline && !store.demo {
                Text(store.offlineTitle + " — переподключаюсь…").font(.footnote).foregroundStyle(Color.pAmber).padding(.horizontal).padding(.top, 6)
            }
            inputBar.dynamicTypeSize(...DynamicTypeSize.accessibility1)
        }
        .background { GlassBackdrop(animated: false) }
        .navigationTitle(chat?.title ?? "Чат")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 1) {
                    Text(chat?.title ?? "Чат").font(.headline).lineLimit(1)
                    StatusBadge(status: status)
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { showAccess = true } label: { Image(systemName: "cursorarrow.rays") }
                    .accessibilityLabel("Доступ к компьютеру")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { showRules = true } label: { Image(systemName: "text.badge.checkmark") }
                    .accessibilityLabel("Правила чата")
            }
        }
        .task {
            if text.isEmpty && attached.isEmpty { (text, attached) = ChatDrafts.load(chatID) }
            if feed.isEmpty, !store.demo, let old: [FeedItem] = DiskCache.load("feed-" + chatID) { feed = old }
            await reload()
            await loadPrefs()
            await countLater()
            if let t = PushHub.shared.takeReply(for: chatID) { await send(t) }
            if store.demo, CommandLine.arguments.contains("-vybor") { vybor = VyborRef(id: "reviews", title: "") }
            if store.demo, CommandLine.arguments.contains("-access") { showAccess = true }
        }
    }

    private static let models = [("sonnet", "Sonnet"), ("opus", "Opus"), ("fable", "Fable"), ("haiku", "Haiku")]
    private static let modelHints = ["sonnet": "умная · токенов средне", "opus": "очень умная · токенов много",
                                     "fable": "самая умная · токенов больше всех", "haiku": "простая · токенов мало"]
    private static let efforts = [("", "Авто"), ("low", "Низкое"), ("medium", "Среднее"), ("high", "Высокое"), ("xhigh", "Очень высокое"), ("max", "Максимум")]

    /// Какой моделью и с каким усилием отвечает чат. Вступает в силу со следующего сообщения.
    private var modelMenu: some View {
        Menu {
            Section("Модель") {
                ForEach(Self.models, id: \.0) { m in
                    Button { Task { await setPref("model", m.0) } } label: {
                        let name = m.1 + " (" + (Self.modelHints[m.0] ?? "") + ")"
                        if model == m.0 { Label(name, systemImage: "checkmark") } else { Text(name) }
                    }
                }
            }
            Section("Усилие") {
                ForEach(Self.efforts, id: \.0) { e in
                    Button { Task { await setPref("effort", e.0) } } label: {
                        if effort == e.0 { Label(e.1, systemImage: "checkmark") } else { Text(e.1) }
                    }
                }
            }
        } label: {
            Label(Self.models.first { $0.0 == model }?.1 ?? "Модель", systemImage: "cpu")
                .font(.footnote.weight(.semibold))
                .padding(.horizontal, 12).padding(.vertical, 7)
                .pGlass(16)
        }
        .foregroundStyle(Color.pText)
        .accessibilityLabel("Модель: " + (Self.models.first { $0.0 == model }?.1 ?? ""))
    }

    private func loadPrefs() async {
        guard !store.demo, let d = try? await store.api.json("/api/prefs?chat=" + chatID), let p = d["prefs"] as? [String: Any] else { return }
        model = p["model"] as? String ?? ""
        effort = p["effort"] as? String ?? ""
    }

    private func setPref(_ key: String, _ v: String) async {
        let old = (model, effort)
        if key == "model" { model = v } else { effort = v }
        do { _ = try await store.api.post("/api/prefs", ["chat": chatID, "prefs": [key: v]]) as PCOK }
        catch { (model, effort) = old; self.error = (error as? APIError)?.message ?? error.localizedDescription }
    }

    private var draftBar: some View {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(drafts) { d in
                        Button { vybor = d } label: {
                            Label("Черновик: " + d.title, systemImage: "square.and.pencil")
                                .font(.footnote.weight(.semibold)).lineLimit(1)
                                .padding(.horizontal, 12).padding(.vertical, 8)
                                .pGlass(16)
                        }
                        .foregroundStyle(Color.pText)
                        .accessibilityHint("Открыть незаконченный выбор")
                    }
                }
                .padding(.horizontal, 12)
            }
    }

    /// Быстрые фразы выпадающим списком: нажал — отправилось.
    private var quickBar: some View {
        HStack {
            Menu {
                ForEach(PhraseStore.shared.items.filter(\.on)) { p in
                    Button(p.title) { Task { await send(p.text) } }
                }
                Divider()
                Button { showPhrases = true } label: { Label("Настроить фразы…", systemImage: "slider.horizontal.3") }
            } label: {
                Label("Фразы", systemImage: "chevron.up.chevron.down")
                    .font(.footnote.weight(.semibold))
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .pGlass(16)
            }
            .foregroundStyle(Color.pText)
            Spacer()
            modelMenu
        }
        .padding(.horizontal, 12)
        .sheet(isPresented: $showPhrases) { PhrasesView() }
    }

    private var inputBar: some View {
        VStack(spacing: 6) {
            if !drafts.isEmpty { draftBar }
            if text.isEmpty && attached.isEmpty && !recorder.on && voiceDraft == nil { quickBar }
            if laterCount > 0 {
                HStack {
                    Button { laterBody = ""; showLater = true } label: {
                        Label("Запланировано: \(laterCount)", systemImage: "clock")
                            .font(.footnote.weight(.semibold))
                            .padding(.horizontal, 12).padding(.vertical, 7)
                            .pGlass(16)
                    }
                    .foregroundStyle(Color.pAmber)
                    Spacer()
                }
                .padding(.horizontal, 12)
            }
            if let s = skill {
                HStack { SkillChip(s: s) { withAnimation(.snappy) { skill = nil } }; Spacer() }
                    .padding(.horizontal, 12)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if !attached.isEmpty || uploading > 0 {
                HStack {
                    Image(systemName: "paperclip")
                    Text(uploading > 0 ? "загружаю…" : "вложений: \(attached.count)")
                    Spacer()
                    if uploading == 0 { Button("Убрать") { attached = [] } }
                }
                .font(.footnote).foregroundStyle(Color.pFog).padding(.horizontal, 14)
            }
            if let d = voiceDraft {
                voiceBar(d).padding(.horizontal, 10)
            } else {
                HStack(alignment: .bottom, spacing: 8) {
                    if recorder.on {
                        recordingStrip
                    } else {
                        Button { showSkills = true } label: {
                            Image(systemName: "slash.circle").font(.title3).foregroundStyle(skill == nil ? Color.pFog : Color.pBlue).frame(width: 30, height: 38)
                        }
                        .accessibilityLabel("Режимы")
                        Menu {
                            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                                Button { showCamera = true } label: { Label("Снять фото", systemImage: "camera") }
                            }
                            Button { showGallery = true } label: { Label("Галерея", systemImage: "photo.on.rectangle") }
                            Button { showFiles = true } label: { Label("Файл", systemImage: "doc") }
                        } label: {
                            Image(systemName: "plus.circle").font(.title3).foregroundStyle(Color.pFog).frame(width: 34, height: 38)
                        }
                        .accessibilityLabel("Прикрепить")
                        TextField("Сообщение", text: $text, axis: .vertical)
                            .lineLimit(1...6)
                            .padding(.horizontal, 12).padding(.vertical, 9)
                            .foregroundStyle(Color.pText)
                            .pGlass(20)
                    }
                    if text.isEmpty && attached.isEmpty && skill == nil {
                        micButton
                        if status == .working && !recorder.on {
                            Button { Task { await stop() } } label: {
                                Image(systemName: "stop.circle.fill").font(.title).foregroundStyle(Color.pText)
                            }
                            .accessibilityLabel("Остановить ответ")
                        }
                    } else {
                        Button { Task { await send(nil) } } label: {
                            Image(systemName: "arrow.up.circle.fill").font(.title).foregroundStyle(Color.pText)
                        }
                        .disabled(uploading > 0)
                        .contextMenu {
                            Button { laterBody = composed(nil); showLater = true } label: { Label("Отправить позже…", systemImage: "clock") }
                        }
                        .accessibilityLabel("Отправить")
                        .accessibilityHint("Удерживай, чтобы отправить позже")
                    }
                }
                .padding(.horizontal, 10)
            }
        }
        .padding(.vertical, 8)
        .background(.bar)
    }

    // MARK: действия

    /// Незаконченные страницы выбора из этого чата: что-то отмечено, но «Готово» не нажато.
    private func checkDrafts(force: Bool) async {
        if store.demo { drafts = [VyborRef(id: "reviews", title: "Блок отзывов")]; return }
        var seen = Set<String>(), refs: [VyborRef] = []
        for m in feed.reversed() {
            if let r = VyborRef.parse(m.text ?? "").ref, seen.insert(r.id).inserted { refs.append(r) }
        }
        let key = refs.map(\.id).joined(separator: ",")
        if !force && key == draftKey { return }
        draftKey = key
        var out: [VyborRef] = []
        for r in refs.prefix(10) {
            guard let obj = try? await store.api.json("/api/vybor?id=" + (r.id.addingPercentEncoding(withAllowedCharacters: .pultSafe) ?? r.id)) else { continue }
            let a = obj["answer"] as? [String: Any] ?? [:]
            if a["done"] as? Bool == true { continue }
            let picked = (a["picked"] as? [String: [String]] ?? [:]).values.contains { !$0.isEmpty }
            let texts = Array((a["edits"] as? [String: String] ?? [:]).values) + Array((a["own"] as? [String: String] ?? [:]).values) + [a["comment"] as? String ?? ""]
            let typed = texts.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            guard picked || typed else { continue }
            let title = (obj["page"] as? [String: Any])?["title"] as? String
            out.append(VyborRef(id: r.id, title: title ?? r.title))
        }
        drafts = out
    }

    /// Компьютер отдаёт только последние 60. Убирать верхние из открытой ленты нельзя: то, что читаешь, уезжает.
    private func keptAbove(_ fresh: [FeedItem]) -> [FeedItem] {
        func order(_ k: String) -> (Int, Int) {
            let p = k.split(separator: ".").compactMap { Int($0) }
            return p.count == 2 ? (p[0], p[1]) : (0, 0)
        }
        let old = feed.filter { !$0.k.hasPrefix("local.") }
        guard let first = fresh.first, let last = old.last, order(last.k) >= order(first.k) else { return fresh }
        let above = old.filter { order($0.k) < order(first.k) }
        // Граница прошла посреди блока действий — он уже есть сверху целиком.
        let tail = above.last?.who == "tool" && first.who == "tool" ? Array(fresh.dropFirst()) : fresh
        return above + tail
    }

    /// Один запрос ленты за раз: иначе старый ответ приходит позже нового и лента дёргается.
    private func reload() async {
        if loading { again = true; return }
        loading = true
        repeat { again = false; await load() } while again
        loading = false
    }

    private func load() async {
        if store.demo { feed = Demo.feed; return }
        do {
            // Лента уже скачана — просим у компа только то, что после последнего известного сообщения.
            let known = feed.filter { !$0.k.hasPrefix("local.") }
            var fresh: [FeedItem]?
            if synced, let anchor = known.last {
                let d: FeedReply = try await store.api.get("/api/feed?chat=\(chatID)&after=\(anchor.k)")
                if d.items.first?.k == anchor.k { fresh = Array(known.dropLast()) + d.items }
            }
            if let fresh {
                apply(fresh, recent: Array(fresh.suffix(80)), merged: true)
            } else {
                let r: FeedReply = try await store.api.get("/api/feed?chat=\(chatID)&n=60")
                apply(r.items, recent: r.items, merged: false)
                synced = true
            }
            error = nil
        } catch {
            // Моргнула связь — не пугаем: после переподключения лента дочитается сама.
            if feed.isEmpty && store.online { self.error = error.localizedDescription }
        }
    }

    /// Подставляет свежую ленту. recent — её хвост с компа: по нему убираем локальные копии и отмечаем прочитанное.
    private func apply(_ items: [FeedItem], recent: [FeedItem], merged: Bool) {
        do {
            // Локальная копия уходит, когда то же сообщение пришло с компьютера, а старше получаса — в любом случае: иначе висит внизу вечно.
            let waiting = feed.filter { f in
                guard f.k.hasPrefix("local."), Date().timeIntervalSince1970 - (f.at ?? 0) < 1800 else { return false }
                let t = (f.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                return !recent.contains { it in
                    guard it.who == "me", (it.at ?? 0) >= (f.at ?? 0) - 120 else { return false }
                    let x = (it.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    return x == t || x.contains(t) || t.contains(x)
                }
            }
            let shown = (merged ? items : keptAbove(items)) + waiting
            if shown != feed {
                feed = shown
                DiskCache.save(Array(items.suffix(60)) + waiting, "feed-" + chatID)
            }
            if let last = recent.last(where: { $0.who != "tool" }), let at = last.at {
                store.markRead(chatID, at: max(at, chat?.last_at ?? 0))
            }
        }
    }

    /// Текст к отправке: поле + файлы + режим (или готовый выбор).
    private func composed(_ choice: String?) -> String {
        var body = (choice ?? text).trimmingCharacters(in: .whitespacesAndNewlines)
        if choice == nil && !attached.isEmpty {
            body = (body.isEmpty ? "Посмотри файлы." : body) + "\n\nФайлы (лежат на компе, посмотри их):\n" + attached.joined(separator: "\n")
        }
        if choice == nil, let s = skill { body = s.wrap(body) }
        return body
    }

    private func countLater() async {
        if store.demo { laterCount = 1; return }
        let r: LaterReply? = try? await store.api.get("/api/later?chat=" + (chatID.addingPercentEncoding(withAllowedCharacters: .pultSafe) ?? chatID))
        laterCount = r?.items.count ?? 0
    }

    @discardableResult
    private func send(_ choice: String?) async -> Bool {
        let body = composed(choice)
        guard !body.isEmpty else { return false }
        if store.demo { store.askPC = true; return false }
        // Сообщение сразу появляется в ленте, поле очищается — можно писать следующее, пока первое уходит.
        let saved = (text, attached, skill)
        if choice == nil { text = ""; attached = []; skill = nil }
        error = nil
        let local = "local.\(UUID().uuidString)"
        feed.append(FeedItem(k: local, who: "me", at: Date().timeIntervalSince1970, text: body))
        let prev = sendTail
        let id = chatID
        let cid = UUID().uuidString
        sendTail = Task { @MainActor in
            _ = await prev?.value
            do {
                struct R: Decodable { var state: String? }
                let _: R = try await store.api.post("/api/send", ["chat": id, "text": body, "cid": cid])
                return true
            } catch {
                self.error = "Не отправилось: " + error.localizedDescription
                feed.removeAll { $0.k == local }   // не дошло — не показываем как отправленное
                if choice == nil, text.isEmpty { (text, attached, skill) = saved }   // вернуть текст, чтобы не потерять
                if choice == nil, ChatDrafts.load(id).text.isEmpty, ChatDrafts.load(id).files.isEmpty { ChatDrafts.save(id, saved.0, saved.1) }   // из чата уже вышли
                return false
            }
        }
        return true
    }

    private func stop() async {
        do {
            struct R: Decodable { var pend: String? }
            let r: R = try await store.api.post("/api/stop", ["chat": chatID])
            if let p = r.pend, !p.isEmpty, text.isEmpty { text = p }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func attach(_ items: [PhotosPickerItem]) async {
        guard !items.isEmpty else { return }
        photos = []
        for it in items {
            guard let data = try? await it.loadTransferable(type: Data.self) else { continue }
            if let t = it.supportedContentTypes.first, t.conforms(to: .movie) || t.conforms(to: .video) {
                let ext = t.preferredFilenameExtension ?? "mov"
                await attachData(data, name: "video_\(Int(Date().timeIntervalSince1970)).\(ext)")
                continue
            }
            let jpeg = UIImage(data: data)?.jpegData(compressionQuality: 0.85) ?? data
            await attachData(jpeg, name: "photo_\(Int(Date().timeIntervalSince1970)).jpg")
        }
    }

    private func attachData(_ data: Data, name: String) async {
        uploading += 1
        defer { uploading -= 1 }
        do {
            let file = try await store.api.upload(data, name: name)
            attached.append(file)
            var d = ChatDrafts.load(chatID)   // из чата могли уже выйти
            if !d.files.contains(file) { d.files.append(file); ChatDrafts.save(chatID, d.text, d.files) }
        } catch {
            self.error = "Не загрузилось: " + error.localizedDescription
        }
    }

    // MARK: голосовое

    /// Держишь — пишет, отпустил — готово, свайп влево — удалить, вверх — закрепить и убрать палец.
    private var micButton: some View {
        Image(systemName: locked ? "stop.circle.fill" : "mic.circle.fill").font(.title)
            .foregroundStyle(recorder.on ? (cancelling ? Color.pFog : Color.pMint) : Color.pText)
            .scaleEffect(recorder.on ? 1.5 : 1)
            .animation(.snappy, value: recorder.on)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($holding) { _, state, _ in state = true }
                    .onChanged { g in
                        guard recorder.on, !locked else { return }
                        if g.translation.height < -60 {
                            cancelling = false
                            locked = true
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        } else {
                            cancelling = g.translation.width < -80
                        }
                    }
            )
            .onChange(of: holding) { _, down in
                if down {
                    if locked {
                        finishVoice(keep: true)
                    } else {
                        cancelling = false
                        error = recorder.start()
                    }
                } else if !locked {
                    finishVoice(keep: !cancelling)
                }
            }
            .overlay(alignment: .top) {
                if recorder.on && !locked {
                    VStack(spacing: 4) {
                        Image(systemName: "lock.fill")
                        Image(systemName: "chevron.up")
                    }
                    .font(.footnote.weight(.semibold)).foregroundStyle(Color.pText)
                    .padding(.vertical, 10).frame(width: 36)
                    .pGlass(18)
                    .offset(y: -76)
                    .allowsHitTesting(false)
                }
            }
            .accessibilityLabel(locked ? "Закончить запись" : "Голосовое")
            .accessibilityHint(locked ? "" : "Держи, пока говоришь. Проведи вверх, чтобы закрепить")
    }

    private var recordingStrip: some View {
        HStack(spacing: 10) {
            Circle().fill(Color.red).frame(width: 9, height: 9)
            Text(VoiceWave.clock(recorder.seconds)).font(.body.monospacedDigit()).foregroundStyle(Color.pText)
            Spacer()
            if locked {
                Button { finishVoice(keep: false) } label: {
                    Label("Удалить", systemImage: "trash").font(.footnote.weight(.semibold)).foregroundStyle(Color.pFog)
                        .frame(height: 38)
                }
            } else {
                Text(cancelling ? "Отпусти — удалю" : "‹ влево — отмена")
                    .font(.footnote).foregroundStyle(Color.pFog)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 38)
        .pGlass(20)
        .padding(.trailing, 8)
    }

    /// Готовое голосовое: послушать, поправить расшифровку, отправить.
    private func voiceBar(_ d: VoiceNote) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            VoiceWave(note: d, color: .pText)
            if transcribing {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Разбираю…").font(.footnote).foregroundStyle(Color.pFog)
                }
            } else {
                TextField("Не разобрал — напиши текстом",
                          text: Binding(get: { voiceDraft?.text ?? "" }, set: { voiceDraft?.text = $0 }),
                          axis: .vertical)
                    .lineLimit(1...5)
                    .foregroundStyle(Color.pText)
            }
            HStack {
                Button { dropVoice() } label: {
                    Image(systemName: "trash").font(.title3).foregroundStyle(Color.pFog).frame(width: 38, height: 34)
                }
                .accessibilityLabel("Удалить голосовое")
                Spacer()
                Button { Task { await sendVoice() } } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.title).foregroundStyle(Color.pText)
                }
                .disabled(sending || transcribing || d.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityLabel("Отправить голосовое")
            }
        }
        .padding(12)
        .pGlass(18)
    }

    private func finishVoice(keep: Bool) {
        guard recorder.on else { return }
        locked = false
        guard let note = recorder.stop(keep: keep) else {
            if keep { error = "Держи кнопку, пока говоришь." }
            return
        }
        voiceDraft = note
        Task { await transcribe(note) }
    }

    /// Сначала распознаёт сам телефон, не вышло — компьютер.
    private func transcribe(_ note: VoiceNote) async {
        transcribing = true
        var said = await Transcriber.recognize(note.url)
        if said == nil, !store.demo, let data = try? Data(contentsOf: note.url) {
            do {
                struct R: Decodable { var text: String? }
                let r: R = try await store.api.raw("/api/voice", data, ctype: "audio/mp4")
                said = r.text
            } catch {
                self.error = error.localizedDescription
            }
        }
        // Пока разбирали, запись могли удалить и надиктовать новую.
        guard voiceDraft?.id == note.id else { return }
        voiceDraft?.text = (said ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        transcribing = false
    }

    private func dropVoice() {
        VoicePlayer.shared.stop()
        if let d = voiceDraft { VoiceStore.shared.delete(d) }
        voiceDraft = nil
        transcribing = false
    }

    private func sendVoice() async {
        guard var note = voiceDraft else { return }
        note.text = note.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !note.text.isEmpty else { return }
        // Сохраняем до отправки, чтобы в ленте сразу было голосовое.
        VoiceStore.shared.add(note)
        if await send(note.text) { voiceDraft = nil }
    }
}

// MARK: - Сообщение

struct MessageView: View, Equatable {
    let m: FeedItem
    var live = false            // текст ещё пишется: разбор в кэш не кладём
    let onPick: (String) -> Void
    let onVybor: (VyborRef) -> Void
    // Сообщение не менялось — не перерисовываем (разбор текста, ссылок, фото дорогой).
    static func == (a: MessageView, b: MessageView) -> Bool { a.m == b.m }
    @AppStorage("chatFont") private var chatFont = 15.0
    @State private var selecting: SelText?
    private var textFont: Font { .system(size: UIFontMetrics.default.scaledValue(for: chatFont)) }

    /// « · 14:32» сегодня, « · 12 дек., 14:32» в другой день.
    static func stamp(_ at: Double?) -> String {
        guard let at, at > 0 else { return "" }
        let d = Date(timeIntervalSince1970: at)
        return " · " + (Calendar.current.isDateInToday(d) ? timeF : dayF).string(from: d)
    }
    // Создавать форматтер на каждую перерисовку дорого — держим два готовых.
    private static let timeF = fmt("HH:mm")
    private static let dayF = fmt("d MMM HH:mm")
    private static func fmt(_ t: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.setLocalizedDateFormatFromTemplate(t)
        return f
    }

    var body: some View {
        if m.who == "tool" {
            let items = m.items ?? []
            Text(items.suffix(2).joined(separator: " · ").isEmpty ? "действия" : items.suffix(2).joined(separator: " · "))
                .font(.caption.monospaced()).foregroundStyle(Color.pDim).lineLimit(1)
                .padding(.horizontal, 14)
        } else if m.who == "me", let note = VoiceStore.shared.match(m.text ?? "") {
            VStack(alignment: .trailing, spacing: 4) {
                Text("Вы" + Self.stamp(m.at))
                    .font(.caption2.weight(.bold)).foregroundStyle(Color.pDim)
                    .padding(.horizontal, 6)
                VoiceBubble(note: note)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.horizontal, 12)
        } else {
            let me = m.who == "me"
            let p = Self.parts(m.text ?? "", me: me, keep: !live)
            VStack(alignment: me ? .trailing : .leading, spacing: 8) {
                Text((me ? "Вы" : "Ответ") + Self.stamp(m.at))
                    .font(.caption2.weight(.bold)).foregroundStyle(me ? Color.pDim : Color.pBlue)
                    .padding(.horizontal, 6).padding(.bottom, -4)
                ForEach(Array(p.segs.enumerated()), id: \.offset) { i, seg in
                    if seg.code {
                        CopyCard(text: seg.text, plain: seg.plain)
                    } else {
                        // Выделения текста прямо в ленте нет: на длинных ответах оно тормозило прокрутку. Оно в меню по долгому нажатию.
                        blocks(p.blocks[i])
                            .font(textFont)
                            .foregroundStyle(me ? Color.pMeText : Color.pText)
                            .padding(.horizontal, 14).padding(.vertical, 9)
                            .background { if me { RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.pMe) } }
                            .modifier(BubbleGlass(on: !me))
                            .overlay {
                                RoundedRectangle(cornerRadius: 18, style: .continuous)
                                    .strokeBorder(me ? Color.pMeText.opacity(0.35) : Color.pBlue.opacity(0.55), lineWidth: 1.2)
                            }
                            .contextMenu {
                                Button { UIPasteboard.general.string = seg.text } label: { Label("Скопировать текст", systemImage: "doc.on.doc") }
                                Button { selecting = SelText(text: seg.text) } label: { Label("Выделить текст", systemImage: "text.cursor") }
                                ForEach(LinksStore.urls(in: seg.text), id: \.self) { u in
                                    Button { LinksStore.shared.add(url: u) } label: {
                                        Label("В «Ссылки»: " + (URL(string: u)?.host ?? u), systemImage: "link.badge.plus")
                                    }
                                }
                            }
                    }
                }
                ForEach(p.photos, id: \.self) { ChatPhoto(path: $0) }
                if let v = p.ref {
                    Button { onVybor(v) } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "list.bullet.rectangle").font(.title3)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(v.title).font(.subheadline.weight(.bold)).lineLimit(2)
                                Text("ОТКРЫТЬ ВЫБОР").font(.caption2.weight(.bold).monospaced()).foregroundStyle(Color.pDim)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right").font(.footnote.weight(.bold)).foregroundStyle(Color.pDim)
                        }
                        .foregroundStyle(Color.pText)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .frame(maxWidth: 320)
                        .pGlass(16, tint: .pBlue, interactive: true)
                    }
                    .buttonStyle(GlassPress())
                }
                if let c = p.choices {
                    VStack(alignment: .leading, spacing: 6) {
                        if !c.q.isEmpty { Text(c.q).font(.subheadline.weight(.semibold)).foregroundStyle(Color.pFog) }
                        ForEach(c.options, id: \.self) { o in
                            Button { onPick(o) } label: {
                                Text(o).font(.subheadline.weight(.semibold)).foregroundStyle(Color.pText)
                                    .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                                    .padding(.horizontal, 14).padding(.vertical, 8)
                                    .pGlassCapsule(interactive: true)
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: me ? .trailing : .leading)
            .padding(.leading, me ? 56 : 12)       // свои — справа с отступом, ответы — во всю ширину слева
            .padding(.trailing, me ? 12 : 24)
            .padding(.top, me ? 8 : 0)
            .sheet(item: $selecting) { SelectSheet(text: $0.text) }
        }
    }

    /// Ответ по частям: абзацы, заголовки, списки, таблицы — каждая часть своим небольшим текстом.
    @ViewBuilder private func blocks(_ list: [MDBlock]) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(Array(list.enumerated()), id: \.offset) { _, b in
                switch b {
                case .para(let t):
                    Text(markdown(t))
                case .head(let level, let t):
                    Text(markdown(t))
                        .font(.system(size: UIFontMetrics.default.scaledValue(for: chatFont + (level == 1 ? 5 : level == 2 ? 3 : 1)), weight: .bold))
                        .padding(.top, 3)
                case .item(let mark, let t, let level):
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Text(mark).monospacedDigit().opacity(0.6)
                        Text(markdown(t))
                    }
                    .padding(.leading, CGFloat(level) * 14)
                case .table(let rows):
                    TableBlock(rows: rows, cell: markdown)
                case .rule:
                    Rectangle().fill(Color.pLine).frame(height: 1).padding(.vertical, 2)
                }
            }
        }
    }

    /// Разобранное сообщение: выбор, фото, куски кода и части текста. Считаем один раз, а не при каждой прокрутке.
    struct Parts {
        let ref: VyborRef?
        let choices: Choices?
        let photos: [String]
        let segs: [CopyBlocks.Seg]
        let blocks: [[MDBlock]]
    }
    private static var partsCache: [String: Parts] = [:]
    static func parts(_ text: String, me: Bool, keep: Bool = true) -> Parts {
        let key = (me ? "m" : "a") + text
        if let c = partsCache[key] { return c }
        let vy = VyborRef.parse(text)
        let parsed = Choices.parse(vy.text)
        let photos = ChatPhoto.paths(in: parsed.text)
        let segs = CopyBlocks.split(photos.isEmpty ? parsed.text : ChatPhoto.strip(parsed.text))
        // Свои сообщения показываем как набраны; разметку разбираем только в ответах.
        let blocks: [[MDBlock]] = segs.map { $0.code ? [] : (me ? [MDBlock.para($0.text)] : MDBlocks.parse($0.text)) }
        let r = Parts(ref: vy.ref, choices: parsed.choices, photos: photos, segs: segs, blocks: blocks)
        guard keep else { return r }
        if partsCache.count > 300 { partsCache.removeAll() }
        partsCache[key] = r
        return r
    }

    /// Разбор разметки дорогой, а лента перерисовывается часто: готовые куски держим в памяти.
    private static var mdCache: [String: AttributedString] = [:]
    private func markdown(_ s: String) -> AttributedString {
        if let c = Self.mdCache[s] { return c }
        let r = (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
        if Self.mdCache.count > 400 { Self.mdCache.removeAll() }
        Self.mdCache[s] = r
        return r
    }
}

/// Блоки ``` в ответе: текст режется на куски, блок кода — карточка с кнопкой «Скопировать».
/// ```copy — готовый текст (письмо, пост, промпт): обычным шрифтом.
enum CopyBlocks {
    struct Seg { let text: String; let code: Bool; let plain: Bool }

    static func split(_ text: String) -> [Seg] {
        let parts = text.components(separatedBy: "```")
        guard parts.count >= 3 else { return text.isEmpty ? [] : [Seg(text: text, code: false, plain: false)] }
        var out: [Seg] = []
        for (i, p) in parts.enumerated() {
            if i % 2 == 0 || i == parts.count - 1 {
                let t = (i % 2 == 0 ? p : "```" + p).trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { out.append(Seg(text: t, code: false, plain: false)) }
            } else {
                let nl = p.firstIndex(of: "\n")
                let lang = nl.map { p[..<$0].trimmingCharacters(in: .whitespaces) } ?? ""
                let body = (nl.map { String(p[p.index(after: $0)...]) } ?? p).trimmingCharacters(in: .newlines)
                out.append(Seg(text: body, code: true, plain: lang == "copy"))
            }
        }
        return out
    }
}

private struct CopyCard: View {
    let text: String
    let plain: Bool
    @State private var done = false
    @State private var selecting: SelText?
    @AppStorage("chatFont") private var chatFont = 15.0

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            Text(text)
                .font(plain ? .system(size: UIFontMetrics.default.scaledValue(for: chatFont)) : .footnote.monospaced())
                .foregroundStyle(Color.pText)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .contextMenu {
                    Button { selecting = SelText(text: text) } label: { Label("Выделить текст", systemImage: "text.cursor") }
                }
            HStack(spacing: 8) {
                Button {
                    UIPasteboard.general.string = text
                    done = true
                    Task { try? await Task.sleep(for: .seconds(1.5)); done = false }
                } label: {
                    Label(done ? "Скопировано" : "Скопировать", systemImage: done ? "checkmark" : "doc.on.doc")
                        .font(.footnote.weight(.semibold)).foregroundStyle(Color.pText)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .pGlassCapsule(interactive: true)
                }
                .buttonStyle(GlassPress())
                ShareLink(item: text) {
                    Label("Отправить", systemImage: "square.and.arrow.up")
                        .font(.footnote.weight(.semibold)).foregroundStyle(Color.pText)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .pGlassCapsule(interactive: true)
                }
                .buttonStyle(GlassPress())
            }
        }
        .padding(12)
        .background(Color.pPanel.opacity(0.94), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .sheet(item: $selecting) { SelectSheet(text: $0.text) }
    }
}

/// Часть ответа.
enum MDBlock: Hashable {
    case para(String)
    case head(Int, String)
    case item(String, String, Int)      // значок, текст, вложенность
    case table([[String]])
    case rule
}

/// Режет текст ответа на части: заголовки, пункты списков, таблицы, абзацы.
enum MDBlocks {
    static func parse(_ text: String) -> [MDBlock] {
        var out: [MDBlock] = []
        var para: [String] = []
        func flush() {
            let t = para.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { out.append(.para(t)) }
            para = []
        }
        let lines = text.components(separatedBy: "\n")
        var i = 0
        while i < lines.count {
            let raw = lines[i]
            let line = raw.trimmingCharacters(in: .whitespaces)
            let indent = raw.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
            i += 1
            if line.isEmpty { flush(); continue }
            // таблица: строка с | и под ней разделитель |---|
            if line.hasPrefix("|"), i < lines.count, isDivider(lines[i]) {
                flush()
                var rows = [cells(line)]
                i += 1
                while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("|") {
                    rows.append(cells(lines[i]))
                    i += 1
                }
                out.append(.table(rows))
                continue
            }
            let hashes = line.prefix { $0 == "#" }.count
            if (1...4).contains(hashes), line.dropFirst(hashes).hasPrefix(" ") {
                flush()
                out.append(.head(hashes, line.dropFirst(hashes).trimmingCharacters(in: .whitespaces)))
                continue
            }
            if line.count >= 3, Set(line).count == 1, let ch = line.first, "-*_".contains(ch) {
                flush()
                out.append(.rule)
                continue
            }
            let level = min(indent / 2, 3)
            if let first = line.first, "-*+•".contains(first), line.dropFirst().hasPrefix(" ") {
                flush()
                out.append(.item("•", line.dropFirst(2).trimmingCharacters(in: .whitespaces), level))
                continue
            }
            let digits = line.prefix { $0.isNumber }
            if (1...3).contains(digits.count) {
                let rest = line.dropFirst(digits.count)
                if let dot = rest.first, dot == "." || dot == ")", rest.dropFirst().hasPrefix(" ") {
                    flush()
                    out.append(.item(String(digits) + ".", rest.dropFirst(2).trimmingCharacters(in: .whitespaces), level))
                    continue
                }
            }
            // продолжение пункта списка: строка с отступом сразу под ним
            if para.isEmpty, indent >= 2, case .item(let mark, let t, let lv)? = out.last {
                out[out.count - 1] = .item(mark, t + "\n" + line, lv)
                continue
            }
            para.append(raw)
        }
        flush()
        return out
    }

    private static func isDivider(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespaces)
        return t.hasPrefix("|") && t.contains("-") && t.allSatisfy { "|-: ".contains($0) }
    }

    private static func cells(_ s: String) -> [String] {
        var t = s.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("|") { t.removeFirst() }
        if t.hasSuffix("|") { t.removeLast() }
        return t.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
    }
}

/// Таблица из ответа. Широкая листается вбок, не ломая ленту.
private struct TableBlock: View {
    let rows: [[String]]
    let cell: (String) -> AttributedString

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 7) {
                ForEach(Array(rows.enumerated()), id: \.offset) { r, row in
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, c in
                            Text(cell(c))
                                .fontWeight(r == 0 ? .semibold : .regular)
                                .frame(maxWidth: 240, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if r == 0 {
                        Rectangle().fill(Color.pLine).frame(height: 1)
                            .gridCellColumns(max(row.count, 1)).gridCellUnsizedAxes(.horizontal)
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }
}

struct SelText: Identifiable {
    let id = UUID()
    let text: String
}

/// Лист с текстом сообщения, где его можно выделить по кускам.
struct SelectSheet: View {
    let text: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            SelectableText(text: text)
                .padding(.horizontal, 12)
                .navigationTitle("Выделить текст")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Готово") { dismiss() } } }
        }
    }
}

private struct SelectableText: UIViewRepresentable {
    let text: String

    func makeUIView(context: Context) -> UITextView {
        let v = UITextView()
        v.isEditable = false
        v.isSelectable = true
        v.backgroundColor = .clear
        v.font = .preferredFont(forTextStyle: .body)
        v.adjustsFontForContentSizeCategory = true
        v.dataDetectorTypes = [.link]
        v.textContainerInset = UIEdgeInsets(top: 12, left: 0, bottom: 24, right: 0)
        v.text = text
        return v
    }

    func updateUIView(_ v: UITextView, context: Context) {
        if v.text != text { v.text = text }
    }
}

/// Блок ```choices {...}``` в ответе Claude — показываем кнопками.
struct Choices {
    let q: String
    let options: [String]

    static func parse(_ text: String) -> (text: String, choices: Choices?) {
        guard let r = text.range(of: "```choices") else { return (text, nil) }
        let rest = text[r.upperBound...]
        guard let end = rest.range(of: "```") else { return (text, nil) }
        let json = rest[..<end.lowerBound]
        var clean = text
        clean.removeSubrange(r.lowerBound..<end.upperBound)
        guard let obj = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let opts = obj["options"] as? [String], !opts.isEmpty else { return (text, nil) }
        return (clean.trimmingCharacters(in: .whitespacesAndNewlines), Choices(q: obj["q"] as? String ?? "", options: opts))
    }
}

/// Пузырь собеседника. Без стекла: на длинных ответах оно рвало картинку.
private struct BubbleGlass: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View {
        if on { content.background(Color.pPanel.opacity(0.94), in: RoundedRectangle(cornerRadius: 18, style: .continuous)) } else { content }
    }
}

/// Лента отдельно: набор текста в поле ввода не перерисовывает сообщения.
private struct FeedList: View, Equatable {
    let feed: [FeedItem]
    let working: Bool
    let sid: String?
    let onPick: (String) -> Void
    let onVybor: (VyborRef) -> Void
    let onEnd: (Bool) -> Void

    static func == (a: FeedList, b: FeedList) -> Bool { a.working == b.working && a.sid == b.sid && a.feed == b.feed }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 9) {
            ForEach(feed) { m in MessageView(m: m, onPick: onPick, onVybor: onVybor).equatable() }
            if let sid { LiveBubble(sid: sid, working: working, shown: feed.last { $0.who != "me" && $0.who != "tool" }?.text) }
            if working {
                HStack(spacing: 7) {
                    Circle().fill(Color.pMint).frame(width: 8, height: 8)
                    Text("Claude работает").font(.footnote.monospaced())
                }
                .foregroundStyle(Color.pMint).padding(.horizontal, 14)
            }
            Color.clear.frame(height: 1).id("end")
                .onAppear { onEnd(true) }
                .onDisappear { onEnd(false) }
        }
        .padding(.vertical, 12)
        .environment(\.chatPhotos, photos)
    }

    /// Все фото ленты по порядку, без повторов.
    private var photos: [String] {
        var seen = Set<String>()
        return feed.filter { $0.who != "tool" }.flatMap { MessageView.parts($0.text ?? "", me: $0.who == "me").photos }.filter { seen.insert($0).inserted }
    }
}

/// Ответ, который Claude пишет прямо сейчас. Обновляется сам, остальная лента при этом не перерисовывается.
private struct LiveBubble: View {
    @Environment(Store.self) private var store
    let sid: String
    let working: Bool
    let shown: String?          // последний ответ, уже лежащий в ленте

    var body: some View {
        if let l = store.live[sid] {
            let text = l.text.trimmingCharacters(in: .whitespacesAndNewlines)
            // Этот кусок уже пришёл в ленту — второй раз не показываем.
            let dup = text.isEmpty || (shown.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix(text) } ?? false)
            if !dup {
                MessageView(m: FeedItem(k: "live", who: "claude", text: text), live: true, onPick: { _ in }, onVybor: { _ in })
            }
            if working, let tool = l.tools.last, !tool.isEmpty {
                Text(tool).font(.caption.monospaced()).foregroundStyle(Color.pDim).lineLimit(1).padding(.horizontal, 14)
            }
        }
    }
}

/// Снимок с камеры.
private struct CameraPicker: UIViewControllerRepresentable {
    let onShot: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let p = UIImagePickerController()
        p.sourceType = .camera
        p.delegate = context.coordinator
        return p
    }
    func updateUIViewController(_ vc: UIImagePickerController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker
        init(_ p: CameraPicker) { parent = p }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let img = info[.originalImage] as? UIImage { parent.onShot(img) }
            parent.dismiss()
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { parent.dismiss() }
    }
}

/// Человек тронул ленту (iOS 18+) — сообщаем, чтобы отменить докрутку вниз.
private struct OnUserScroll: ViewModifier {
    let action: () -> Void

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.onScrollPhaseChange { _, phase in
                if phase == .tracking || phase == .interacting { action() }
            }
        } else {
            content
        }
    }
}

private struct FeedBottomKey: PreferenceKey {
    static var defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) { value = nextValue() }
}

/// Журнал прыжков ленты: помнит последние события и, если лента сама уехала вниз, записывает их в problems.log.
/// Текстов сообщений не пишет.
private final class ScrollTrace {
    private var events: [String] = []
    private var samples: [(t: Date, gap: CGFloat)] = []
    private var last = CGRect.zero
    private var pressed = Date.distantPast
    private var dumped = Date.distantPast

    private func stamp() -> String { String(format: "%.2f", Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 100)) }

    func note(_ what: String) {
        events.append("\(stamp()) \(what)")
        if events.count > 16 { events.removeFirst(events.count - 16) }
    }

    /// Вход в чат или кнопка-стрелка — прыжок ожидаемый.
    func press() {
        pressed = Date()
        note("вниз по команде")
    }

    /// true — записали прыжок, пора отправить журнал.
    func move(_ f: CGRect, screen: CGFloat) -> Bool {
        guard screen > 0 else { return false }
        let now = Date()
        let gap = f.maxY - screen                       // сколько до низа
        let was = last.height > 0 ? last.maxY - screen : gap
        let dy = last.minY - f.minY                     // сдвиг вниз по ленте
        let dh = f.height - last.height
        if abs(dh) > 40 && last.height > 0 { note("высота \(Int(last.height))→\(Int(f.height))") }
        samples.append((now, gap))
        samples.removeAll { now.timeIntervalSince($0.t) > 1.5 }
        let far = samples.map(\.gap).max() ?? gap
        let jump = was - gap > 200                       // разом приблизились к низу
        let arrived = gap < 40 && far > 300              // быстро доехали до самого низа
        last = f
        guard jump || arrived, now.timeIntervalSince(pressed) > 2.5, now.timeIntervalSince(dumped) > 3 else { return false }
        dumped = now
        ProblemLog.add("ЛЕНТА ПРЫЖОК \(stamp()): до низа \(Int(far))→\(Int(was))→\(Int(gap)), сдвиг \(Int(dy)), высота \(Int(f.height - dh))→\(Int(f.height)), экран \(Int(screen))")
        var line = ""
        for e in events {
            if line.count + e.count > 180 { ProblemLog.add("лента: " + line); line = "" }
            line += e + "; "
        }
        if !line.isEmpty { ProblemLog.add("лента: " + line) }
        return true
    }
}

/// Зашёл в чат — его уведомления на экране блокировки и в центре уведомлений убираем.
enum PushClear {
    static func chat(_ id: String) {
        let c = UNUserNotificationCenter.current()
        c.getDeliveredNotifications { list in
            let ids = list.filter { ($0.request.content.userInfo["chat"] as? String) == id }.map { $0.request.identifier }
            if !ids.isEmpty { c.removeDeliveredNotifications(withIdentifiers: ids) }
        }
    }
}
