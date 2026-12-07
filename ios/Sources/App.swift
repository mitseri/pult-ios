import SwiftUI

// Цвета веб-пульта core2 (app.css), чтобы приложение выглядело так же
extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xff) / 255, green: Double((hex >> 8) & 0xff) / 255, blue: Double(hex & 0xff) / 255)
    }
    static let pBg = Color(hex: 0xf3f5f9)
    static let pPanel = Color.white
    static let pLine = Color(hex: 0xdde3ee)
    static let pText = Color(hex: 0x132140)
    static let pFog = Color(hex: 0x47577a)
    static let pDim = Color(hex: 0x66759a)
    static let pBlue = Color(hex: 0x2563eb)
    static let pBlueSoft = Color(hex: 0xe6eefd)
    static let pMint = Color(hex: 0x0c7a4f)
    static let pAmber = Color(hex: 0x9a6100)
    static let pCoral = Color(hex: 0xcc3d34)
}

@main
struct PultApp: App {
    @State private var store = Store()
    @Environment(\.scenePhase) private var phase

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
            .preferredColorScheme(.light)
            .tint(.pBlue)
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
