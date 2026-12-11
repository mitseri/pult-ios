import SwiftUI

/// «Контроль»: компьютер сам напоминает и предупреждает. Всё хранится и считается на компьютере.
struct ControlView: View {
    @Environment(Store.self) private var store
    var openChat: (String) -> Void = { _ in }

    @State private var data: ControlData?
    @State private var rules = ""
    @State private var problem: String?
    @State private var adding = false
    @State private var summarySent = false

    struct ControlData: Decodable {
        var stuck: Bool
        var pc: Bool
        var summary: Bool
        var summary_at: Int
        var rules: String
        var reminders: [Reminder]
        var feed: [Event]
    }

    struct Reminder: Decodable, Identifiable {
        let id: String
        let text: String
        let at: Double
        var `repeat`: String?
    }

    struct Event: Decodable {
        let at: Double
        let title: String
        let text: String
        var chat: String?
    }

    var body: some View {
        List {
            if let problem {
                Section {
                    Label(problem, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(Color.pCoral)
                    Button("Повторить") { Task { await load() } }
                }
            }
            if let d = data {
                reminders(d)
                watch(d)
                summary(d)
                own(d)
                feed(d)
            } else if problem == nil {
                ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear)
            }
        }
        .scrollContentBackground(.hidden)
        .background { GlassBackdrop(animated: false) }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("Контроль")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
        .sheet(isPresented: $adding) {
            NewReminder { text, date, again in
                send(["a": "add", "text": text, "at": date.timeIntervalSince1970, "repeat": again])
            }
        }
    }

    // MARK: разделы

    private func reminders(_ d: ControlData) -> some View {
        Section {
            ForEach(d.reminders) { r in
                VStack(alignment: .leading, spacing: 3) {
                    Text(r.text).font(.subheadline.weight(.semibold)).foregroundStyle(Color.pText)
                    Text(when(r)).font(.caption).foregroundStyle(Color.pFog)
                }
                .swipeActions {
                    Button("Удалить", role: .destructive) { send(["a": "del", "id": r.id]) }
                }
            }
            Button { adding = true } label: { Label("Новое напоминание", systemImage: "plus.circle") }
        } header: { Text("Напоминания") } footer: {
            Text(d.reminders.isEmpty ? "Придёт уведомлением на телефон. Компьютер должен быть включён." : "Чтобы удалить, смахните влево.")
        }
    }

    private func watch(_ d: ControlData) -> some View {
        Section {
            row("exclamationmark.triangle", .pCoral, "Чаты и лимит", "Чат завис на полчаса или лимит Claude потрачен на 90%", flag("stuck", \.stuck))
            row("desktopcomputer", .pBlue, "Компьютер", "Кончается место на диске или память", flag("pc", \.pc))
        } header: { Text("Следить и предупреждать") }
    }

    private func summary(_ d: ControlData) -> some View {
        Section {
            row("sun.max", .pAmber, "Утренняя сводка", "Что сделано за сутки, кто ждёт ответа, планы на день", flag("summary", \.summary))
            if d.summary {
                DatePicker("Во сколько", selection: Binding(
                    get: { Calendar.current.startOfDay(for: .now).addingTimeInterval(Double(data?.summary_at ?? 540) * 60) },
                    set: {
                        let c = Calendar.current.dateComponents([.hour, .minute], from: $0)
                        let m = (c.hour ?? 0) * 60 + (c.minute ?? 0)
                        data?.summary_at = m
                        send(["a": "set", "summary_at": m])
                    }), displayedComponents: .hourAndMinute)
            }
            Button(summarySent ? "Отправлена, придёт через полминуты" : "Прислать сейчас") {
                summarySent = true
                send(["a": "now"])
                Task {
                    try? await Task.sleep(for: .seconds(15))
                    await load()
                    summarySent = false
                }
            }
            .disabled(summarySent)
        } header: { Text("Сводка") }
    }

    private func own(_ d: ControlData) -> some View {
        Section {
            TextField("Например: пиши коротко, сначала самое срочное", text: $rules, axis: .vertical)
                .lineLimit(2...8)
            if rules.trimmingCharacters(in: .whitespacesAndNewlines) != d.rules {
                Button("Сохранить правила") { send(["a": "set", "rules": rules]) }
            }
        } header: { Text("Свои правила для сводки") } footer: {
            Text("Пусто — сводка бесплатная. С правилами её пишет Claude и тратит немного вашего лимита.")
        }
    }

