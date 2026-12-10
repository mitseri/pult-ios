import SwiftUI
import UIKit

// MARK: - Экран компа: кадры, мышь пальцем, клавиатура

@MainActor @Observable
final class ScreenModel {
    var image: UIImage?
    var control = false
    var error: String?
    var monitor = 1
    var monitors = 1
    var rightNext = false
    var full = false            // открыт экран на весь телефон
    @ObservationIgnored var store: Store?
    @ObservationIgnored private var queue: [(path: String, body: [String: Any])] = []
    @ObservationIgnored private var pumping = false

    /// Кадры по одному, пока вид открыт. Рисует только тот вид, что сейчас на переднем плане.
    func loop(full mine: Bool) async {
        guard let store else { return }
        if store.demo { image = Demo.desktop; control = CommandLine.arguments.contains("-ctrl"); return }
        if !mine, let s = try? await store.api.json("/api/screens") {
            monitors = max(1, (s["items"] as? [Any])?.count ?? 1)
            control = ((s["ctrl"] as? [String: Any])?["on"] as? Bool) ?? false
        }
        while !Task.isCancelled {
            if full != mine { try? await Task.sleep(for: .milliseconds(300)); continue }
            let asked = monitor
            do {
                let d = try await store.api.data("/api/screen?m=\(asked)&w=\(mine ? 1920 : 1400)&q=\(control ? 60 : 50)")
                let img = await Task.detached(priority: .userInitiated) { UIImage(data: d)?.preparingForDisplay() }.value
                if let img, asked == monitor { image = img; error = nil }
            } catch {
                if !Task.isCancelled { self.error = (error as? APIError)?.message ?? "Экран не пришёл" }
            }
            try? await Task.sleep(for: .milliseconds(control ? (mine ? 200 : 450) : (mine ? 700 : 1200)))
        }
    }

