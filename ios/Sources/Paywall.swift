import StoreKit
import SwiftUI

/// Подписка «Пульт» ($5.99/мес, первый месяц бесплатно — пробный период настроен в App Store Connect).
@MainActor @Observable
final class Subs {
    static let productID = "ua.pultclaude.pro.monthly"
    /// TestFlight и проверка Apple — чек «песочницы»; у обычных покупателей из App Store его нет.
    static var testBuild: Bool { Bundle.main.appStoreReceiptURL?.lastPathComponent == "sandboxReceipt" }
    static let terms = URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!
    static let privacy = URL(string: "https://pult-site.laau-site.workers.dev/privacy.html")!

    var product: Product?
    var active = UserDefaults.standard.bool(forKey: "subActive")   // с прошлого раза: не ждать App Store на запуске
    var checked = false
    var trialAvailable = true
    var busy = false
    var error: String?
    private var updates: Task<Void, Never>?

    init() {
        updates = Task { [weak self] in
            for await r in Transaction.updates {
                if case .verified(let t) = r { await t.finish() }
                await self?.refresh()
            }
        }
    }

    func refresh() async {
        var on = false
        for await r in Transaction.currentEntitlements {
            if case .verified(let t) = r, t.productID == Self.productID, t.revocationDate == nil { on = true }
        }
        active = on
        UserDefaults.standard.set(on, forKey: "subActive")
        if on { checked = true }        // своя покупка проверяется на телефоне; товар из магазина можно догрузить потом
        if product == nil { product = try? await Product.products(for: [Self.productID]).first }
        if let sub = product?.subscription { trialAvailable = await sub.isEligibleForIntroOffer }
        checked = true
    }

    func buy() async {
        guard let product else { error = "Подписка пока недоступна. Попробуй позже."; return }
        busy = true; defer { busy = false }
        do {
            switch try await product.purchase(options: [.appAccountToken(Referral.uid)]) {
            case .success(let r):
                if case .verified(let t) = r {
                    await t.finish()
                    await Referral.shared.notePurchase(t.originalID)
                }
                await refresh()
            case .pending: error = "Покупка ждёт подтверждения."
            default: break
            }
        } catch { self.error = error.localizedDescription }
    }

    func restore() async {
        busy = true; defer { busy = false }
        try? await AppStore.sync()
        await refresh()
        if !active { error = "Активная подписка не найдена." }
    }
}

struct PaywallView: View {
    @Environment(Subs.self) private var subs

    private var price: String { subs.product?.displayPrice ?? "$5.99" }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                GlassHero().frame(maxWidth: .infinity).padding(.top, 24)
                VStack(alignment: .leading, spacing: 8) {
                    Text("Пульт").font(.largeTitle.bold()).foregroundStyle(Color.pText)
                    Text("Твой компьютер и все чаты Claude Code — в телефоне.")
                        .font(.body).foregroundStyle(Color.pFog)
                }

                VStack(spacing: 0) {
                    row("desktopcomputer", "Компьютер в кармане", "Экран вживую, клики, файлы, выключение")
                    Divider().opacity(0.5)
                    row("square.grid.2x2", "Все чаты плитками", "Видно, кто работает, кто ждёт, где ошибка")
                    Divider().opacity(0.5)
                    row("bell.badge", "«Задача готова»", "Уведомление, когда Claude закончил")
                    Divider().opacity(0.5)
                    row("slash.circle", "Режимы одним касанием", "Аналитик, варианты с картинками, совет")
                    Divider().opacity(0.5)
                    row("photo.on.rectangle", "Фото и голос", "Прямо в чат на компьютере")
                }
                .pGlass(22)

                VStack(spacing: 10) {
                    Button { Task { await subs.buy() } } label: {
                        Group {
                            if subs.busy { ProgressView().tint(Color.pBg) }
                            else { Text(subs.trialAvailable ? "Попробовать месяц бесплатно" : "Подписаться за \(price)/мес") }
                        }
                        .font(.headline).frame(maxWidth: .infinity).frame(height: 52)
                        .foregroundStyle(Color.pBg).background(Color.pText).clipShape(RoundedRectangle(cornerRadius: 14))
                    }
                    .buttonStyle(GlassPress())
                    .disabled(subs.busy)

                    Text(subs.trialAvailable
                         ? "Первый месяц бесплатно, затем \(price) в месяц. Отменить можно в любой момент в настройках Apple ID не позже чем за 24 часа до продления."
                         : "\(price) в месяц, продлевается автоматически. Отменить можно в настройках Apple ID не позже чем за 24 часа до продления.")
                        .font(.caption).foregroundStyle(Color.pDim).multilineTextAlignment(.center)

                    if let e = subs.error { Text(e).font(.footnote).foregroundStyle(Color.pCoral) }

                    NavigationLink { InviteView() } label: {
                        Label("Есть код друга? Скидка 50%", systemImage: "gift")
                            .font(.subheadline.weight(.semibold)).foregroundStyle(Color.pAmber)
                            .frame(maxWidth: .infinity).frame(height: 44).pGlass(12)
                    }
                    .buttonStyle(GlassPress())

                    HStack(spacing: 18) {
                        Button("Восстановить") { Task { await subs.restore() } }
                        Link("Условия", destination: Subs.terms)
                        Link("Конфиденциальность", destination: Subs.privacy)
                    }
                    .font(.footnote).foregroundStyle(Color.pFog)
                }
            }
            .padding(.horizontal, 20).padding(.bottom, 30)
        }
        .background { GlassBackdrop() }
        .toolbar(.hidden, for: .navigationBar)
    }

    private func row(_ icon: String, _ title: String, _ sub: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 16, weight: .semibold)).foregroundStyle(Color.pBlue)
                .frame(width: 32, height: 32).background(Color.pBlue.opacity(0.12)).clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(Color.pText)
                Text(sub).font(.caption).foregroundStyle(Color.pFog)
            }
            Spacer()
        }
        .padding(14)
    }
}
