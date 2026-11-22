import SwiftUI
import SceneKit
import simd

struct InteractiveDrive: View {
    @ViewState private var orientation = DriveScene.front
    @ViewState private var lastDrag: CGSize = .zero
    @FocusState private var focused: Bool

    var body: some View {
        ZStack {
            Ellipse().fill(RadialGradient(colors: [.black.opacity(0.14), .clear], center: .center,
                                          startRadius: 0, endRadius: 62))
                .frame(width: 128, height: 10).offset(y: 65)
            DriveScene(orientation: orientation).allowsHitTesting(false)
            Color.clear.contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 2).onChanged { drag in
                    focused = true
                    rotate(Float(drag.translation.width - lastDrag.width) * 0.018,
                           Float(drag.translation.height - lastDrag.height) * 0.018)
                    lastDrag = drag.translation
                }.onEnded { _ in lastDrag = .zero })
                .onTapGesture(count: 2) { orientation = DriveScene.front }
        }
        .frame(width: 180, height: 148)
        .focusable().focused($focused)
        .focusEffectDisabled()
        .onKeyPress(.leftArrow) { rotate(-0.22, 0); return .handled }
        .onKeyPress(.rightArrow) { rotate(0.22, 0); return .handled }
        .onKeyPress(.upArrow) { rotate(0, -0.22); return .handled }
        .onKeyPress(.downArrow) { rotate(0, 0.22); return .handled }
        .onKeyPress(.return) { orientation = DriveScene.front; return .handled }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("可旋转的橙色硬盘")
        .accessibilityHint("使用方向键旋转，按回车键复位。")
        .accessibilityAdjustableAction { rotate($0 == .increment ? 0.3 : -0.3, 0) }
        .accessibilityAction(named: "复位") { orientation = DriveScene.front }
    }

    private func rotate(_ horizontal: Float, _ vertical: Float) {
        let yaw = simd_quatf(angle: horizontal, axis: [0, 1, 0])
        let pitch = simd_quatf(angle: vertical, axis: [1, 0, 0])
        orientation = simd_normalize(yaw * pitch * orientation)
    }
}

struct DriveScene: NSViewRepresentable {
    static let front = simd_quatf(angle: -0.13, axis: [0, 1, 0]) * simd_quatf(angle: 0.065, axis: [1, 0, 0])
    let orientation: simd_quatf

    func makeNSView(context: Context) -> SCNView {
        Self.makeView(orientation: orientation)
    }

    static func makeView(orientation: simd_quatf) -> SCNView {
        let view = SCNView(frame: .zero)
        view.focusRingType = .none
        view.scene = SCNScene()
        view.backgroundColor = .clear
        view.scene?.background.contents = NSColor.clear
        view.antialiasingMode = .multisampling4X
        view.rendersContinuously = false
        view.isPlaying = false
        guard let root = view.scene?.rootNode else { return view }
        let model = SCNNode()
        model.name = "drive"
        root.addChildNode(model)
        func material(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, gloss: CGFloat) -> SCNMaterial {
            let value = SCNMaterial()
            value.lightingModel = .blinn
            value.diffuse.contents = NSColor(srgbRed: red, green: green, blue: blue, alpha: 1)
            value.specular.contents = NSColor(white: gloss, alpha: 1)
            value.shininess = 0.45
            return value
        }
        let gold = material(1, 0.65, 0.018, gloss: 0.22)
        let silver = material(0.78, 0.79, 0.80, gloss: 0.38)
        let ink = material(0.84, 0.40, 0.012, gloss: 0.04)
        let graphite = material(0.17, 0.17, 0.18, gloss: 0.14)
        let white = material(1, 1, 0.98, gloss: 0.25)
        white.emission.contents = NSColor(white: 0.46, alpha: 1)
        func part(_ width: CGFloat, _ height: CGFloat, _ depth: CGFloat, _ radius: CGFloat,
                  at position: SCNVector3, surface: SCNMaterial) {
            let box = SCNBox(width: width, height: height, length: depth, chamferRadius: radius)
            box.chamferSegmentCount = 8
            box.materials = [surface]
            let node = SCNNode(geometry: box)
            node.position = position
            model.addChildNode(node)
        }
        part(1.68, 1.99, 0.38, 0.113, at: SCNVector3(0, 0.045, 0), surface: gold)
        part(1.686, 0.24, 0.394, 0.11, at: SCNVector3(0, -0.912, 0), surface: silver)
        part(0.152, 0.132, 0.032, 0.015, at: SCNVector3(0, 0.54, 0.18), surface: ink)
        part(0.274, 0.409, 0.048, 0.024, at: SCNVector3(0, 0.248, 0.174), surface: ink)
        part(0.068, 0.33, 0.031, 0.014, at: SCNVector3(0, -0.112, 0.181), surface: ink)
        let lamp = SCNNode(geometry: SCNSphere(radius: 0.043))
        lamp.geometry?.materials = [white]
        lamp.position = SCNVector3(0.64, -0.914, 0.192)
        lamp.scale = SCNVector3(1, 1, 0.30)
        model.addChildNode(lamp)
        part(0.38, 0.028, 0.115, 0.014, at: SCNVector3(0, -1.024, 0), surface: graphite)
        for side in [-0.60, 0.60] {
            part(0.14, 0.70, 0.056, 0.028, at: SCNVector3(side, -0.02, -0.181), surface: ink)
        }
        model.simdOrientation = orientation
        let camera = SCNNode()
        camera.camera = SCNCamera()
        camera.camera?.usesOrthographicProjection = true
        camera.camera?.orthographicScale = 1.28
        camera.position = SCNVector3(0, 0, 6)
        root.addChildNode(camera)
        view.pointOfView = camera
        func lampNode(_ type: SCNLight.LightType, _ intensity: CGFloat, from point: SCNVector3) {
            let node = SCNNode()
            node.light = SCNLight()
            node.light?.type = type
            node.light?.intensity = intensity
            node.position = point
            node.look(at: SCNVector3Zero)
            root.addChildNode(node)
        }
        lampNode(.ambient, 430, from: SCNVector3(0, 1, 2))
        lampNode(.directional, 780, from: SCNVector3(-3, 5, 6))
        lampNode(.directional, 280, from: SCNVector3(3, 1, -3))
        return view
    }

    func updateNSView(_ view: SCNView, context: Context) {
        guard let model = view.scene?.rootNode.childNode(withName: "drive", recursively: false),
              simd_length_squared(model.simdOrientation.vector - orientation.vector) > 0.00000001 else { return }
        model.simdOrientation = orientation
        view.needsDisplay = true
    }
}