    func setControl(_ on: Bool) async {
        guard let store else { return }
        do {
            _ = try await store.api.post("/api/screen/ctrl", ["on": on]) as PCOK
            control = on
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    func nextMonitor() {
        monitor = monitor % monitors + 1
        image = nil
    }

    func mouse(_ a: String, _ p: CGPoint, button: String = "left") {
        send("/api/screen/mouse", ["a": a, "x": Double(p.x), "y": Double(p.y), "b": button, "m": monitor])
    }

    func wheel(_ p: CGPoint, dx: Int, dy: Int) {
        send("/api/screen/mouse", ["a": "wheel", "x": Double(p.x), "y": Double(p.y), "dx": dx, "dy": dy, "m": monitor])
    }

    func key(_ vk: Int, _ mods: [String] = []) {
        send("/api/screen/key", ["vk": vk, "mods": mods])
    }

    func type(_ text: String) {
        guard !text.isEmpty else { return }
        if store?.demo == true { store?.askPC = true; return }
        send("/api/screen/text", ["text": text])
    }

    /// Команды уходят строго по очереди; движения и прокрутка склеиваются, пока прошлое не ушло.
    private func send(_ path: String, _ body: [String: Any]) {
        var body = body
        if let a = body["a"] as? String, let last = queue.last, last.path == path, last.body["a"] as? String == a {
            if a == "move" { queue.removeLast() }
            if a == "wheel" {
                body["dx"] = (body["dx"] as? Int ?? 0) + (last.body["dx"] as? Int ?? 0)
                body["dy"] = (body["dy"] as? Int ?? 0) + (last.body["dy"] as? Int ?? 0)
                queue.removeLast()
            }
        }
        queue.append((path: path, body: body))
        guard !pumping else { return }
        pumping = true
        Task {
            while !queue.isEmpty {
                let c = queue.removeFirst()
                await post(c.path, c.body)
            }
            pumping = false
        }
    }

    private func post(_ path: String, _ body: [String: Any]) async {
        guard let store, !store.demo else { return }
        do { _ = try await store.api.post(path, body) as PCOK; error = nil }
        catch {
            queue.removeAll()
            let m = (error as? APIError)?.message ?? error.localizedDescription
            if m.contains("Управление") { control = false; self.error = "Управление выключилось само — включи снова." }
            else { self.error = m }
        }
    }
}

struct ScreenPane: View {
    @Environment(Store.self) private var store
    @State private var model = ScreenModel()

    var body: some View {
        VStack(spacing: 10) {
            ZStack {
                Color.black.opacity(0.55)
                ScreenSurface(model: model)
            }
            .aspectRatio(16 / 9, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(model.control ? Color.pMint.opacity(0.7) : Color.white.opacity(0.1), lineWidth: model.control ? 1.5 : 1))
            .overlay(alignment: .bottomTrailing) {
                Button { model.full = true } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right").font(.subheadline.weight(.bold))
                        .foregroundStyle(Color.pText).frame(width: 40, height: 40).pGlass(12, interactive: true)
                }
                .padding(8)
                .accessibilityLabel("На весь экран")
            }
            .padding(.horizontal, 14)

            HStack(spacing: 10) {
                Toggle(isOn: Binding(get: { model.control }, set: { v in Task { await model.setControl(v) } })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Управлять").font(.subheadline.weight(.semibold)).foregroundStyle(Color.pText)
                        Text(model.control ? "Тап — клик, удержать — правый, вести — тянуть" : "Смотреть · два пальца — зум").font(.caption).foregroundStyle(Color.pDim).lineLimit(1).minimumScaleFactor(0.8)
                    }
                }
                .tint(Color.pMint)
                if model.monitors > 1 {
                    Button { model.nextMonitor() } label: {
                        Label("\(model.monitor)", systemImage: "display.2").font(.subheadline.weight(.semibold))
                    }
                    .buttonStyle(.bordered).tint(Color.pFog)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .pGlass(16)
            .padding(.horizontal, 14)

            if model.control {
                ScreenKeys(model: model)
                    .padding(.horizontal, 14)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if let error = model.error { Text(error).font(.footnote).foregroundStyle(Color.pCoral).padding(.horizontal, 14).lineLimit(2) }
            Spacer(minLength: 0)
        }
        .animation(.snappy, value: model.control)
        .task { model.store = store; await model.loop(full: false) }
        .fullScreenCover(isPresented: $model.full) { ScreenFull(model: model) }
        .onDisappear { if model.control && !model.full { Task { await model.setControl(false) } } }
    }
}

/// Текст и клавиши, которых нет на телефоне.
private struct ScreenKeys: View {
    let model: ScreenModel
    @State var text = ""

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                TextField("Напечатать на компе", text: $text)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .submitLabel(.send).onSubmit { send() }
                    .padding(.horizontal, 12).padding(.vertical, 9)
                    .pGlassCapsule()
                Button { send() } label: { Image(systemName: "arrow.up").font(.body.weight(.bold)).frame(width: 30, height: 30) }
                    .buttonStyle(.borderedProminent).tint(Color.pBlue).clipShape(Circle())
                    .disabled(text.isEmpty)
                    .accessibilityLabel("Напечатать")
            }
            HStack(spacing: 8) {
                key("Enter", 13); key("Esc", 27)
                Button { model.key(8) } label: { Image(systemName: "delete.left") }
                    .buttonStyle(KeyStyle()).accessibilityLabel("Стереть")
                Button { model.rightNext.toggle() } label: { Text("ПКМ").foregroundStyle(model.rightNext ? Color.pMint : Color.pText) }
                    .buttonStyle(KeyStyle())
                    .accessibilityLabel(model.rightNext ? "Правый клик включён" : "Следующий клик — правый")
                Button { model.wheel(CGPoint(x: 0.5, y: 0.5), dx: 0, dy: -360) } label: { Image(systemName: "chevron.up") }
                    .buttonStyle(KeyStyle()).accessibilityLabel("Прокрутить вверх")
                Button { model.wheel(CGPoint(x: 0.5, y: 0.5), dx: 0, dy: 360) } label: { Image(systemName: "chevron.down") }
                    .buttonStyle(KeyStyle()).accessibilityLabel("Прокрутить вниз")
            }
            HStack(spacing: 8) {
                key("Tab", 9); key("Win", 91)
                key("Копир.", 67, ["ctrl"]); key("Встав.", 86, ["ctrl"]); key("Alt+Tab", 9, ["alt"])
            }
        }
    }

