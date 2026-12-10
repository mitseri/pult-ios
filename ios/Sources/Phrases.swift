import SwiftUI

/// Быстрая фраза: отправляется в чат одним нажатием из выпадающего списка.
struct Phrase: Codable, Identifiable, Hashable {
    var id = UUID().uuidString
    var title: String
    var text: String
    var on = true
}

@MainActor
@Observable
final class PhraseStore {
    static let shared = PhraseStore()
    private let key = "quickPhrases"
    var items: [Phrase] { didSet { persist() } }

    static let defaults: [Phrase] = [
        Phrase(title: "Продолжай", text: "Продолжай"),
        Phrase(title: "Объясни", text: "Объясни проще, разжуй по шагам: что сделано, зачем и что это значит для меня. Без жаргона."),
        Phrase(title: "Всё по очереди", text: "Делай всё по очереди, по одному пункту: сделал — коротко отчитался — берёшь следующий, пока не закончишь все."),
        Phrase(title: "Что сейчас делаешь?", text: "Что сейчас делаешь?"),
        Phrase(title: "Проверь, всё ли работает", text: "Проверь, всё ли работает"),
        Phrase(title: "Что сделано и что осталось", text: "Коротко: что сделано и что осталось?"),
    ]

    init() {
        if let d = UserDefaults.standard.data(forKey: key), let a = try? JSONDecoder().decode([Phrase].self, from: d) {
            items = a
        } else {
            items = Self.defaults
        }
    }

    private func persist() {
        if let d = try? JSONEncoder().encode(items) { UserDefaults.standard.set(d, forKey: key) }
    }
}

/// Настройка списка: выключить ненужные, изменить, добавить, переставить.
struct PhrasesView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var store = PhraseStore.shared
    @State private var edit: Phrase?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach($store.items) { $p in
                        HStack(spacing: 12) {
                            Button { edit = p } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(p.title).font(.body.weight(.semibold)).foregroundStyle(p.on ? Color.pText : Color.pDim)
                                    Text(p.text).font(.footnote).foregroundStyle(Color.pFog).lineLimit(2)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .buttonStyle(.plain)
                            Toggle("Показывать «\(p.title)»", isOn: $p.on).labelsHidden()
                        }
                    }
                    .onDelete { store.items.remove(atOffsets: $0) }
                    .onMove { store.items.move(fromOffsets: $0, toOffset: $1) }
                } footer: {
                    Text("Выключенные фразы не показываются в списке. Нажми на фразу, чтобы изменить. Смахни, чтобы удалить.")
                }
                Button { edit = Phrase(title: "", text: "") } label: { Label("Добавить фразу", systemImage: "plus") }
            }
            .navigationTitle("Быстрые фразы").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { EditButton() }
                ToolbarItem(placement: .confirmationAction) { Button("Готово") { dismiss() } }
            }
            .sheet(item: $edit) { p in PhraseEditor(phrase: p) }
        }
    }
}

private struct PhraseEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var phrase: Phrase
    private let store = PhraseStore.shared

    var body: some View {
        NavigationStack {
            Form {
                Section("Название в списке") { TextField("Например: Продолжай", text: $phrase.title) }
                Section("Что отправить") { TextField("Текст сообщения", text: $phrase.text, axis: .vertical).lineLimit(3...10) }
            }
            .navigationTitle("Фраза").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Сохранить") {
                        var p = phrase
                        if p.title.trimmingCharacters(in: .whitespaces).isEmpty { p.title = String(p.text.prefix(30)) }
                        if let i = store.items.firstIndex(where: { $0.id == p.id }) { store.items[i] = p } else { store.items.append(p) }
                        dismiss()
                    }
                    .disabled(phrase.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}
