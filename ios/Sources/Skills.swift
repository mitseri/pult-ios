import SwiftUI

/// Встроенные режимы: кнопка «/» у поля ввода. Режим дописывает инструкцию к сообщению.
struct Skill: Identifiable, Equatable {
    let id: String
    let title: String
    let hint: String
    let icon: String
    let tint: Color
    let prompt: String

    static let all: [Skill] = [
        Skill(id: "analyst", title: "Аналитик", hint: "Разбор с цифрами, рисками и выводом", icon: "chart.bar.xaxis", tint: .pBlue,
              prompt: "Режим «Аналитик»: разбери задачу по шагам, опирайся на факты и цифры (чего не знаешь — так и скажи), перечисли риски и закончи одним чётким выводом."),
        Skill(id: "vybor", title: "Варианты с картинками", hint: "Страница выбора: карточки с фото", icon: "square.grid.2x2", tint: .pMint,
              prompt: "Режим «Варианты»: предложи 3–6 вариантов и сделай страницу выбора (vybor) — у каждого варианта короткое описание и картинка, которую сделай сам. Я выберу кнопками."),
        Skill(id: "rada", title: "Совет", hint: "Пять советников и одно решение", icon: "person.3", tint: .pAmber,
              prompt: "рада:"),
        Skill(id: "plan", title: "Сначала план", hint: "План шагов без правок, жду «да»", icon: "list.number", tint: .pBlue,
              prompt: "Режим «План»: ничего не меняй. Составь короткий план по шагам с оценкой сложности и жди моего «да»."),
        Skill(id: "short", title: "Коротко", hint: "Ответ в 3–5 строк", icon: "text.alignleft", tint: .pFog,
              prompt: "Ответь коротко: 3–5 строк, без вступлений."),
        Skill(id: "ideas", title: "Идеи", hint: "10 идей, лучшие отмечены", icon: "lightbulb", tint: .pAmber,
              prompt: "Режим «Идеи»: дай 10 разных идей одной строкой каждая, отметь 2 лучшие и почему."),
        Skill(id: "fix", title: "Найди и исправь", hint: "Причина ошибки и исправление", icon: "wrench.and.screwdriver", tint: .pCoral,
              prompt: "Режим «Исправь»: найди причину проблемы, исправь, проверь, что работает, и коротко скажи, что было не так."),
        Skill(id: "review", title: "Проверь работу", hint: "Ошибки и слабые места", icon: "checkmark.seal", tint: .pMint,
              prompt: "Режим «Проверка»: проверь последнюю работу критично — ошибки, слабые места, что упущено. Только факты, по важности."),
        Skill(id: "simple", title: "Объясни просто", hint: "Без терминов, с примером", icon: "graduationcap", tint: .pBlue,
              prompt: "Объясни просто, без терминов, с одним жизненным примером."),
    ]

    func wrap(_ text: String) -> String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if id == "rada" { return "рада: " + t }
        return t.isEmpty ? prompt : prompt + "\n\n" + t
    }
}

struct SkillPicker: View {
    let onPick: (Skill) -> Void
    @Environment(\.dismiss) private var dismiss
    private let cols = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: cols, spacing: 10) {
                    ForEach(Skill.all) { s in
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            onPick(s); dismiss()
                        } label: { SkillCard(s: s) }
                        .buttonStyle(PressStyle())
                    }
                }
                .padding(14)
            }
            .background(Color.pBg)
            .navigationTitle("Режим")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Закрыть") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

private struct SkillCard: View {
    let s: Skill
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: s.icon).font(.system(size: 17, weight: .semibold))
                .foregroundStyle(s.tint)
                .frame(width: 34, height: 34)
                .background(s.tint.opacity(0.12)).clipShape(RoundedRectangle(cornerRadius: 9))
            Text(s.title).font(.subheadline.weight(.semibold)).foregroundStyle(Color.pText)
            Text(s.hint).font(.caption).foregroundStyle(Color.pFog).lineLimit(2, reservesSpace: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.pPanel).clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.pLine))
    }
}

struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

/// Плашка выбранного режима над полем ввода.
struct SkillChip: View {
    let s: Skill
    let onClear: () -> Void
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: s.icon).font(.caption.weight(.semibold))
            Text(s.title).font(.footnote.weight(.semibold))
            Button(action: onClear) { Image(systemName: "xmark").font(.caption2.weight(.bold)) }
                .accessibilityLabel("Убрать режим")
        }
        .foregroundStyle(s.tint)
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(s.tint.opacity(0.12)).clipShape(Capsule())
    }
}
