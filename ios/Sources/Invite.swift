import StoreKit
import SwiftUI

/// «Код друга»: друг вводит код пригласившего — скидка 50% ему, а когда он оплатит подписку — и пригласившему.
/// Скидка — одноразовый код предложения App Store; коды раздаёт ретранслятор.
@MainActor @Observable
final class Referral {
    static let shared = Referral()

    struct Reward: Decodable, Hashable { var code: String; var at: Double }
    struct Me: Decodable {
        var code: String
        var friend: Bool
        var invited: Int
        var paidFriends: Int
        var rewards: [Reward]
        var waiting: Int
    }

    var me: Me?
    var error: String?
    var busy = false

    /// Постоянный id для рефералки; он же appAccountToken при покупке, чтобы ретранслятор узнал покупку у Apple.
    static var uid: UUID {
        if let s = Keychain.get("ref.uid"), let u = UUID(uuidString: s) { return u }
        let u = UUID()
        Keychain.set(u.uuidString.lowercased(), for: "ref.uid")
        return u
    }

    private struct Fail: Decodable { var error: String? }

    private func call(_ path: String, _ extra: [String: Any] = [:]) async throws -> (Int, Data) {
        var req = URLRequest(url: URL(string: PairCode.relay + path)!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: extra.merging(["uid": Self.uid.uuidString.lowercased()]) { a, _ in a })
        req.timeoutInterval = 20
        let (d, r) = try await URLSession.shared.data(for: req)
        return ((r as? HTTPURLResponse)?.statusCode ?? 0, d)
    }

    func load(demo: Bool) async {
        if demo {
            me = Me(code: "K7M2QX", friend: true, invited: 3, paidFriends: 1,
                    rewards: [Reward(code: "PULT50R8WN", at: Date().timeIntervalSince1970)], waiting: 1)
            return
        }
        await flushPaid()
        do {
            let (s, d) = try await call("/v1/ref/me")
            if s == 200 { me = try JSONDecoder().decode(Me.self, from: d); error = nil }
            else { error = "Не удалось загрузить код. Попробуй позже." }
        } catch { self.error = "Нет связи. Попробуй позже." }
    }

    func redeem(_ code: String) async -> Bool {
        busy = true; defer { busy = false }
        do {
            let (s, d) = try await call("/v1/ref/redeem", ["code": code.trimmingCharacters(in: .whitespaces).uppercased()])
            if s == 200 { me = try JSONDecoder().decode(Me.self, from: d); error = nil; return true }
            error = (try? JSONDecoder().decode(Fail.self, from: d))?.error ?? "Не получилось"
        } catch { self.error = "Нет связи. Попробуй позже." }
        return false
    }

    /// Покупка подписки: запомнить сделку и сообщить ретранслятору (пригласивший получит скидку).
    func notePurchase(_ tx: UInt64) async {
        UserDefaults.standard.set(String(tx), forKey: "ref.tx")
        await flushPaid()
    }

    private func flushPaid() async {
        guard let tx = UserDefaults.standard.string(forKey: "ref.tx") else { return }
        guard let r = try? await call("/v1/ref/paid", ["tx": tx]) else { return }
        let s = r.0
        if s != 503 && s != 0 { UserDefaults.standard.removeObject(forKey: "ref.tx") }   // 503 — проверка у Apple ещё не настроена
    }
}

struct InviteView: View {
    @Environment(Store.self) private var store
    @State private var ref = Referral.shared
    @State private var friendCode = ""
    @State private var redeemSheet = false
    @State private var copied: String?

    private var shareText: String {
        "Управляю Claude Code на компьютере прямо с телефона — приложение «Пульт». Мой код друга: \(ref.me?.code ?? "") — по нему скидка 50% тебе и мне."
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Скидка 50% тебе и другу").font(.title2.bold()).foregroundStyle(Color.pText)
                    Text("Друг вводит твой код — первый месяц бесплатно, а первый платный — со скидкой 50%. Когда он оформит подписку, такую же скидку получаешь ты. Друзей — сколько угодно.")
                        .font(.subheadline).foregroundStyle(Color.pFog)
                }
                .padding(.top, 8)

                myCode
                friendBlock
                rewards