    private func key(_ t: String, _ vk: Int, _ mods: [String] = []) -> some View {
        Button { model.key(vk, mods) } label: { Text(t).lineLimit(1).minimumScaleFactor(0.7) }.buttonStyle(KeyStyle())
    }

    private func send() {
        let t = text
        text = ""
        model.type(t)
    }
}

/// Экран на весь телефон: картинка лежит по длинной стороне; с клавиатурой — обычное положение.
private struct ScreenFull: View {
    let model: ScreenModel
    @State var keys = false
    @State var bar = true
    @State var flipped = false

    var body: some View {
        GeometryReader { g in
            let turned = !keys && ((g.size.height > g.size.width) != flipped)
            VStack(spacing: 8) {
                ZStack(alignment: .topTrailing) {
                    ScreenSurface(model: model)
                    HStack(spacing: 8) {
                        if bar {
                            tool(model.control ? "cursorarrow.click.2" : "cursorarrow", "Управление", on: model.control) { Task { await model.setControl(!model.control) } }
                            if model.control {
                                tool("contextualmenu.and.cursorarrow", "Следующий клик — правый", on: model.rightNext) { model.rightNext.toggle() }
                                tool("keyboard", "Клавиатура", on: keys) { keys.toggle() }
                            }
                            if model.monitors > 1 { tool("display.2", "Другой монитор") { model.nextMonitor() } }
                            tool("rotate.right", "Повернуть") { flipped.toggle() }
                            tool("xmark", "Закрыть") { model.full = false }
                        }
                        tool(bar ? "chevron.right" : "line.3.horizontal", "Кнопки") { bar.toggle() }
                    }
                    .padding(8)
                }
                if keys && model.control { ScreenKeys(model: model).padding(.horizontal, 10).padding(.bottom, 6) }
                if let error = model.error { Text(error).font(.footnote).foregroundStyle(Color.pCoral).lineLimit(2) }
            }
            .frame(width: turned ? g.size.height : g.size.width, height: turned ? g.size.width : g.size.height)
            .rotationEffect(.degrees(turned ? 90 : 0))
            .position(x: g.size.width / 2, y: g.size.height / 2)
        }
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .task { await model.loop(full: true) }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
    }

    private func tool(_ icon: String, _ label: String, on: Bool = false, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Image(systemName: icon).font(.body.weight(.semibold))
                .foregroundStyle(on ? Color.pMint : Color.pText)
                .frame(width: 44, height: 44).pGlass(12, interactive: true)
        }
        .accessibilityLabel(label)
    }
}

/// Картинка с жестами: тап — клик, удержать — правый клик, вести пальцем — тянуть мышью,
/// два пальца — прокрутка (или сдвиг увеличенной картинки), щипок — зум.
private struct ScreenSurface: View {
    let model: ScreenModel
    @State var zoom: CGFloat = 1
    @State var pan: CGSize = .zero
    @State var pinched: CGFloat = 1
    @State var flash: CGPoint?
    @State var dragAt: CGPoint?
    @State var hold: Task<Void, Never>?
    @State var lastTap: (at: Date, screen: CGPoint, image: CGPoint)?

