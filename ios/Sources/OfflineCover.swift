import SceneKit
import SwiftUI

/// Нет связи с компом (выключен, пульт перезапускается): экран размыт, по центру объёмный значок.
struct OfflineCover: ViewModifier {
    @Environment(Store.self) private var store
    @State private var hidden = false       // нажали «Читать без связи» — до следующего обрыва не закрываем
    private let preview = CommandLine.arguments.contains("-offline")   // для снимка в сборке

    private var shown: Bool { preview || (store.showOffline && !store.demo && !hidden) }

    func body(content: Content) -> some View {
        content
            .accessibilityHidden(shown)
            .overlay {
                if shown { cover.transition(.opacity) }
            }
            .animation(.easeInOut(duration: 0.35), value: shown)
            .onChange(of: store.showOffline) { _, off in if !off { hidden = false } }
    }

    private var cover: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial).ignoresSafeArea()
            VStack(spacing: 14) {
                Gyro().frame(width: 200, height: 200).accessibilityHidden(true)
                Text("Нет связи с компьютером").font(.title3.weight(.bold)).foregroundStyle(Color.pText)
                Text("Если «Пульт» перезапускается, это займёт несколько секунд. Если нет — проверьте, что компьютер включён и есть интернет.")
                    .font(.subheadline).foregroundStyle(Color.pDim)
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Переподключаюсь").font(.footnote.weight(.semibold)).foregroundStyle(Color.pAmber)
                }
                Button("Читать без связи") { hidden = true }
                    .font(.subheadline.weight(.semibold)).padding(.horizontal, 18).padding(.vertical, 10)
                    .pGlass(14).padding(.top, 8)
            }
            .multilineTextAlignment(.center)
            .padding(32)
        }
        .onAppear { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
        .accessibilityAddTraits(.isModal)
    }
}

/// Три металлических кольца крутятся по разным осям вокруг янтарного шара.
private struct Gyro: UIViewRepresentable {
    func makeUIView(context: Context) -> SCNView {
        let view = SCNView()
        view.backgroundColor = .clear
        view.antialiasingMode = .multisampling4X
        view.isUserInteractionEnabled = false
        view.scene = Self.scene(still: UIAccessibility.isReduceMotionEnabled)
        view.rendersContinuously = !UIAccessibility.isReduceMotionEnabled
        return view
    }

    func updateUIView(_ view: SCNView, context: Context) {}

    private static func scene(still: Bool) -> SCNScene {
        let scene = SCNScene()

        let camera = SCNNode()
        camera.camera = SCNCamera()
        camera.camera?.fieldOfView = 36
        camera.position = SCNVector3(0, 0, 8.4)
        scene.rootNode.addChildNode(camera)

        let sun = SCNNode()
        sun.light = SCNLight()
        sun.light?.type = .directional
        sun.light?.intensity = 1100
        sun.eulerAngles = SCNVector3(-0.7, -0.6, 0)
        scene.rootNode.addChildNode(sun)

        let fill = SCNNode()
        fill.light = SCNLight()
        fill.light?.type = .ambient
        fill.light?.intensity = 420
        scene.rootNode.addChildNode(fill)

        func paint(_ color: UIColor) -> SCNMaterial {
            let m = SCNMaterial()
            m.lightingModel = .blinn
            m.diffuse.contents = color
            m.specular.contents = UIColor.white
            m.shininess = 0.6
            return m
        }

        let blue = UIColor(Color.pBlue)
        let steel = UIColor(white: 0.62, alpha: 1)
        // (радиус, толщина, цвет, ось вращения, секунд на оборот, начальный наклон)
        let rings: [(CGFloat, CGFloat, UIColor, SCNVector3, Double, SCNVector3)] = [
            (2.3, 0.13, blue, SCNVector3(1, 0.3, 0), 3.6, SCNVector3(1.2, 0, 0.3)),
            (1.75, 0.12, steel, SCNVector3(0, 1, 0.3), 2.8, SCNVector3(0.5, 0, -0.6)),
            (1.2, 0.11, blue, SCNVector3(0.5, 0.2, 1), 2.1, SCNVector3(0.2, 0.4, 1.1)),
        ]
        for (radius, pipe, color, axis, time, tilt) in rings {
            let torus = SCNTorus(ringRadius: radius, pipeRadius: pipe)
            torus.ringSegmentCount = 96
            torus.pipeSegmentCount = 32
            torus.materials = [paint(color)]
            let ring = SCNNode(geometry: torus)
            ring.eulerAngles = tilt
            let pivot = SCNNode()
            pivot.addChildNode(ring)
            scene.rootNode.addChildNode(pivot)
            if !still {
                pivot.runAction(.repeatForever(.rotate(by: .pi * 2, around: axis, duration: time)))
            }
        }

        let ball = SCNSphere(radius: 0.55)
        ball.segmentCount = 64
        ball.materials = [paint(UIColor(Color.pAmber))]
        let core = SCNNode(geometry: ball)
        scene.rootNode.addChildNode(core)
        if !still {
            let grow = SCNAction.scale(to: 1.18, duration: 0.8)
            let shrink = SCNAction.scale(to: 0.88, duration: 0.8)
            grow.timingMode = .easeInEaseOut
            shrink.timingMode = .easeInEaseOut
            core.runAction(.repeatForever(.sequence([grow, shrink])))
        }
        return scene
    }
}
