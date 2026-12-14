import SwiftUI

/// Страница выбора (vybor/<id>.json на компе): варианты с описанием и картинкой, правки, своё, комментарий.
struct VyPage {
    struct Opt: Identifiable { let id: String; let t: String; let d: String; let img: Bool }
    struct Q: Identifiable { let id: String; let q: String; let multi: Bool; let options: [Opt] }
    var title = "Выбор"
    var intro = ""
    var questions: [Q] = []

    init() {}
    init(_ p: [String: Any]) {
        title = (p["title"] as? String) ?? "Выбор"
        intro = (p["intro"] as? String) ?? ""
        let qs = (p["questions"] as? [Any]) ?? []
        questions = qs.enumerated().map { i, raw in
            let q = raw as? [String: Any] ?? [:]
            let opts = (q["options"] as? [Any] ?? []).enumerated().map { n, o -> Opt in
                if let s = o as? String { return Opt(id: String(n + 1), t: s, d: "", img: false) }
                let o = o as? [String: Any] ?? [:]
                return Opt(id: VyPage.str(o["id"]) ?? String(n + 1), t: (o["t"] ?? o["text"]) as? String ?? "",
                           d: (o["d"] ?? o["note"]) as? String ?? "", img: (o["img"] as? String).map { !$0.isEmpty } ?? false)
            }
            return Q(id: VyPage.str(q["id"]) ?? "q\(i + 1)", q: (q["q"] ?? q["title"]) as? String ?? "",
                     multi: (q["multi"] as? Bool) != false, options: opts)
        }
    }
    static func str(_ v: Any?) -> String? {
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        return nil
    }
}

