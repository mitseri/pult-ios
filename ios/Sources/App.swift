import CoreImage
import PhotosUI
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
    static let pMe = dyn(0xdfe6f2, 0x2a3242)          // мои сообщения
    static let pMeText = dyn(0x141821, 0xe6e8ec)
    static let pMint = dyn(0x15803d, 0x3ddc84)        // работает
    static let pAmber = dyn(0xa16207, 0xffb020)       // ждёт
    static let pCoral = dyn(0xb91c1c, 0xff5a4f)       // ошибка
    static let pMintSoft = dyn(0xdcfce7, 0x1b2a22)
    static let pAmberSoft = dyn(0xfff1c2, 0x2d2717)
    static let pCoralSoft = dyn(0xffe0dc, 0x2e1e1e)
}

@main
struct PultApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var store = Store()
    @State private var subs = Subs()
    @Environment(\.scenePhase) private var phase
    @AppStorage("theme") private var theme = "system"   // system / light / dark
    @AppStorage("introSeen") private var introSeen = false   // презентация первого запуска показана
    @State private var splash = !CommandLine.arguments.contains("-demo")   // заставка при запуске

    var body: some Scene {
        WindowGroup {
            @Bindable var store = store
            Group {
                if store.demo && !introSeen && !CommandLine.arguments.contains("-demo") {
                    IntroView { introSeen = true }
                } else if store.paired {
                    // подписка обязательна; в тестовой сборке пускаем, пока App Store не отдаёт товар
                    if !CommandLine.arguments.contains("-paywall") && (store.demo || subs.active || (Subs.testBuild && subs.checked && subs.product == nil)) {
                        ChatListView()
                            .modifier(OfflineCover())
                            .alert("Подключи компьютер", isPresented: $store.askPC) {
                                Button("Подключить") { store.logout() }
                                Button("Скачать программу") { UIApplication.shared.open(URL(string: "https://pult-site.laau-site.workers.dev/download")!) }
                                Button("Позже", role: .cancel) {}
                            } message: {
                                Text("Без компьютера приложение работает как демо и не пишет в чаты. Поставь программу «Пульт» на Windows или Mac и подключи её — откроются все функции.")
                            }
                    } else if subs.checked || CommandLine.arguments.contains("-paywall") {
                        NavigationStack { PaywallView() }
                    } else {
                        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.pBg)
                    }
                } else {
                    PairView()
                }
            }
            .environment(store)
            .environment(subs)
            .task { await subs.refresh() }
            .preferredColorScheme(theme == "light" ? .light : theme == "dark" ? .dark : nil)
            .tint(.pBlue)
            .overlay { if splash { SplashView().transition(.opacity) } }
            .task {
                try? await Task.sleep(for: .seconds(0.35))
                withAnimation(.easeOut(duration: 0.25)) { splash = false }
            }
            .onAppear { let a = CommandLine.arguments; if a.contains("-demo") { theme = a.contains("-dark") ? "dark" : "light" } }
            .onAppear { KeyboardDismisser.shared.install() }
            .onAppear { HangWatch.shared.start() }
            .onChange(of: PushHub.shared.token) { _, t in if let t { Task { await store.sendPushToken(t) } } }
            .onChange(of: phase) { _, p in
                HangWatch.shared.set(active: p == .active)
                if p == .active { store.foreground(); Task { await subs.refresh() } } else if p == .background { store.background() }
            }
        }
    }
}

struct PairView: View {
    @Environment(Store.self) private var store
    @State private var scanning = false
    @State private var tailscale = false
    @State private var step = 0
    @State private var code = ""
    @State private var pairCode = ""
    @State private var busy = false
    @State private var error: String?
    @State private var qrPhoto: PhotosPickerItem?
    @State private var link: String?          // ссылка подключения извне — сначала спрашиваем

