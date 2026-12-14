import SwiftUI

// MARK: - Стекло
// iOS 26: настоящее Liquid Glass (.glassEffect). iOS 17–25: матовый материал с бликом по краю.

extension View {
    /// Стеклянная подложка. `tint` — лёгкий оттенок (цвет состояния чата и т. п.).
    func pGlass(_ radius: CGFloat = 18, tint: Color? = nil, interactive: Bool = false) -> some View {
        modifier(GlassBG(shape: RoundedRectangle(cornerRadius: radius, style: .continuous), tint: tint, interactive: interactive))
    }
    func pGlassCapsule(tint: Color? = nil, interactive: Bool = false) -> some View {
        modifier(GlassBG(shape: Capsule(), tint: tint, interactive: interactive))
    }

    /// 3D-проявление при прокрутке: карточка «наклоняется» у краёв экрана и выпрямляется к центру.
    func pScroll3D() -> some View {
        scrollTransition(.interactive, axis: .vertical) { v, phase in
            v.opacity(1 - abs(phase.value) * 0.3)
        }
    }
}

private struct GlassBG<S: InsettableShape>: ViewModifier {
    let shape: S
    let tint: Color?
    let interactive: Bool

    func body(content inner: Content) -> some View {
        let content = inner.contentShape(shape)     // кнопка нажимается всей плашкой, а не только по тексту
        if #available(iOS 26.0, *) {
            content.glassEffect(Glass.regular.tint(tint?.opacity(0.22)).interactive(interactive), in: shape)
        } else {
            content
                .background { shape.fill(.ultraThinMaterial) }
                .background { if let tint { shape.fill(tint.opacity(0.14)) } }
                .overlay {
                    shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.22), .white.opacity(0.03), .white.opacity(0.08)],
                                                      startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.5)
                }
                .clipShape(shape)
        }
    }
}

/// iOS 26: стекло соседних плиток считается одним проходом.
struct GlassGroup<C: View>: View {
    let content: C
    init(@ViewBuilder _ c: () -> C) { content = c() }
    var body: some View {
        if #available(iOS 26.0, *) { GlassEffectContainer(spacing: 10) { content } } else { content }
    }
}

// MARK: - Фон: медленно плавающие пятна света под стеклом

struct GlassBackdrop: View {
    var animated = true
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var go = false

    var body: some View {
        let dark = scheme == .dark
        let a = dark ? Color(hex: 0x1d6b74) : Color(hex: 0x9fd3d6)    // бирюза
        let b = dark ? Color(hex: 0x24324a) : Color(hex: 0xb4c6f0)    // синий
        let c = dark ? Color(hex: 0x7a5420) : Color(hex: 0xf2d9b3)    // тёплый
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            ZStack {
                (dark ? Color(hex: 0x0c1013) : Color(hex: 0xe8ecf0))
                blob(a, w * 1.1).offset(x: go ? -w * 0.30 : -w * 0.05, y: go ? -h * 0.28 : -h * 0.12)
                blob(b, w * 1.2).offset(x: go ? w * 0.32 : w * 0.10, y: go ? h * 0.05 : h * 0.22)
                blob(c, w * 0.9).offset(x: go ? -w * 0.10 : w * 0.25, y: go ? h * 0.38 : h * 0.30)
            }
            .frame(width: w, height: h)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .onAppear {
            guard animated, !reduce, !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
            withAnimation(.easeInOut(duration: 16).repeatForever(autoreverses: true)) { go = true }
        }
    }

    // Радиальный градиент вместо blur — почти бесплатно для GPU, не лагает.
    private func blob(_ c: Color, _ d: CGFloat) -> some View {
        Circle()
            .fill(RadialGradient(colors: [c.opacity(scheme == .dark ? 0.28 : 0.6), c.opacity(0)], center: .center, startRadius: 0, endRadius: d / 2))
            .frame(width: d, height: d)
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xff) / 255, green: Double((hex >> 8) & 0xff) / 255, blue: Double(hex & 0xff) / 255)
    }
}

// MARK: - Нажатие с 3D-наклоном

struct GlassPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
            .rotation3DEffect(.degrees(configuration.isPressed ? 8 : 0), axis: (x: 1, y: -0.4, z: 0), perspective: 0.6)
            .animation(.spring(response: 0.3, dampingFraction: 0.62), value: configuration.isPressed)
    }
}

// MARK: - Объёмная стеклянная эмблема (пейвол, вход)

struct GlassHero: View {
    var icon = "rectangle.3.group.bubble"
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var spin = false

    var body: some View {
        ZStack {
            // задние слои — дают глубину при повороте
            ForEach(0..<3) { i in
                RoundedRectangle(cornerRadius: 30, style: .continuous)
                    .fill(Color.pBlue.opacity(0.10 + Double(i) * 0.05))
                    .frame(width: 112, height: 112)
                    .offset(x: CGFloat(i - 1) * -6, y: CGFloat(i - 1) * 6)
                    .rotation3DEffect(.degrees(spin ? 18 : -18), axis: (x: 0.3, y: 1, z: 0), perspective: 0.5)
            }
            Image(systemName: icon)
                .font(.system(size: 44, weight: .semibold))
                .foregroundStyle(Color.pText)
                .frame(width: 112, height: 112)
                .pGlass(30, tint: .pBlue)
                .rotation3DEffect(.degrees(spin ? -14 : 14), axis: (x: 0.3, y: 1, z: 0), perspective: 0.5)
                .offset(y: spin ? -6 : 6)
        }
        .frame(height: 150)
        .onAppear {
            guard !reduce else { return }
            withAnimation(.easeInOut(duration: 4.5).repeatForever(autoreverses: true)) { spin = true }
        }
    }
}