    var body: some View {
        GeometryReader { g in
            let box = g.size
            let fit = fitSize(model.image?.size ?? .zero, in: box)
            ZStack {
                if let image = model.image {
                    Image(uiImage: image).resizable().interpolation(zoom > 1 ? .high : .medium)
                        .frame(width: fit.width, height: fit.height)
                        .scaleEffect(zoom)
                        .offset(pan)
                } else {
                    ProgressView().tint(Color.pFog)
                }
            }
            .frame(width: box.width, height: box.height)
            .clipped()
            .overlay {
                TouchPad(
                    onTap: { p in tap(p, box, fit) },
                    onLong: { p in long(p, box, fit) },
                    onDrag: { state, p, d in drag(state, p, d, box, fit) },
                    onTwo: { p, d in two(p, d, box, fit) },
                    onPinch: { state, k in pinch(state, k, fit) })
            }
            .overlay(alignment: .topLeading) {
                if let f = flash {
                    Circle().stroke(Color.pMint, lineWidth: 2).frame(width: 26, height: 26)
                        .position(f).allowsHitTesting(false)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if zoom > 1 {
                    Button { withAnimation(.snappy) { zoom = 1; pan = .zero } } label: {
                        Text("\(String(format: "%.1f", zoom))×").font(.caption.weight(.bold).monospacedDigit())
                            .foregroundStyle(Color.pText).padding(.horizontal, 10).frame(minHeight: 32)
                            .pGlassCapsule()
                    }
                    .padding(8)
                    .accessibilityLabel("Сбросить увеличение")
                }
            }
        }
        .onChange(of: model.monitor) { _, _ in zoom = 1; pan = .zero }
        .onDisappear { drop() }
    }

    private func fitSize(_ s: CGSize, in box: CGSize) -> CGSize {
        guard s.width > 0, s.height > 0 else { return .zero }
        let k = min(box.width / s.width, box.height / s.height)
        return CGSize(width: s.width * k, height: s.height * k)
    }

    /// Точка касания -> доли картинки (0…1).
    private func spot(_ p: CGPoint, _ box: CGSize, _ fit: CGSize) -> CGPoint {
        let w = max(1, fit.width * zoom), h = max(1, fit.height * zoom)
        return CGPoint(x: (p.x - box.width / 2 - pan.width) / w + 0.5, y: (p.y - box.height / 2 - pan.height) / h + 0.5)
    }

    private func inside(_ p: CGPoint) -> Bool { p.x >= 0 && p.x <= 1 && p.y >= 0 && p.y <= 1 }
    private func clamp(_ p: CGPoint) -> CGPoint { CGPoint(x: min(1, max(0, p.x)), y: min(1, max(0, p.y))) }

    private func mark(_ p: CGPoint) {
        flash = p
        Task {
            try? await Task.sleep(for: .milliseconds(350))
            if flash == p { flash = nil }
        }
    }

    private func tap(_ p: CGPoint, _ box: CGSize, _ fit: CGSize) {
        guard model.control, model.image != nil else { return }
        var at = spot(p, box, fit)
        guard inside(at) else { return }
        // Второе касание рядом и быстро — в ту же точку, тогда Windows увидит двойной щелчок.
        if let l = lastTap, Date().timeIntervalSince(l.at) < 0.45, hypot(p.x - l.screen.x, p.y - l.screen.y) < 30 {
            at = l.image
            lastTap = nil
        } else {
            lastTap = (at: Date(), screen: p, image: at)
        }
        model.mouse("click", at, button: model.rightNext ? "right" : "left")
        model.rightNext = false
        mark(p)
    }

    private func long(_ p: CGPoint, _ box: CGSize, _ fit: CGSize) {
        guard model.control, model.image != nil else { return }
        let at = spot(p, box, fit)
        guard inside(at) else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        model.mouse("click", at, button: "right")
        mark(p)
    }

    private func drag(_ state: UIGestureRecognizer.State, _ p: CGPoint, _ d: CGPoint, _ box: CGSize, _ fit: CGSize) {
        guard model.control, model.image != nil else { move(d, fit); return }
        switch state {
        case .began:
            let start = spot(CGPoint(x: p.x - d.x, y: p.y - d.y), box, fit)
            guard inside(start) else { return }
            model.mouse("down", start)
            dragAt = clamp(spot(p, box, fit))
            model.mouse("move", clamp(spot(p, box, fit)))
            hold?.cancel()
            hold = Task {
                // палец стоит на месте — напоминаем о себе, иначе комп сам отпустит кнопку
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    if !Task.isCancelled, let at = dragAt { model.mouse("move", at) }
                }
            }
        case .changed:
            guard dragAt != nil else { return }
            let at = clamp(spot(p, box, fit))
            dragAt = at
            model.mouse("move", at)
        default:
            drop()
        }
    }

    private func drop() {
        hold?.cancel()
        hold = nil
        if let at = dragAt { model.mouse("up", at) }
        dragAt = nil
    }

    private func two(_ p: CGPoint, _ d: CGPoint, _ box: CGSize, _ fit: CGSize) {
        if zoom > 1.01 || !model.control { move(d, fit); return }
        if abs(pinched - 1) > 0.1 { return }
        let at = spot(p, box, fit)
        if inside(at) { model.wheel(at, dx: Int((-d.x * 3).rounded()), dy: Int((-d.y * 3).rounded())) }
    }

