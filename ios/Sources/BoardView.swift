import SwiftUI

struct BoardTask: Decodable, Identifiable, Equatable {
    var id: String
    var t: String
    var done: Bool?
    var sent: Double?
}

struct Board: Decodable, Equatable {
    var tasks: [String: [BoardTask]]
    var show: [String]
}

/// «Доска»: к каждому чату свой список дел. Задачу можно отправить в чат одним нажатием.
struct BoardView: View {
    @Environment(Store.self) private var store
    var open: (String) -> Void

    @State private var board: Board?
    @State private var drafts: [String: String] = [:]
    @State private var error: String?
    @State private var picking = false
    @State private var sending: Set<String> = []
    @State private var removing: ChatItem?

    /// Карточки: добавленные вручную, с задачами и те, что сейчас работают.
    private var cards: [ChatItem] {
        guard let board else { return [] }
        let ids = Set(board.show).union(board.tasks.keys)
        return store.chats.filter { ids.contains($0.id) || state($0) == "working" }
    }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                if let error { Text(error).font(.footnote).foregroundStyle(Color.pCoral) }
                if board == nil && error == nil {
                    ProgressView().padding(.top, 40)
                } else if cards.isEmpty {
                    VStack(spacing: 12) {
                        Text("На доске пока пусто. Добавь чат и запиши, что ему поручить.")
                            .font(.callout).foregroundStyle(Color.pFog).multilineTextAlignment(.center)
                        Button { picking = true } label: { Label("Добавить чат", systemImage: "plus") }
                            .buttonStyle(.borderedProminent).tint(Color.pAmber)
                    }
                    .padding(.top, 40)
                }
                ForEach(cards) { card($0) }
            }
            .padding(16)
        }
        .background { GlassBackdrop(animated: false) }
        .navigationTitle("Доска")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button { picking = true } label: { Image(systemName: "plus") }.accessibilityLabel("Добавить чат на доску")
        }
        .sheet(isPresented: $picking) { picker }
        .refreshable { await load() }
        .task { await load() }
    }

    private func card(_ c: ChatItem) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                Button { open(c.id) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(c.title ?? "Чат").font(.headline).foregroundStyle(Color.pText).lineLimit(1)
                        Text(c.project ?? "без проекта").font(.caption).foregroundStyle(Color.pDim)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                if state(c) == "working" {
                    Text("работает").font(.caption.weight(.semibold)).foregroundStyle(Color.pMint)
                } else if state(c) == "waiting_user" {
                    Text("ждёт тебя").font(.caption.weight(.semibold)).foregroundStyle(Color.pAmber)
                }
                Menu {
                    Button { open(c.id) } label: { Label("Открыть чат", systemImage: "bubble.left") }
                    Button(role: .destructive) { removing = c } label: { Label("Убрать с доски", systemImage: "trash") }
                } label: {
                    Image(systemName: "ellipsis").foregroundStyle(Color.pFog).frame(width: 32, height: 24)
                }
                .accessibilityLabel("Действия с карточкой")
                .confirmationDialog("Убрать чат с доски?", isPresented: Binding(get: { removing?.id == c.id }, set: { if !$0 { removing = nil } }),
                                    titleVisibility: .visible) {
                    Button("Убрать вместе с задачами", role: .destructive) { Task { await op(["op": "unpin", "chat": c.id]) } }
                } message: { Text("Сам чат останется на месте.") }
            }
            if let last = c.last_text, !last.isEmpty {
                Text(last).font(.footnote).foregroundStyle(Color.pFog).lineLimit(2)
            }
            ForEach(board?.tasks[c.id] ?? []) { t in row(c, t) }
            HStack(spacing: 8) {
                TextField("Новая задача…", text: Binding(get: { drafts[c.id] ?? "" }, set: { drafts[c.id] = $0 }), axis: .vertical)
                    .lineLimit(1...4)
                    .textFieldStyle(.roundedBorder)
                Button { Task { await add(c) } } label: { Image(systemName: "plus.circle.fill").font(.title2) }
                    .tint(Color.pAmber)
                    .disabled((drafts[c.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityLabel("Записать задачу")
            }
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func row(_ c: ChatItem, _ t: BoardTask) -> some View {
        let done = t.done ?? false
        return HStack(alignment: .top, spacing: 10) {
            Button { Task { await op(["op": "done", "chat": c.id, "id": t.id, "on": !done]) } } label: {
                Image(systemName: done ? "checkmark.circle.fill" : "circle").font(.title3)
                    .foregroundStyle(done ? Color.pMint : Color.pDim)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(done ? "Сделано" : "Отметить сделанным")
            VStack(alignment: .leading, spacing: 2) {
                Text(t.t).font(.callout).strikethrough(done).foregroundStyle(done ? Color.pDim : Color.pText)
                if let s = t.sent, s > 0 {
                    Text("отправлено \(Date(timeIntervalSince1970: s).formatted(date: .omitted, time: .shortened))")
                        .font(.caption2).foregroundStyle(Color.pDim)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button { Task { await send(c, t) } } label: { Image(systemName: "paperplane.fill") }
                .tint(Color.pAmber)
                .disabled(sending.contains(t.id))
                .accessibilityLabel("Отправить в чат")
            Button { Task { await op(["op": "del", "chat": c.id, "id": t.id]) } } label: { Image(systemName: "xmark") }
                .tint(Color.pDim)
                .accessibilityLabel("Удалить задачу")
        }
    }

    private var picker: some View {
        NavigationStack {
            List(store.chats.filter { c in (c.archive ?? 0) == 0 && !cards.contains { $0.id == c.id } }) { c in
                Button {
                    picking = false
                    Task { await op(["op": "pin", "chat": c.id]) }
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(c.title ?? "Чат").foregroundStyle(Color.pText)
                        Text(c.project ?? "без проекта").font(.caption).foregroundStyle(Color.pDim)
                    }
                }
            }
            .navigationTitle("Какой чат добавить")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Отмена") { picking = false } }
        }
    }

    private func state(_ c: ChatItem) -> String {
        store.run[c.last_sid ?? ""] ?? c.state ?? ""
    }

    private func load() async {
        if store.demo {
            let id = store.chats.first?.id ?? ""
            board = Board(tasks: [id: [BoardTask(id: "d1", t: "Проверить сборку на телефоне", done: false),
                                       BoardTask(id: "d2", t: "Написать, что изменилось", done: true)]], show: [id])
            return
        }
        do {
            board = try await store.api.get("/api/board")
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    @discardableResult
    private func op(_ body: [String: Any]) async -> Bool {
        if store.demo { store.askPC = true; return false }
        do {
            board = try await store.api.post("/api/board", body)
            error = nil
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    private func add(_ c: ChatItem) async {
        let text = (drafts[c.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return }
        if await op(["op": "add", "chat": c.id, "text": text]) { drafts[c.id] = "" }
    }

    private func send(_ c: ChatItem, _ t: BoardTask) async {
        if store.demo { store.askPC = true; return }
        sending.insert(t.id)
        defer { sending.remove(t.id) }
        do {
            struct R: Decodable { var state: String? }
            let _: R = try await store.api.post("/api/send", ["chat": c.id, "text": t.t, "cid": UUID().uuidString])
            await op(["op": "sent", "chat": c.id, "id": t.id])
        } catch { self.error = error.localizedDescription }
    }
}
