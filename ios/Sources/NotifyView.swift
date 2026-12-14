import SwiftUI
import UserNotifications

/// Настройки уведомлений телефона. Хранятся в телефоне и уходят на ПК вместе с push-токеном.
enum NotifyPrefs {
    static let keys = ["n.done", "n.error", "n.choice", "n.preview"]

    static func on(_ k: String) -> Bool { UserDefaults.standard.object(forKey: k) as? Bool ?? true }

    /// То, что понимает link.py: события, текст ответа, тихие часы в минутах от полуночи и сдвиг пояса.
    static func opts() -> [String: Any] {
        let d = UserDefaults.standard
        var o: [String: Any] = ["done": on("n.done"), "error": on("n.error"), "choice": on("n.choice"),
                                "preview": UserDefaults.standard.object(forKey: "n.preview") as? Bool ?? true, "tz": TimeZone.current.secondsFromGMT()]
        if d.bool(forKey: "n.quiet") {
            o["quiet"] = [d.object(forKey: "n.qFrom") as? Int ?? 23 * 60, d.object(forKey: "n.qTo") as? Int ?? 8 * 60]
        }
        return o
    }
}

struct NotifyView: View {
    @Environment(Store.self) private var store
    @AppStorage("n.done") private var done = true
    @AppStorage("n.error") private var error = true
    @AppStorage("n.choice") private var choice = true
    @AppStorage("n.preview") private var preview = true
    @AppStorage("n.quiet") private var quiet = false
    @AppStorage("n.qFrom") private var qFrom = 23 * 60
    @AppStorage("n.qTo") private var qTo = 8 * 60
    @State private var allowed = true
    @State private var saved: String?

    var body: some View {
        List {
            if !allowed {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Уведомления выключены в iOS", systemImage: "bell.slash").font(.headline).foregroundStyle(Color.pCoral)
                        Text("Включи их в Настройках, иначе телефон ничего не покажет.").font(.footnote).foregroundStyle(Color.pFog)
                        Button("Открыть Настройки") {
                            if let u = URL(string: UIApplication.openNotificationSettingsURLString) { UIApplication.shared.open(u) }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            if let why = PushHub.shared.tokenError {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("Телефон не смог подписаться на уведомления", systemImage: "exclamationmark.triangle").font(.headline).foregroundStyle(Color.pCoral)
                        Text(why).font(.footnote).foregroundStyle(Color.pFog)
                    }
                    .padding(.vertical, 4)
                }
            }
            Section {
                row("checkmark.circle", .pMint, "Задача готова", "Claude закончил и ждёт тебя", $done)
                row("hand.raised", .pAmber, "Нужен твой выбор", "Вопрос с вариантами или страница выбора", $choice)
                row("exclamationmark.triangle", .pCoral, "Ошибка", "Чат остановился с ошибкой", $error)
            } header: { Text("Когда присылать") }

            Section {
                row("text.quote", .pBlue, "Текст ответа", "Начало ответа. Название чата видно всегда. Прочитать это может только этот iPhone", $preview)
            } header: { Text("Что показывать") } footer: {
                Text("Выключи, если на экране блокировки не должно быть видно, что ответил Claude.")
            }

            Section {
                row("moon", .pBlue, "Тихие часы", "Без звука, уведомления копятся в центре", $quiet)
                if quiet {
                    DatePicker("С", selection: time($qFrom), displayedComponents: .hourAndMinute)
                    DatePicker("До", selection: time($qTo), displayedComponents: .hourAndMinute)
                }
            } header: { Text("Ночью") }

            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Кнопки в уведомлении", systemImage: "hand.tap").font(.subheadline.weight(.semibold)).foregroundStyle(Color.pText)
                    Text("Удерживай уведомление: «Ответить», «Продолжай», «Объясни». Если нужен выбор — «Открыть выбор».")
                        .font(.footnote).foregroundStyle(Color.pFog)
                }
                .padding(.vertical, 4)
            }
            if let saved { Text(saved).font(.footnote).foregroundStyle(Color.pDim).listRowBackground(Color.clear) }
        }
        .scrollContentBackground(.hidden)
        .background { GlassBackdrop(animated: false) }
        .navigationTitle("Уведомления")
        .animation(.default, value: quiet)
        .task {
            let s = await UNUserNotificationCenter.current().notificationSettings()
            allowed = store.demo || s.authorizationStatus == .authorized || s.authorizationStatus == .provisional
        }
        .onChange(of: [done, error, choice, preview, quiet]) { push() }
        .onChange(of: [qFrom, qTo]) { push() }
    }

    private func row(_ icon: String, _ tint: Color, _ title: String, _ sub: String, _ on: Binding<Bool>) -> some View {
        Toggle(isOn: on) {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.system(size: 15, weight: .semibold)).foregroundStyle(tint)
                    .frame(width: 30, height: 30).background(tint.opacity(0.14)).clipShape(RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(Color.pText)
                    Text(sub).font(.caption).foregroundStyle(Color.pFog)
                }
            }
        }
        .tint(.pMint)
    }

    /// Минуты от полуночи ↔ время для DatePicker.
    private func time(_ m: Binding<Int>) -> Binding<Date> {
        Binding(
            get: { Calendar.current.startOfDay(for: .now).addingTimeInterval(Double(m.wrappedValue) * 60) },
            set: { let c = Calendar.current.dateComponents([.hour, .minute], from: $0); m.wrappedValue = (c.hour ?? 0) * 60 + (c.minute ?? 0) }
        )
    }

    private func push() {
        guard !store.demo else { return }
        Task {
            let ok = await store.sendPushPrefs()
            saved = ok ? "Сохранено на компьютере" : "Компьютер не ответил — сохранится при следующем подключении"
        }
    }
}