                if let e = ref.error { Text(e).font(.footnote).foregroundStyle(Color.pCoral) }
            }
            .padding(.horizontal, 20).padding(.bottom, 30)
        }
        .background { GlassBackdrop(animated: false) }
        .navigationTitle("Пригласи друга")
        .navigationBarTitleDisplayMode(.inline)
        .offerCodeRedemption(isPresented: $redeemSheet) { _ in Task { await ref.load(demo: store.demo) } }
        .task { await ref.load(demo: store.demo) }
        .refreshable { await ref.load(demo: store.demo) }
    }

    private var myCode: some View {
        VStack(spacing: 14) {
            Text("Твой код").font(.caption.weight(.semibold)).foregroundStyle(Color.pDim).textCase(.uppercase)
            Text(ref.me?.code ?? "······")
                .font(.system(size: 40, weight: .bold, design: .monospaced)).tracking(6)
                .foregroundStyle(Color.pText).redacted(reason: ref.me == nil ? .placeholder : [])
                .textSelection(.enabled)
            HStack(spacing: 10) {
                Button { copy(ref.me?.code) } label: {
                    Label(copied != nil && copied == ref.me?.code ? String("Скопировано") : String("Копировать"), systemImage: "doc.on.doc")
                        .frame(maxWidth: .infinity).frame(height: 44)
                }
                .buttonStyle(GlassPress()).pGlass(12, interactive: true)
                ShareLink(item: shareText) {
                    Label("Поделиться", systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity).frame(height: 44)
                        .foregroundStyle(Color.pBg).background(Color.pText).clipShape(RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(GlassPress())
            }
            .font(.subheadline.weight(.semibold)).foregroundStyle(Color.pText)
            .disabled(ref.me == nil)
            if let m = ref.me, m.invited > 0 {
                HStack(spacing: 18) {
                    stat("\(m.invited)", "пришли по коду")
                    stat("\(m.paidFriends)", "оформили подписку")
                }
            }
        }
        .frame(maxWidth: .infinity).padding(18).pGlass(22)
    }

    private func stat(_ n: String, _ t: String) -> some View {
        VStack(spacing: 2) {
            Text(n).font(.title3.bold().monospacedDigit()).foregroundStyle(Color.pAmber)
            Text(t).font(.caption).foregroundStyle(Color.pFog)
        }
    }

    @ViewBuilder private var friendBlock: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Код друга").font(.headline).foregroundStyle(Color.pText)
            if ref.me?.friend == true {
                Label("Код друга введён — скидка ниже", systemImage: "checkmark.seal")
                    .font(.subheadline).foregroundStyle(Color.pMint)
            } else {
                Text("Тебя пригласили? Введи код — скидка 50% твоя.").font(.footnote).foregroundStyle(Color.pFog)
                HStack(spacing: 10) {
                    TextField("Например, K7M2QX", text: $friendCode)
                        .font(.system(.body, design: .monospaced))
                        .textInputAutocapitalization(.characters).autocorrectionDisabled()
                        .padding(.horizontal, 12).frame(height: 44).pGlass(12)
                    Button {
                        Task { if await ref.redeem(friendCode) { friendCode = "" } }
                    } label: {
                        Group { if ref.busy { ProgressView() } else { Text("Применить") } }
                            .font(.subheadline.weight(.semibold)).padding(.horizontal, 16).frame(height: 44)
                            .foregroundStyle(Color.pBg).background(Color.pText).clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(GlassPress())
                    .disabled(friendCode.trimmingCharacters(in: .whitespaces).count != 6 || ref.busy)
                }
            }
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading).pGlass(18)
    }

    @ViewBuilder private var rewards: some View {
        if let m = ref.me, !m.rewards.isEmpty || m.waiting > 0 {
            VStack(alignment: .leading, spacing: 10) {
                Text("Твои скидки").font(.headline).foregroundStyle(Color.pText)
                ForEach(m.rewards, id: \.self) { r in
                    HStack(spacing: 12) {
                        Image(systemName: "tag").foregroundStyle(Color.pAmber)
                            .frame(width: 30, height: 30).background(Color.pAmber.opacity(0.14)).clipShape(RoundedRectangle(cornerRadius: 8))
                        VStack(alignment: .leading, spacing: 2) {
                            Text("−50% на месяц").font(.subheadline.weight(.semibold)).foregroundStyle(Color.pText)
                            Text(r.code).font(.caption.monospaced()).foregroundStyle(Color.pFog).textSelection(.enabled)
                        }
                        Spacer()
                        Button("Активировать") { copy(r.code); redeemSheet = true }
                            .font(.subheadline.weight(.semibold)).buttonStyle(.borderedProminent).tint(.pAmber)
                    }
                }
                if m.waiting > 0 {
                    Label(m.waiting == 1 ? String("Ещё одна скидка готовится — появится здесь") : String("Ещё скидок готовится: \(m.waiting)"),
                          systemImage: "hourglass")
                        .font(.footnote).foregroundStyle(Color.pFog)
                }
                Text("«Активировать» копирует код и открывает окно App Store — вставь код туда.")
                    .font(.caption).foregroundStyle(Color.pDim)
            }
            .padding(16).frame(maxWidth: .infinity, alignment: .leading).pGlass(18)
        }
    }

    private func copy(_ s: String?) {
        guard let s else { return }
        UIPasteboard.general.string = s
        copied = s
    }
}
