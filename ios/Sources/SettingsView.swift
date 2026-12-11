import SwiftUI

/// Настройки приложения в одном месте.
struct SettingsView: View {
    @Environment(Store.self) private var store
    @Environment(Subs.self) private var subs
    @State private var restored: String?
    @AppStorage("theme") private var theme = "system"
    @AppStorage("layout") private var layout = "tiles"
    @AppStorage("listMode") private var mode = "projects"
    @AppStorage("chatFont") private var chatFont = 15.0
    let unpair: () -> Void

    private var version: String {
        let i = Bundle.main.infoDictionary
        return "\(i?["CFBundleShortVersionString"] as? String ?? "?") (\(i?["CFBundleVersion"] as? String ?? "?"))"
    }

    var body: some View {
        List {
            Section("Вид") {
                Picker("Шрифт в чате", selection: $chatFont) {
                    Text("Мелкий").tag(13.0)
                    Text("Обычный").tag(15.0)
                    Text("Крупный").tag(17.0)
                    Text("Очень крупный").tag(19.0)
                }
                Picker("Тема", selection: $theme) {
                    Text("Как в системе").tag("system")
                    Text("Светлая").tag("light")
                    Text("Тёмная").tag("dark")
                }
                Picker("Список чатов", selection: $layout) {
                    Text("Плитки").tag("tiles")
                    Text("Пульт").tag("panel")
                }
                Picker("Показывать по умолчанию", selection: $mode) {
                    Text("Проекты").tag("projects")
                    Text("Мои").tag("mine")
                    Text("Все").tag("all")
                }
            }
            Section("Чаты") {
                NavigationLink { ChatAccessView(chatID: "") } label: { Label("Доступ для новых чатов", systemImage: "lock.open") }
                NavigationLink(value: ChatListView.managePage) { Label("Проекты и чаты", systemImage: "folder.badge.gearshape") }
                NavigationLink(value: ChatListView.rulesPage) { Label("Правила", systemImage: "text.badge.checkmark") }
                NavigationLink(value: ChatListView.linksPage) { Label("Ссылки", systemImage: "link") }
                NavigationLink(value: ChatListView.notifyPage) { Label("Уведомления", systemImage: "bell.badge") }
            }
            Section("Компьютер") {
                HStack {
                    Label("Связь", systemImage: "desktopcomputer")
                    Spacer()
                    Text(store.online ? "на связи" : "нет связи").foregroundStyle(store.online ? Color.pMint : Color.pDim)
                }
                if let n = store.pcName { LabeledContent("Компьютер", value: n) }
                NavigationLink(value: ChatListView.pcPage) { Label("Управление компьютером", systemImage: "slider.horizontal.3") }
            }
            Section("Подписка") {
                NavigationLink(value: ChatListView.invitePage) { Label("Пригласи друга — −50%", systemImage: "gift") }
                Link(destination: URL(string: "itms-apps://apps.apple.com/account/subscriptions")!) {
                    Label("Управлять подпиской", systemImage: "creditcard")
                }
                Button {
                    Task {
                        subs.error = nil
                        await subs.restore()
                        restored = subs.active ? "Подписка восстановлена." : "Активная подписка не найдена."
                    }
                } label: { Label("Восстановить покупки", systemImage: "arrow.clockwise") }
                .disabled(subs.busy)
            }
            Section("О приложении") {
                NavigationLink(value: ChatListView.helpPage) { Label("Инструкция", systemImage: "book") }
                LabeledContent("Версия", value: version)
                Link("Условия использования", destination: Subs.terms)
                Link("Конфиденциальность", destination: Subs.privacy)
            }
            Section {
                Button("Отвязать телефон", role: .destructive) { unpair() }
            } footer: { Text("Чтобы вернуться, нужно снова отсканировать QR на компьютере.") }
        }
        .scrollContentBackground(.hidden)
        .background { GlassBackdrop() }
        .navigationTitle("Настройки")
        .alert(restored ?? "", isPresented: Binding(get: { restored != nil }, set: { if !$0 { restored = nil } })) {
            Button("Ок", role: .cancel) {}
        }
        .navigationBarTitleDisplayMode(.inline)
    }
}