    @ViewBuilder private func feed(_ d: ControlData) -> some View {
        if !d.feed.isEmpty {
            Section {
                ForEach(Array(d.feed.prefix(15).enumerated()), id: \.offset) { _, e in
                    Button {
                        if let c = e.chat, !c.isEmpty { openChat(c) }
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(e.title).font(.subheadline.weight(.semibold)).foregroundStyle(Color.pText)
                                Spacer()
                                Text(Date(timeIntervalSince1970: e.at), format: .dateTime.day().month().hour().minute())
                                    .font(.caption2).foregroundStyle(Color.pDim)
                            }
                            Text(e.text).font(.footnote).foregroundStyle(Color.pFog).multilineTextAlignment(.leading)
                        }
                    }
                    .buttonStyle(.plain)
                }
            } header: { Text("Что было") }
        }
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

    private func flag(_ name: String, _ key: WritableKeyPath<ControlData, Bool>) -> Binding<Bool> {
        Binding(
            get: { data?[keyPath: key] ?? false },
            set: { data?[keyPath: key] = $0; send(["a": "set", name: $0]) }
        )
    }

    private func when(_ r: Reminder) -> String {
        let date = Date(timeIntervalSince1970: r.at)
        let t = date.formatted(.dateTime.day().month().hour().minute())
        switch r.repeat {
        case "day": return "Каждый день, следующее \(t)"
        case "week": return "Каждую неделю, следующее \(t)"
        default: return t
        }
    }

    // MARK: связь с компьютером

    private func load() async {
        if store.demo {
            if data == nil {
                let now = Date().timeIntervalSince1970
                data = ControlData(stuck: true, pc: true, summary: true, summary_at: 540, rules: "",
                                   reminders: [Reminder(id: "1", text: "Выложить новое видео", at: now + 7200, repeat: ""),
                                               Reminder(id: "2", text: "Проверить заявки с сайта", at: now + 86400, repeat: "day")],
                                   feed: [Event(at: now - 3600, title: "Сводка", text: "Ждут тебя: 2. За сутки работали: 5.", chat: "")])
            }
            return
        }
        do {
            let d: ControlData = try await store.api.get("/api/control")
            apply(d)
        } catch {
            problem = "Не получилось открыть. Проверьте, что компьютер включён и программа «Пульт» обновлена. \(error.localizedDescription)"
        }
    }

    private func apply(_ d: ControlData) {
        // набранное, но ещё не сохранённое не затираем
        if data == nil || rules == data?.rules { rules = d.rules }
        data = d
        problem = nil
    }

    private func send(_ body: [String: Any]) {
        if store.demo { store.askPC = true; return }
        Task {
            do {
                let d: ControlData = try await store.api.post("/api/control", body)
                if body["rules"] != nil { rules = d.rules }
                apply(d)
            } catch {
                problem = error.localizedDescription
                if let d: ControlData = try? await store.api.get("/api/control") { data = d }
            }
        }
    }
}

private struct NewReminder: View {
    @Environment(\.dismiss) private var dismiss
    let add: (String, Date, String) -> Void

    @State private var text = ""
    @State private var date = Date().addingTimeInterval(3600)
    @State private var again = ""
    @FocusState private var typing: Bool

    var body: some View {
        NavigationStack {
            Form {
                TextField("О чём напомнить", text: $text, axis: .vertical).lineLimit(2...5).focused($typing)
                DatePicker("Когда", selection: $date, in: Date()...)
                Picker("Повторять", selection: $again) {
                    Text("Не повторять").tag("")
                    Text("Каждый день").tag("day")
                    Text("Каждую неделю").tag("week")
                }
            }
            .navigationTitle("Напоминание")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Добавить") {
                        add(text.trimmingCharacters(in: .whitespacesAndNewlines), date, again)
                        dismiss()
                    }
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear { typing = true }
        }
        .presentationDetents([.medium, .large])
    }
}
