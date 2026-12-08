import SwiftUI

/// Задача, которую комп сам отправит в чат в указанное время (один раз).
struct LaterItem: Decodable, Identifiable, Equatable {
    var id: String
    var at: String
    var text: String?
}

struct LaterReply: Decodable { var items: [LaterItem] }

/// Страница «Отправить позже»: выбрать время, посмотреть и отменить запланированное.
struct LaterView: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    let chatID: String
    let title: String
    let body0: String                   // что отправить; пусто — только список
    var onPlanned: () -> Void = {}

    @State private var when = Date().addingTimeInterval(3600)
    @State private var items: [LaterItem] = []
    @State private var error: String?
    @State private var busy = false

    var body: some View {
        List {
            if !body0.isEmpty {
                Section {
                    Text(body0).lineLimit(4).foregroundStyle(Color.pFog).font(.callout)
                    HStack(spacing: 8) {
                        quick("Через час", Date().addingTimeInterval(3600))
                        quick("В 3 ночи", at(3))
                        quick("В 9 утра", at(9))
                    }
                    .listRowBackground(Color.clear)
                    DatePicker("Время", selection: $when, displayedComponents: .hourAndMinute)
                    Button {
                        Task { await plan() }
                    } label: {
                        Label("Отправить в \(hhmm(when))", systemImage: "clock.arrow.circlepath")
                            .font(.headline).frame(maxWidth: .infinity)
                    }
                    .disabled(busy)
                } header: {
                    Text("Что отправить")
                } footer: {
                    Text("Компьютер сам отправит задачу в ближайшие \(hhmm(when)). Телефон может быть выключен.")
                }
            }
            Section("Запланировано") {
                if items.isEmpty {
                    Text("Пока ничего").foregroundStyle(Color.pDim)
                }
                ForEach(items) { x in
                    HStack(alignment: .top, spacing: 10) {
                        Text(x.at).font(.body.monospacedDigit().weight(.semibold)).foregroundStyle(Color.pAmber)
                        Text(x.text ?? "").lineLimit(3).foregroundStyle(Color.pText)
                    }
                    .swipeActions {
                        Button(role: .destructive) { Task { await drop(x) } } label: { Label("Отменить", systemImage: "trash") }
                    }
                }
            }
            if let error { Text(error).foregroundStyle(Color.pCoral).font(.footnote) }
        }
        .scrollContentBackground(.hidden)
        .background { GlassBackdrop(animated: false) }
        .navigationTitle("Отправить позже")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private func quick(_ name: String, _ d: Date) -> some View {
        Button(name) { when = d }
            .buttonStyle(.bordered).tint(Calendar.current.isDate(d, equalTo: when, toGranularity: .minute) ? Color.pAmber : Color.pFog)
            .font(.footnote.weight(.semibold))
    }

    private func at(_ h: Int) -> Date {
        Calendar.current.date(bySettingHour: h, minute: 0, second: 0, of: Date()) ?? Date()
    }

    private func hhmm(_ d: Date) -> String {
        let c = Calendar.current.dateComponents([.hour, .minute], from: d)
        return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }

    private func load() async {
        if store.demo { items = [LaterItem(id: "d1", at: "03:00", text: "Прогони тесты и собери отчёт")]; return }
        do {
            let r: LaterReply = try await store.api.get("/api/later?chat=" + (chatID.addingPercentEncoding(withAllowedCharacters: .pultSafe) ?? chatID))
            items = r.items.sorted { $0.at < $1.at }
        } catch { self.error = error.localizedDescription }
    }

    private func plan() async {
        busy = true
        defer { busy = false }
        do {
            let _: LaterItem = try await store.api.post("/api/later", ["chat": chatID, "text": body0, "at": hhmm(when), "title": title])
            onPlanned()
            dismiss()
        } catch { self.error = error.localizedDescription }
    }

    private func drop(_ x: LaterItem) async {
        do {
            struct R: Decodable { var ok: Bool? }
            let _: R = try await store.api.post("/api/later/del", ["id": x.id])
            items.removeAll { $0.id == x.id }
        } catch { self.error = error.localizedDescription }
    }
}