struct VyborView: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    let id: String
    let onDone: (String) -> Void

    @State private var page = VyPage()
    @State private var picked: [String: [String]] = [:]
    @State private var edits: [String: String] = [:]
    @State private var own: [String: String] = [:]
    @State private var comment = ""
    @State private var images: [String: UIImage] = [:]
    @State private var zoom: UIImage?
    @State private var state = ""
    @State private var loaded = false
    @State private var saveTask: Task<Void, Never>?
    @State private var sent = false
    @FocusState private var focus: String?     // поле, где печатают: держим его над клавиатурой

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if !page.intro.isEmpty {
                        Text(page.intro).font(.subheadline).foregroundStyle(Color.pFog)
                    }
                    ForEach(Array(page.questions.enumerated()), id: \.1.id) { qi, q in question(q, qi) }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("КОММЕНТАРИЙ").font(.caption2.weight(.bold).monospaced()).foregroundStyle(Color.pDim)
                        field("comment", "Комментарий ко всему…", $comment, lines: 2...6)
                    }
                }
                .padding(16)
            }
            .scrollDismissesKeyboard(.interactively)
            // Клавиатура открылась или текст вырос на строку — поле остаётся на виду.
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in follow(proxy) }
            .onChange(of: comment) { follow(proxy) }
            .onChange(of: edits) { follow(proxy) }
            .onChange(of: own) { follow(proxy) }
            .background { GlassBackdrop(animated: false) }
            .navigationTitle(page.title)
            .navigationBarTitleDisplayMode(.inline)
            .onDisappear { if loaded && !sent && zoom == nil { Task { await save(false) } } }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Готово") { Task { await done() } }.fontWeight(.bold) }
                if !state.isEmpty { ToolbarItem(placement: .bottomBar) {
                    Text(state).font(.caption.monospaced()).foregroundStyle(Color.pDim)
                } }
            }
            .task { await load() }
            .onChange(of: picked) { soon() }
            .onChange(of: edits) { soon() }
            .onChange(of: own) { soon() }
            .onChange(of: comment) { soon() }
            .fullScreenCover(item: Binding(get: { zoom.map(Zoomed.init) }, set: { zoom = $0?.image })) { z in
                PhotoFull(image: z.image)
            }
        }
    }

    private func follow(_ proxy: ScrollViewProxy) {
        guard let focus else { return }
        DispatchQueue.main.async { withAnimation(.snappy) { proxy.scrollTo(focus, anchor: .bottom) } }
    }

    private func question(_ q: VyPage.Q, _ qi: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if !q.q.isEmpty { Text(q.q).font(.headline).foregroundStyle(Color.pText) }
            Text(q.multi ? "МОЖНО НЕСКОЛЬКО" : "ОДИН ВАРИАНТ").font(.caption2.weight(.bold).monospaced()).foregroundStyle(Color.pDim)
            ForEach(Array(q.options.enumerated()), id: \.1.id) { oi, o in option(q, o, qi, oi) }
            field("own/" + q.id, "Свой вариант…", Binding(get: { own[q.id] ?? "" }, set: { own[q.id] = $0 }))
        }
    }

    private func option(_ q: VyPage.Q, _ o: VyPage.Opt, _ qi: Int, _ oi: Int) -> some View {
        let on = (picked[q.id] ?? []).contains(o.id)
        let key = q.id + "/" + o.id
        return VStack(alignment: .leading, spacing: 10) {
            Button { toggle(q, o) } label: {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: on ? (q.multi ? "checkmark.square.fill" : "largecircle.fill.circle")
                                         : (q.multi ? "square" : "circle"))
                        .font(.title3).foregroundStyle(on ? Color.pText : Color.pDim)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(o.t).font(.body.weight(.semibold)).foregroundStyle(Color.pText)
                        if !o.d.isEmpty { Text(o.d).font(.subheadline).foregroundStyle(Color.pFog) }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if o.img {
                Group {
                    if let im = images["\(qi)/\(oi)"] {
                        Image(uiImage: im).resizable().scaledToFit()
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                            .onTapGesture { zoom = im }
                    } else {
                        RoundedRectangle(cornerRadius: 12).fill(Color.pLine).frame(height: 160)
                            .overlay(ProgressView())
                    }
                }
                .task { await image(qi, oi) }
            }
            if on || !(edits[key] ?? "").isEmpty {
                field("edit/" + key, "Поправить этот вариант…", Binding(get: { edits[key] ?? "" }, set: { edits[key] = $0 }))
            }
        }
        .padding(14)
        .pGlass(18, tint: on ? .pBlue.opacity(0.45) : nil)
    }

    private func field(_ key: String, _ hint: String, _ b: Binding<String>, lines: ClosedRange<Int> = 1...4) -> some View {
        TextField(hint, text: b, axis: .vertical).lineLimit(lines)
            .padding(.horizontal, 12).padding(.vertical, 9)
            .foregroundStyle(Color.pText)
            .pGlass(12)
            .focused($focus, equals: key)
            .id(key)
    }

    private func toggle(_ q: VyPage.Q, _ o: VyPage.Opt) {
        var sel = picked[q.id] ?? []
        if sel.contains(o.id) { sel.removeAll { $0 == o.id } } else { sel = q.multi ? sel + [o.id] : [o.id] }
        picked[q.id] = sel
    }

    // MARK: сеть

    private func load() async {
        if store.demo { page = Demo.vybor; loaded = true; return }
        do {
            let obj = try await store.api.json("/api/vybor?id=" + (id.addingPercentEncoding(withAllowedCharacters: .pultSafe) ?? id))
            page = VyPage(obj["page"] as? [String: Any] ?? [:])
            let a = obj["answer"] as? [String: Any] ?? [:]
            picked = a["picked"] as? [String: [String]] ?? [:]
            edits = a["edits"] as? [String: String] ?? [:]
            own = a["own"] as? [String: String] ?? [:]
            comment = a["comment"] as? String ?? ""
            state = "Сохраняется само"
        } catch {
            state = error.localizedDescription
        }
        DispatchQueue.main.async { loaded = true }
    }

    private func image(_ qi: Int, _ oi: Int) async {
        let k = "\(qi)/\(oi)"
        guard images[k] == nil, !store.demo else { return }
        if let d = try? await store.api.data("/api/vybor/img?id=\(id)&q=\(qi)&o=\(oi)"), let im = UIImage(data: d) {
            images[k] = im
        }
    }

    private func soon() {
        guard loaded else { return }
        state = "…"
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .milliseconds(700))
            if !Task.isCancelled { await save(false) }
        }
    }

    @discardableResult
    private func save(_ done: Bool) async -> Bool {
        saveTask?.cancel()
        if store.demo { state = "Сохранено"; return true }
        do {
            struct R: Decodable { var ok: Bool? }
            let _: R = try await store.api.post("/api/vybor", ["id": id, "answer": [
                "picked": picked, "edits": edits, "own": own, "comment": comment, "done": done]])
            state = "Сохранено"
            return true
        } catch {
            state = "Не сохранилось: " + error.localizedDescription
            return false
        }
    }

    private func done() async {
        var out: [String] = []
        for q in page.questions {
            let sel = picked[q.id] ?? []
            var parts = q.options.filter { sel.contains($0.id) }.map { o -> String in
                let e = (edits[q.id + "/" + o.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                return o.t + (e.isEmpty ? "" : " [правка: \(e)]")
            }
            let mine = (own[q.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !mine.isEmpty { parts.append("своё: " + mine) }
            if !parts.isEmpty { out.append("• " + (q.q.isEmpty ? "" : q.q + ": ") + parts.joined(separator: "; ")) }
        }
        let c = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        if out.isEmpty && c.isEmpty { state = "Отметь вариант или напиши комментарий"; return }
        guard await save(true) else { return }
        sent = true
        dismiss()
        onDone("Выбор со страницы «\(page.title)» (\(id)):\n" + out.joined(separator: "\n") + (c.isEmpty ? "" : "\nКомментарий: " + c))
    }
}

private struct Zoomed: Identifiable {
    let image: UIImage
    var id: ObjectIdentifier { ObjectIdentifier(image) }
}

/// Блок ```vybor {"id","title"}``` в ответе Claude.
struct VyborRef: Identifiable, Hashable {
    let id: String
    let title: String

    static func parse(_ text: String) -> (text: String, ref: VyborRef?) {
        guard let r = text.range(of: "```vybor") else { return (text, nil) }
        let rest = text[r.upperBound...]
        guard let end = rest.range(of: "```") else { return (text, nil) }
        var clean = text
        clean.removeSubrange(r.lowerBound..<end.upperBound)
        guard let obj = try? JSONSerialization.jsonObject(with: Data(rest[..<end.lowerBound].utf8)) as? [String: Any],
              let id = obj["id"] as? String,
              id.range(of: "^[A-Za-z0-9_-]{1,60}$", options: .regularExpression) != nil else { return (text, nil) }
        return (clean.trimmingCharacters(in: .whitespacesAndNewlines), VyborRef(id: id, title: obj["title"] as? String ?? "Выбор"))
    }
}