    private func pinch(_ state: UIGestureRecognizer.State, _ k: CGFloat, _ fit: CGSize) {
        if state == .began { pinched = 1 }
        if state == .ended || state == .cancelled || state == .failed {
            pinched = 1
            if zoom < 1.05 { zoom = 1; pan = .zero }
            return
        }
        pinched *= k
        // мелкое «дыхание» пальцев при прокрутке зумом не считаем
        guard zoom > 1.01 || abs(pinched - 1) > 0.1 else { return }
        let next = min(6, max(1, zoom * k))
        let ratio = next / zoom
        zoom = next
        pan = CGSize(width: pan.width * ratio, height: pan.height * ratio)
        move(.zero, fit)
    }

    private func move(_ d: CGPoint, _ fit: CGSize) {
        let mx = fit.width * (zoom - 1) / 2, my = fit.height * (zoom - 1) / 2
        pan = CGSize(width: min(mx, max(-mx, pan.width + d.x)), height: min(my, max(-my, pan.height + d.y)))
    }
}

/// Жесты через UIKit: SwiftUI не различает, сколькими пальцами ведут.
private struct TouchPad: UIViewRepresentable {
    var onTap: (CGPoint) -> Void
    var onLong: (CGPoint) -> Void
    var onDrag: (UIGestureRecognizer.State, CGPoint, CGPoint) -> Void
    var onTwo: (CGPoint, CGPoint) -> Void
    var onPinch: (UIGestureRecognizer.State, CGFloat) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        v.backgroundColor = .clear
        v.isMultipleTouchEnabled = true
        let c = context.coordinator
        let tap = UITapGestureRecognizer(target: c, action: #selector(Coordinator.tap(_:)))
        let long = UILongPressGestureRecognizer(target: c, action: #selector(Coordinator.long(_:)))
        long.minimumPressDuration = 0.45
        let one = UIPanGestureRecognizer(target: c, action: #selector(Coordinator.one(_:)))
        one.maximumNumberOfTouches = 1
        let two = UIPanGestureRecognizer(target: c, action: #selector(Coordinator.two(_:)))
        two.minimumNumberOfTouches = 2
        two.maximumNumberOfTouches = 2
        let pinch = UIPinchGestureRecognizer(target: c, action: #selector(Coordinator.pinch(_:)))
        for g in [tap, long, one, two, pinch] as [UIGestureRecognizer] {
            g.delegate = c
            v.addGestureRecognizer(g)
        }
        return v
    }

    func updateUIView(_ v: UIView, context: Context) { context.coordinator.pad = self }

    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var pad: TouchPad
        init(_ pad: TouchPad) { self.pad = pad }

        @objc func tap(_ g: UITapGestureRecognizer) { pad.onTap(g.location(in: g.view)) }

        @objc func long(_ g: UILongPressGestureRecognizer) {
            if g.state == .began { pad.onLong(g.location(in: g.view)) }
        }

        @objc func one(_ g: UIPanGestureRecognizer) {
            let d = g.translation(in: g.view)
            g.setTranslation(.zero, in: g.view)
            pad.onDrag(g.state, g.location(in: g.view), d)
        }

        @objc func two(_ g: UIPanGestureRecognizer) {
            let d = g.translation(in: g.view)
            g.setTranslation(.zero, in: g.view)
            if g.state == .changed { pad.onTwo(g.location(in: g.view), d) }
        }

        @objc func pinch(_ g: UIPinchGestureRecognizer) {
            let k = g.scale
            g.scale = 1
            pad.onPinch(g.state, k)
        }

        /// Щипок и два пальца работают вместе, остальное — по одному.
        func gestureRecognizer(_ a: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith b: UIGestureRecognizer) -> Bool {
            func isTwo(_ g: UIGestureRecognizer) -> Bool { (g as? UIPanGestureRecognizer)?.minimumNumberOfTouches == 2 }
            return (a is UIPinchGestureRecognizer && isTwo(b)) || (b is UIPinchGestureRecognizer && isTwo(a))
        }
    }
}

private struct KeyStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.footnote.weight(.semibold).monospaced())
            .foregroundStyle(Color.pText)
            .frame(maxWidth: .infinity, minHeight: 44)
            .pGlass(12, interactive: true)
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}
