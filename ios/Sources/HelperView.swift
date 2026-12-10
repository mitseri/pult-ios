import SwiftUI

/// «Помощник»: один чат на компьютере, который знает всё о приложении.
/// У владельца он меняет само приложение, у остальных только объясняет (решает компьютер).
/// Чат уже есть — открываем его сразу, иначе первый вопрос создаст.
struct HelperView: View {
    @Environment(Store.self) private var store
    let opened: (String) -> Void
    @State private var text = ""
    @State private var owner = false
    @State private var ready = false
    @State private var busy = false
    @State private var error: String?

    private var examples: [String] {
        owner ? ["Что ты умеешь?", "Что в приложении ещё не доделано?", "Хочу кое-что поменять в приложении"]
              : ["Что умеет это приложение?", "Как управлять компьютером с телефона?", "Как настроить уведомления?"]
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(owner ? "Знает всё приложение и меняет его, как скажешь." : "Подскажет, где что находится и как настроить.")
                    .font(.subheadline).foregroundStyle(Color.pDim)
                if let error {
                    Text(error).font(.footnote).foregroundStyle(Color.pCoral)
                }
                ForEach(examples, id: \.self) { q in
                    Button { Task { await ask(q) } } label: {
                        HStack {
                            Text(q).font(.body).foregroundStyle(Color.pText).multilineTextAlignment(.leading)
                            Spacer(minLength: 8)
                            Image(systemName: "arrow.up.right").font(.caption.weight(.semibold)).foregroundStyle(Color.pDim)
                        }
                        .padding(14).contentShape(Rectangle()).pGlass(16)
                    }
                    .buttonStyle(.plain).disabled(busy || !ready)
                }
                HStack(alignment: .bottom, spacing: 10) {
                    TextField("Свой вопрос", text: $text, axis: .vertical).lineLimit(1...6)
                        .padding(14).pGlass(16)
                    Button { Task { await ask(text) } } label: {
                        Image(systemName: "arrow.up.circle.fill").font(.largeTitle).foregroundStyle(Color.pBlue)
                    }
                    .disabled(busy || !ready || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityLabel("Спросить")
                }
            }
            .padding(16)
        }
        .background { GlassBackdrop(animated: false) }
        .navigationTitle("Помощник")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private func load() async {
        if store.demo { ready = true; return }
        struct R: Decodable { var chat: String; var owner: Bool? }
        do {
            let r: R = try await store.api.get("/api/helper")
            if !r.chat.isEmpty { opened(r.chat); return }
            owner = r.owner ?? false
            ready = true
        } catch {
            self.error = "Не получилось связаться с компьютером. Проверь, что «Пульт» на нём запущен и обновлён."
        }
    }

    private func ask(_ q: String) async {
        if store.demo { error = "Это показ без компьютера. Подключи свой — и Помощник ответит."; return }
        busy = true
        defer { busy = false }
        do {
            struct R: Decodable { var chat: String }
            let r: R = try await store.api.post("/api/helper", ["text": q, "cid": UUID().uuidString])
            await store.loadChats()
            opened(r.chat)
        } catch {
            self.error = error.localizedDescription
        }
    }
}
