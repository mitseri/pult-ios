import SwiftUI
import UIKit

// MARK: - Компьютер → Система: состояние, буфер обмена, программы, уборка

private struct Drive: Identifiable { let name: String, free: Int, total: Int, pct: Int; var id: String { name } }
private struct Program: Identifiable { let pid: Int, name: String, title: String, mb: Int; var id: Int { pid } }
private struct Heavy: Identifiable { let name: String, mb: Int; var id: String { name } }
private struct Junk: Identifiable { let id: String, cat: String, name: String, why: String, mb: Double }
private struct SysReply: Decodable { var ok: Bool?; var text: String?; var moved: Int?; var bad: Int? }

private func gb(_ mb: Double) -> String { mb >= 1024 ? String(format: "%.1f ГБ", mb / 1024) : "\(Int(mb.rounded())) МБ" }

struct SystemPane: View {
    @Environment(Store.self) private var store
    @State private var loaded = false
    @State private var cpu = 0
    @State private var ram = 0
    @State private var ramGB = 0
    @State private var upHours = 0
    @State private var gpu: String?
    @State private var battery: String?
    @State private var warns: [String] = []
    @State private var drives: [Drive] = []
    @State private var programs: [Program] = []
    @State private var heavy: [Heavy] = []
    @State private var closing: Program?
    @State private var junk: [Junk] = []
    @State private var picked: Set<String> = []
    @State private var scanning = false
    @State private var scanned = false
    @State private var cleaning = false
    @State private var clip = ""
    @State private var done: String?
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let error { Text(error).font(.footnote).foregroundStyle(Color.pCoral) }
                if let done { Text(done).font(.footnote).foregroundStyle(Color.pMint) }
                if !loaded && error == nil { ProgressView().frame(maxWidth: .infinity).padding(.top, 30) }
                if loaded { health }
                clipboard
                if !programs.isEmpty { programList }
                if !heavy.isEmpty { heavyList }
                cleanup
            }
            .padding(.horizontal, 14).padding(.bottom, 24)
        }
        .refreshable { await load() }
        .task { await load() }
    }

    // MARK: Блоки

    private var health: some View {
        VStack(alignment: .leading, spacing: 10) {
            title("Состояние")
            ForEach(warns, id: \.self) { w in
                Label(w, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote).foregroundStyle(Color.pAmber)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(12).pGlass(14, tint: .pAmber)
            }
            VStack(spacing: 12) {
                meter("Процессор", "\(cpu)%", cpu)
                meter("Память", "\(ram)% из \(ramGB) ГБ", ram)
                ForEach(drives) { d in meter("Диск \(d.name)", "свободно \(d.free) из \(d.total) ГБ", d.pct) }
                if let gpu { line("Видеокарта", gpu) }
                if let battery { line("Батарея", battery) }
                line("Работает без перезагрузки", upHours >= 48 ? "\(upHours / 24) дн." : "\(upHours) ч")
            }
            .padding(14).pGlass(18)
        }
    }

    private var clipboard: some View {
        VStack(alignment: .leading, spacing: 10) {
            title("Буфер обмена")
            VStack(alignment: .leading, spacing: 10) {
                TextField("Текст для компа", text: $clip, axis: .vertical)
                    .lineLimit(1...5).foregroundStyle(Color.pText)
                    .padding(.horizontal, 12).padding(.vertical, 9).pGlass(12)
                HStack(spacing: 10) {
                    wide("arrow.down.doc", "Взять с компа") { Task { await takeClip() } }
                    wide("arrow.up.doc", "Отправить на комп") { Task { await sendClip() } }
                        .disabled(clip.isEmpty).opacity(clip.isEmpty ? 0.5 : 1)
                }
            }
            .padding(14).pGlass(18)
        }
    }

    private var programList: some View {
        VStack(alignment: .leading, spacing: 6) {
            title("Открытые программы")
            ForEach(programs) { p in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(p.name).font(.subheadline.weight(.semibold)).foregroundStyle(Color.pText).lineLimit(1)
                        Text(p.title).font(.caption).foregroundStyle(Color.pDim).lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    Text(gb(Double(p.mb))).font(.caption.monospacedDigit()).foregroundStyle(Color.pDim).fixedSize()
                    Button { closing = p } label: { Image(systemName: "xmark").font(.caption.weight(.bold)).frame(width: 30, height: 30) }
                        .foregroundStyle(Color.pFog).pGlass(10, interactive: true)
                        .accessibilityLabel("Закрыть \(p.name)")
                        .confirmationDialog("Закрыть «\(p.name)»?", isPresented: Binding(get: { closing?.pid == p.pid }, set: { if !$0 { closing = nil } }), titleVisibility: .visible) {
                            Button("Закрыть", role: .destructive) { Task { await close(p) } }
                        } message: { Text("Если там есть несохранённое, программа спросит на компе.") }
                }
                .padding(.horizontal, 14).padding(.vertical, 9).pGlass(14)
            }
        }
    }

    private var heavyList: some View {
        VStack(alignment: .leading, spacing: 10) {
            title("Кто занимает память")
            VStack(spacing: 8) {
                ForEach(heavy) { h in line(h.name, gb(Double(h.mb))) }
            }
            .padding(14).pGlass(18)
        }
    }

    private var cleanup: some View {
        VStack(alignment: .leading, spacing: 6) {
            title("Уборка")
            if scanning {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Ищу лишнее на компе…").font(.footnote).foregroundStyle(Color.pFog)
                }
                .padding(.vertical, 6)
            } else {
                wide("sparkle.magnifyingglass", scanned ? "Поискать ещё раз" : "Найти лишнее") { Task { await scan() } }
            }
            if scanned && junk.isEmpty && !scanning { Text("Лишнего не нашлось.").font(.footnote).foregroundStyle(Color.pDim) }
            ForEach(junk) { j in
                Button { if picked.contains(j.id) { picked.remove(j.id) } else { picked.insert(j.id) } } label: {
                    HStack(spacing: 10) {
                        Image(systemName: picked.contains(j.id) ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(picked.contains(j.id) ? Color.pMint : Color.pDim)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(j.name).font(.subheadline).foregroundStyle(Color.pText).lineLimit(1).truncationMode(.middle)
                            Text("\(j.cat) · \(j.why)").font(.caption).foregroundStyle(Color.pDim).lineLimit(2)
                        }
                        Spacer(minLength: 6)
                        Text(gb(j.mb)).font(.caption.monospacedDigit()).foregroundStyle(Color.pDim).fixedSize()
                    }
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .pGlass(14)
                }
                .buttonStyle(GlassPress())
            }
            if !junk.isEmpty {
                HStack(spacing: 10) {
                    wide("checklist", picked.count == junk.count ? "Снять все" : "Выбрать все") {
                        picked = picked.count == junk.count ? [] : Set(junk.map(\.id))
                    }
                    wide("trash", "В корзину · \(gb(junk.filter { picked.contains($0.id) }.reduce(0) { $0 + $1.mb }))") { cleaning = true }
                        .disabled(picked.isEmpty).opacity(picked.isEmpty ? 0.5 : 1)
                        .confirmationDialog("Убрать выбранное в Корзину на компе?", isPresented: $cleaning, titleVisibility: .visible) {
                            Button("В корзину", role: .destructive) { Task { await clean() } }
                        } message: { Text("Место освободится, когда очистишь Корзину.") }
                }
                .padding(.top, 4)
            }
        }
    }

    private func title(_ t: String) -> some View {
        Text(t.uppercased()).font(.caption2.weight(.bold).monospaced()).foregroundStyle(Color.pDim).padding(.top, 4)
    }

    private func line(_ name: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(name).font(.subheadline).foregroundStyle(Color.pText).lineLimit(1)
            Spacer(minLength: 8)
            Text(value).font(.caption.monospacedDigit()).foregroundStyle(Color.pDim).multilineTextAlignment(.trailing)
        }
    }

    private func meter(_ name: String, _ value: String, _ pct: Int) -> some View {
        VStack(spacing: 6) {
            line(name, value)
            ProgressView(value: Double(min(max(pct, 0), 100)), total: 100)
                .tint(pct >= 92 ? Color.pCoral : pct >= 80 ? Color.pAmber : Color.pMint)
        }
    }

    private func wide(_ icon: String, _ t: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Label(t, systemImage: icon).font(.subheadline.weight(.semibold)).foregroundStyle(Color.pText)
                .lineLimit(1).minimumScaleFactor(0.75)
                .frame(maxWidth: .infinity).padding(.vertical, 11).padding(.horizontal, 8)
                .pGlass(14, interactive: true)
        }
        .buttonStyle(GlassPress())
    }

    // MARK: Связь с компом

    private func load() async {
        if store.demo { demo(); return }
        do {
            let d = try await store.api.json("/api/pc/info")
            cpu = d["cpu"] as? Int ?? 0
            ram = d["ram"] as? Int ?? 0
            ramGB = d["ram_gb"] as? Int ?? 0
            upHours = d["up_h"] as? Int ?? 0
            warns = d["warns"] as? [String] ?? []
            gpu = (d["gpu"] as? [String: Any]).map { "\($0["temp"] as? Int ?? 0) °C · загрузка \($0["load"] as? Int ?? 0)%" }
            battery = (d["battery"] as? [String: Any]).map { "\($0["pct"] as? Int ?? 0)%" + (($0["plugged"] as? Bool ?? false) ? " · заряжается" : "") }
            drives = ((d["drives"] as? [[String: Any]]) ?? []).map {
                Drive(name: $0["name"] as? String ?? "", free: $0["free"] as? Int ?? 0, total: $0["total"] as? Int ?? 0, pct: $0["pct"] as? Int ?? 0)
            }
            programs = ((d["programs"] as? [[String: Any]]) ?? []).map {
                Program(pid: $0["pid"] as? Int ?? 0, name: $0["name"] as? String ?? "", title: $0["title"] as? String ?? "", mb: $0["mb"] as? Int ?? 0)
            }
            heavy = ((d["heavy"] as? [[String: Any]]) ?? []).map { Heavy(name: $0["name"] as? String ?? "", mb: $0["mb"] as? Int ?? 0) }
            loaded = true
            error = nil
        } catch { show(error) }
    }

    private func show(_ e: Error) {
        done = nil
        error = (e as? APIError)?.message ?? e.localizedDescription
    }

    private func say(_ t: String) {
        error = nil
        done = t
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    private func takeClip() async {
        if store.demo { clip = "Текст с компьютера"; return }
        do {
            let r = try await store.api.post("/api/pc", ["a": "clip_get"]) as SysReply
            let t = r.text ?? ""
            if t.isEmpty { say("На компе в буфере нет текста"); return }
            clip = t
            UIPasteboard.general.string = t
            say("Скопировано на телефон")
        } catch { show(error) }
    }

    private func sendClip() async {
        if store.demo { return }
        do {
            _ = try await store.api.post("/api/pc", ["a": "clip_set", "text": clip]) as SysReply
            say("Теперь это в буфере на компе")
        } catch { show(error) }
    }

    private func close(_ p: Program) async {
        if store.demo { programs.removeAll { $0.pid == p.pid }; return }
        do {
            _ = try await store.api.post("/api/pc", ["a": "close", "pid": p.pid]) as SysReply
            say("Попросил «\(p.name)» закрыться")
            try? await Task.sleep(for: .seconds(2))
            await load()
        } catch { show(error) }
    }

    private func scan() async {
        if store.demo { demoJunk(); return }
        scanning = true
        defer { scanning = false }
        picked = []
        do {
            _ = try await store.api.post("/api/pc", ["a": "scan"]) as SysReply
            for _ in 0..<90 {
                try await Task.sleep(for: .seconds(2))
                let d = try await store.api.json("/api/pc/junk")
                if d["running"] as? Bool == true { continue }
                junk = ((d["items"] as? [[String: Any]]) ?? []).map {
                    Junk(id: $0["id"] as? String ?? "", cat: $0["cat"] as? String ?? "", name: $0["name"] as? String ?? "",
                         why: $0["why"] as? String ?? "", mb: ($0["mb"] as? NSNumber)?.doubleValue ?? 0)
                }
                scanned = true
                error = nil
                return
            }
            error = "Поиск идёт слишком долго, загляни позже"
        } catch { show(error) }
    }

    private func clean() async {
        if store.demo { junk.removeAll { picked.contains($0.id) }; picked = []; return }
        do {
            let r = try await store.api.post("/api/pc", ["a": "clean", "ids": Array(picked)]) as SysReply
            junk.removeAll { picked.contains($0.id) }
            picked = []
            say("В корзине: \(r.moved ?? 0)" + ((r.bad ?? 0) > 0 ? ", не вышло: \(r.bad ?? 0) (файлы заняты)" : ""))
            await scan()
        } catch { show(error) }
    }

    private func demo() {
        cpu = 18; ram = 61; ramGB = 32; upHours = 77
        gpu = "52 °C · загрузка 7%"
        drives = [Drive(name: "C:", free: 214, total: 930, pct: 77), Drive(name: "D:", free: 12, total: 465, pct: 97)]
        warns = ["Диск D:: свободно всего 12 ГБ"]
        programs = [Program(pid: 1, name: "chrome", title: "Почта — входящие", mb: 2140), Program(pid: 2, name: "Code", title: "сайт — index.html", mb: 860),
                    Program(pid: 3, name: "Telegram", title: "Telegram", mb: 310)]
        heavy = [Heavy(name: "chrome.exe", mb: 3900), Heavy(name: "Code.exe", mb: 1200)]
        loaded = true
    }

    private func demoJunk() {
        junk = [Junk(id: "a", cat: "Временные файлы", name: "setup_cache", why: "не менялись 21 дн.", mb: 840),
                Junk(id: "b", cat: "Копии в «Загрузках»", name: "видео (1).mp4", why: "то же самое, что «видео.mp4»", mb: 1320)]
        scanned = true
    }
}
