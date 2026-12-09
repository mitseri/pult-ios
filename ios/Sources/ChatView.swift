import AVFoundation
import PhotosUI
import SwiftUI

struct ChatView: View {
    @Environment(Store.self) private var store
    let chatID: String
    @State private var feed: [FeedItem] = []
    @State private var text = ""
    @State private var photos: [PhotosPickerItem] = []
    @State private var attached: [String] = []        // пути файлов на компе
    @State private var uploading = 0
    @State private var sending = false
    @State private var error: String?
    @State private var recorder = VoiceRecorder()
    @State private var vybor: VyborRef?
    @State private var skill: Skill?
    @State private var showSkills = false
    @State private var showRules = false
    @State private var showAccess = false
    @State private var drafts: [VyborRef] = []
    @State private var draftKey = ""
    @State private var showLater = false
    @State private var laterBody = ""
    @State private var laterCount = 0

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
        .onChange(of: text) { old, new in if old.isEmpty && new == "/" { showSkills = true } }
        .onChange(of: store.feedTick) { _, _ in
            // Событие чужого чата ленту этого не трогает.
            if let s = store.feedSid, s != chatID, s != chat?.last_sid { return }
            Task { await load() }
        }
        .onChange(of: feed) { _, _ in Task { await checkDrafts(force: false) } }
        .onChange(of: vybor) { _, v in if v == nil { Task { await checkDrafts(force: true) } } }
        .onChange(of: PushHub.shared.replyText) { _, _ in
            if let t = PushHub.shared.takeReply(for: chatID) { Task { await send(t) } }
        }
        .onChange(of: photos) { _, items in Task { await attach(items) } }
    }

    private var screen: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    FeedList(feed: feed, working: status == .working,
                             onPick: { pick in Task { await send(pick) } }, onVybor: { vybor = $0 })
                        .equatable()
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: feed.count) { _, _ in proxy.scrollTo("end", anchor: .bottom) }
            }
            if let error {
                Text(error).font(.footnote).foregroundStyle(Color.pCoral).padding(.horizontal).padding(.top, 6)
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
            await load()
            await countLater()
            if let t = PushHub.shared.takeReply(for: chatID) { await send(t) }
            if store.demo, CommandLine.arguments.contains("-vybor") { vybor = VyborRef(id: "reviews", title: "") }
            if store.demo, CommandLine.arguments.contains("-access") { showAccess = true }
        }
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

    /// Быстрые ответы одним нажатием.
    private static let quick: [(String, String, String)] = [
        ("Продолжай", "arrow.right.circle", "Продолжай"),
        ("Объясни", "lightbulb", "Объясни проще, разжуй по шагам: что сделано, зачем и что это значит для меня. Без жаргона."),
        ("Всё по очереди", "list.number", "Делай всё по очереди, по одному пункту: сделал — коротко отчитался — берёшь следующий, пока не закончишь все."),
    ]

    private var quickBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Self.quick, id: \.0) { q in
                    Button { Task { await send(q.2) } } label: {
                        Label(q.0, systemImage: q.1)
                            .font(.footnote.weight(.semibold)).lineLimit(1)
                            .padding(.horizontal, 12).padding(.vertical, 7)
                            .pGlass(16)
                    }
                    .foregroundStyle(Color.pText)
                    .disabled(sending)
                    .accessibilityHint("Отправить: " + q.2)
                }
            }
            .padding(.horizontal, 12)
        }
    }

    private var inputBar: some View {
        VStack(spacing: 6) {
            if !drafts.isEmpty { draftBar }
            if text.isEmpty && attached.isEmpty && !recorder.on { quickBar }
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
                    Text(uploading > 0 ? "загружаю фото…" : "фото: \(attached.count)")
                    Spacer()
                    if uploading == 0 { Button("Убрать") { attached = [] } }
                }
                .font(.footnote).foregroundStyle(Color.pFog).padding(.horizontal, 14)
            }
            HStack(alignment: .bottom, spacing: 8) {
                Button { showSkills = true } label: {
                    Image(systemName: "slash.circle").font(.title3).foregroundStyle(skill == nil ? Color.pFog : Color.pBlue).frame(width: 30, height: 38)
                }
                .accessibilityLabel("Режимы")
                PhotosPicker(selection: $photos, maxSelectionCount: 5, matching: .images) {
                    Image(systemName: "photo").font(.title3).foregroundStyle(Color.pFog).frame(width: 34, height: 38)
                }
                TextField(recorder.on ? "Говори…" : "Сообщение", text: $text, axis: .vertical)
                    .lineLimit(1...6)
                    .padding(.horizontal, 12).padding(.vertical, 9)
                    .foregroundStyle(Color.pText)
                    .pGlass(20)
                if text.isEmpty && attached.isEmpty && skill == nil {
                    Button { Task { await voice() } } label: {
                        Image(systemName: recorder.on ? "checkmark.circle.fill" : "mic.circle.fill").font(.title)
                            .foregroundStyle(recorder.on ? Color.pMint : Color.pText)
                    }
                    .accessibilityLabel(recorder.on ? "Закончить запись" : "Голосовое")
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
                    .disabled(sending || uploading > 0)
                    .contextMenu {
                        Button { laterBody = composed(nil); showLater = true } label: { Label("Отправить позже…", systemImage: "clock") }
                    }
                    .accessibilityLabel("Отправить")
                    .accessibilityHint("Удерживай, чтобы отправить позже")
                }
            }
            .padding(.horizontal, 10)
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

    private func load() async {
        if store.demo { feed = Demo.feed; return }
        do {
            let r: FeedReply = try await store.api.get("/api/feed?chat=\(chatID)&n=60")
            if r.items != feed { feed = r.items }
            if let last = r.items.last(where: { $0.who != "tool" }), let at = last.at { store.markRead(chatID, at: at) }
            error = nil
        } catch {
            self.error = error.localizedDescription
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

    private func send(_ choice: String?) async {
        let body = composed(choice)
        guard !body.isEmpty else { return }
        if store.demo { store.askPC = true; return }
        sending = true
        defer { sending = false }
        do {
            struct R: Decodable { var state: String? }
            let _: R = try await store.api.post("/api/send", ["chat": chatID, "text": body, "cid": UUID().uuidString])
            if choice == nil { text = ""; attached = []; skill = nil }
            error = nil
            feed.append(FeedItem(k: "local.\(feed.count)", who: "me", at: Date().timeIntervalSince1970, text: body))
        } catch {
            self.error = error.localizedDescription
        }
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
        uploading += items.count
        for it in items {
            defer { uploading -= 1 }
            guard let data = try? await it.loadTransferable(type: Data.self) else { continue }
            let jpeg = UIImage(data: data)?.jpegData(compressionQuality: 0.85) ?? data
            do {
                attached.append(try await store.api.upload(jpeg, name: "photo_\(Int(Date().timeIntervalSince1970)).jpg"))
            } catch {
                self.error = "Фото не загрузилось: " + error.localizedDescription
            }
        }
    }

    private func voice() async {
        if !recorder.on {
            error = recorder.start()
            return
        }
        guard let data = recorder.stop() else { return }
        do {
            struct R: Decodable { var text: String? }
            let r: R = try await store.api.raw("/api/voice", data, ctype: "audio/mp4")
            let said = (r.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            text = (text.isEmpty ? "" : text + " ") + said
            // Пока Claude отвечает — надиктованная задача сразу уходит в очередь.
            if status == .working && !said.isEmpty && attached.isEmpty && skill == nil { await send(nil) }
        } catch {
            self.error = error.localizedDescription
        }
    }
}

// MARK: - Сообщение

struct MessageView: View {
    let m: FeedItem
    let onPick: (String) -> Void
    let onVybor: (VyborRef) -> Void

    var body: some View {
        if m.who == "tool" {
            let items = m.items ?? []
            Text(items.suffix(2).joined(separator: " · ").isEmpty ? "действия" : items.suffix(2).joined(separator: " · "))
                .font(.caption.monospaced()).foregroundStyle(Color.pDim).lineLimit(1)
                .padding(.horizontal, 14)
        } else {
            let vy = VyborRef.parse(m.text ?? "")
            let parsed = Choices.parse(vy.text)
            VStack(alignment: m.who == "me" ? .trailing : .leading, spacing: 8) {
                ForEach(Array(CopyBlocks.split(parsed.text).enumerated()), id: \.offset) { _, seg in
                    if seg.code {
                        CopyCard(text: seg.text, plain: seg.plain)
                    } else {
                        Text(markdown(seg.text))
                            .textSelection(.enabled)
                            .foregroundStyle(m.who == "me" ? Color.pMeText : Color.pText)
                            .padding(.horizontal, 14).padding(.vertical, 9)
                            .background { if m.who == "me" { RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.pMe) } }
                            .modifier(BubbleGlass(on: m.who != "me"))
                            .contextMenu {
                                ForEach(LinksStore.urls(in: seg.text), id: \.self) { u in
                                    Button { LinksStore.shared.add(url: u) } label: {
                                        Label("В «Ссылки»: " + (URL(string: u)?.host ?? u), systemImage: "link.badge.plus")
                                    }
                                }
                                Button { UIPasteboard.general.string = seg.text } label: { Label("Скопировать текст", systemImage: "doc.on.doc") }
                            }
                    }
                }
                if let v = vy.ref {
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
                if let c = parsed.choices {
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
            .frame(maxWidth: .infinity, alignment: m.who == "me" ? .trailing : .leading)
            .padding(.horizontal, 12)
        }
    }

    private func markdown(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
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

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            Text(text)
                .font(plain ? .body : .footnote.monospaced())
                .foregroundStyle(Color.pText)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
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
        .pGlass(16)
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

// MARK: - Голос

@Observable
final class VoiceRecorder {
    var on = false
    private var rec: AVAudioRecorder?
    private let url = FileManager.default.temporaryDirectory.appendingPathComponent("voice.m4a")

    func start() -> String? {
        let s = AVAudioSession.sharedInstance()
        do {
            try s.setCategory(.record, mode: .default)
            try s.setActive(true)
            rec = try AVAudioRecorder(url: url, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 16000,
                                                           AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 16000])
            // 16 кбит/с: 4 минуты ≈ 480 КБ, с запасом влезает в один кадр моста (1 МиБ после base64).
            guard rec?.record(forDuration: 240) == true else { return "Нет доступа к микрофону." }
            on = true
            return nil
        } catch {
            return "Микрофон: " + error.localizedDescription
        }
    }

    func stop() -> Data? {
        rec?.stop()
        on = false
        try? AVAudioSession.sharedInstance().setActive(false)
        defer { try? FileManager.default.removeItem(at: url) }
        return try? Data(contentsOf: url)
    }
}

/// Пузырь собеседника — на стекле, свой — сплошной цвет.
private struct BubbleGlass: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View {
        if on { content.pGlass(18) } else { content }
    }
}

/// Лента отдельно: набор текста в поле ввода не перерисовывает сообщения.
private struct FeedList: View, Equatable {
    let feed: [FeedItem]
    let working: Bool
    let onPick: (String) -> Void
    let onVybor: (VyborRef) -> Void

    static func == (a: FeedList, b: FeedList) -> Bool { a.working == b.working && a.feed == b.feed }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 9) {
            ForEach(feed) { m in MessageView(m: m, onPick: onPick, onVybor: onVybor) }
            if working {
                HStack(spacing: 7) {
                    Circle().fill(Color.pMint).frame(width: 8, height: 8)
                    Text("Claude работает").font(.footnote.monospaced())
                }
                .foregroundStyle(Color.pMint).padding(.horizontal, 14)
            }
            Color.clear.frame(height: 1).id("end")
        }
        .padding(.vertical, 12)
    }
}
