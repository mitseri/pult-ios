import SwiftUI

// Цвета: светлая тема — «плитки», тёмная — «пульт управления». Меняются сами по теме.
extension UIColor {
    convenience init(hex: UInt32) {
        self.init(red: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255, blue: CGFloat(hex & 0xff) / 255, alpha: 1)
    }
}

extension Color {
    static func dyn(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light) })
    }
    static let pBg = dyn(0xeef0f3, 0x15171b)
    static let pPanel = dyn(0xffffff, 0x1f2228)
    static let pLine = dyn(0xe3e6eb, 0x2a2e36)
    static let pText = dyn(0x141821, 0xe6e8ec)
    static let pFog = dyn(0x4b5563, 0x9aa3b2)
    static let pDim = dyn(0x6a7282, 0x7d8594)
    static let pBlue = dyn(0x2563eb, 0x6b9bff)
    static let pMe = dyn(0x141821, 0x2a3242)          // мои сообщения
    static let pMeText = dyn(0xffffff, 0xe6e8ec)
    static let pMint = dyn(0x15803d, 0x3ddc84)        // работает
    static let pAmber = dyn(0xa16207, 0xffb020)       // ждёт
    static let pCoral = dyn(0xb91c1c, 0xff5a4f)       // ошибка
    static let pMintSoft = dyn(0xdcfce7, 0x1b2a22)
    static let pAmberSoft = dyn(0xfff1c2, 0x2d2717)
    static let pCoralSoft = dyn(0xffe0dc, 0x2e1e1e)
}

@main
struct PultApp: App {
    @State private var store = Store()
    @Environment(\.scenePhase) private var phase
    @AppStorage("theme") private var theme = "system"   // system / light / dark

    var body: some Scene {
        WindowGroup {
            Group {
                if store.paired {
                    ChatListView()
                } else {
                    PairView()
                }
            }
            .environment(store)
            .preferredColorScheme(theme == "light" ? .light : theme == "dark" ? .dark : nil)
            .tint(.pBlue)
            .onAppear { let a = CommandLine.arguments; if a.contains("-demo") { theme = a.contains("-dark") ? "dark" : "light" } }
            .onChange(of: phase) { _, p in
                if p == .active { store.start(); Task { await store.loadChats() } } else if p == .background { store.stopStream() }
            }
        }
    }
}

struct PairView: View {
    @Environment(Store.self) private var store
    @State private var step = 0
    @State private var code = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        @Bindable var store = store
        VStack(alignment: .leading, spacing: 18) {
            Text("Пульт Claude").font(.largeTitle.bold()).foregroundStyle(Color.pText)
            Text(step == 0 ? "Адрес компа в Tailscale, как у веб-пульта." : "Код пришёл в Telegram. Действует 5 минут.")
                .foregroundStyle(Color.pFog)
            if step == 0 {
                TextField("mitseri.….ts.net:8443", text: $store.address)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                    .padding(12).background(Color.pPanel).clipShape(RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.pLine))
            } else {
                TextField("Код из 6 цифр", text: $code)
                    .keyboardType(.numberPad).font(.title2.monospacedDigit())
                    .padding(12).background(Color.pPanel).clipShape(RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.pLine))
            }
            if let error { Text(error).foregroundStyle(Color.pCoral).font(.callout) }
            Button {
                Task { await go() }
            } label: {
                Text(step == 0 ? "Получить код" : "Войти").frame(maxWidth: .infinity).padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent).disabled(busy)
            if step == 1 {
                Button("Назад") { step = 0; code = ""; error = nil }.foregroundStyle(Color.pDim)
            }
            Spacer()
        }
        .padding(24)
        .background(Color.pBg.ignoresSafeArea())
    }

    private func go() async {
        busy = true
        error = nil
        defer { busy = false }
        do {
            if step == 0 { try await store.pairStart(); step = 1 } else { try await store.pairFinish(code: code) }
        } catch {
            self.error = error.localizedDescription
        }
    }
}