    var body: some View {
        @Bindable var store = store
        VStack(alignment: .leading, spacing: 18) {
            Text("Пульт ИИ-чатов").font(.largeTitle.bold()).foregroundStyle(Color.pText)
                .onLongPressGesture(minimumDuration: 2) { error = nil; tailscale = true }  // скрытый вход через Tailscale
            if !tailscale {
                Text("Открой программу «Пульт» на компьютере — QR-код уже в её окне. Наведи на него камеру или введи код под ним.")
                    .foregroundStyle(Color.pFog)
                Link(destination: URL(string: "https://pult-site.laau-site.workers.dev/download")!) {
                    Label("Нет программы на компе? Скачать для Windows или Mac", systemImage: "arrow.down.circle")
                        .font(.callout.weight(.semibold))
                }
                .foregroundStyle(Color.pMint)
                if let r = store.logoutReason, error == nil { Text(r).foregroundStyle(Color.pAmber).font(.callout) }
                if let error { Text(error).foregroundStyle(Color.pCoral).font(.callout) }
                Button {
                    error = nil
                    store.logoutReason = nil
                    scanning = true
                } label: {
                    Label(busy ? "Подключаюсь…" : "Сканировать QR", systemImage: "qrcode.viewfinder")
                        .frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent).disabled(busy)
                HStack(spacing: 10) {
                    TextField("Код: XXXXX-XXXXX", text: $pairCode)
                        .textInputAutocapitalization(.characters).autocorrectionDisabled()
                        .font(.title3.monospaced())
                        .padding(12).pGlass(12)
                        .submitLabel(.go)
                        .onSubmit { Task { await pairByCode() } }
                    Button("Войти") { Task { await pairByCode() } }
                        .buttonStyle(.bordered).disabled(busy || pairCode.count < 10)
                }
                PhotosPicker(selection: $qrPhoto, matching: .images) {
                    Label("QR из галереи (скриншот или фото)", systemImage: "photo")
                        .frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                .buttonStyle(.bordered).disabled(busy)
                .onChange(of: qrPhoto) { _, item in
                    guard let item else { return }
                    Task { await pairFromPhoto(item) }
                }
                Button("Вставить ссылку из буфера") {
                    if let s = UIPasteboard.general.string { Task { await pair(s) } }
                }
                .foregroundStyle(Color.pBlue).disabled(busy)
                Button {
                    store.logoutReason = nil
                    store.startDemo()
                } label: {
                    Label("Пока без компьютера", systemImage: "play.rectangle")
                        .frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                .buttonStyle(.bordered).disabled(busy)
                Spacer()
            } else {
                Text(step == 0 ? "Адрес компа в Tailscale, как у веб-пульта." : "Код пришёл в Telegram. Действует 5 минут.")
                    .foregroundStyle(Color.pFog)
                if step == 0 {
                    TextField("имя-компа.….ts.net:8443", text: $store.address)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                        .padding(12).pGlass(12)
                } else {
                    TextField("Код из 6 цифр", text: $code)
                        .keyboardType(.numberPad).font(.title2.monospacedDigit())
                        .padding(12).pGlass(12)
                }
                if let error { Text(error).foregroundStyle(Color.pCoral).font(.callout) }
                Button {
                    Task { await go() }
                } label: {
                    Text(step == 0 ? "Получить код" : "Войти").frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent).disabled(busy)
                Button("Назад") {
                    if step == 1 { step = 0; code = "" } else { tailscale = false }
                    error = nil
                }
                .foregroundStyle(Color.pDim)
                Spacer()
            }
        }
        .padding(24)
        .background { GlassBackdrop() }
        .sheet(isPresented: $scanning) {
            ZStack(alignment: .top) {
                QRScanner { text in
                    scanning = false
                    Task { await pair(text) }
                }
                .ignoresSafeArea()
                Text("Наведи на QR-код на экране компьютера")
                    .font(.callout).padding(10).background(.ultraThinMaterial, in: Capsule()).padding(.top, 24)
            }
        }
        .onOpenURL { url in
            if RelayPair.parse(url.absoluteString) != nil { link = url.absoluteString } else { error = "Эта ссылка не подходит для подключения." }
        }
        .alert("Подключить компьютер «\(link.flatMap { RelayPair.parse($0)?.0.n } ?? "ПК")»?",
               isPresented: Binding(get: { link != nil }, set: { if !$0 { link = nil } })) {
            Button("Подключить") { if let l = link { Task { await pair(l) } } }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Соглашайся, только если это твой компьютер и ты сам открыл эту ссылку.")
        }
    }

    private func pair(_ text: String) async {
        busy = true
        error = nil
        defer { busy = false }
        do {
            try await store.pairQR(text)
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func pairFromPhoto(_ item: PhotosPickerItem) async {
        defer { qrPhoto = nil }
        error = nil
        guard let data = try? await item.loadTransferable(type: Data.self), let img = CIImage(data: data),
              let det = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]),
              let text = det.features(in: img).compactMap({ ($0 as? CIQRCodeFeature)?.messageString }).first
        else { error = "На картинке не нашёл QR-код. Пришли целый QR без обрезки."; return }
        await pair(text)
    }

    private func pairByCode() async {
        busy = true
        error = nil
        defer { busy = false }
        do {
            try await store.pairCode(pairCode)
        } catch {
            self.error = error.localizedDescription
        }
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

// Заставка: фото «лава» (Unsplash, 4ZFeOnVwoek) + значок и название.
struct SplashView: View {
    var body: some View {
        Color("LaunchBg")
            .overlay { Image("SplashBg").resizable().scaledToFill() }
            .clipped()
            .overlay {
            VStack(spacing: 14) {
                Image("AppLogo").resizable().frame(width: 112, height: 112)
                    .shadow(color: .black.opacity(0.5), radius: 24, y: 14)
                Text("Пульт").font(.system(size: 30, weight: .semibold)).foregroundStyle(.white)
                Text("ИИ-чаты с компьютера").font(.subheadline).foregroundStyle(.white.opacity(0.65))
            }
            }
            .ignoresSafeArea()
    }
}
