import SwiftUI
import HeronText
import SceneKit

struct CreatorPreview: View {
    let look: AgentLook
    let angle: Double
    let detail: Bool
    let desk: Bool
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.colorScheme) private var scheme
    @State private var stage: AvatarStage?
    @State private var failed: AgentLook?
    @State private var retry = 0

    private var character: AgentLook {
        var value = look
        value.desk = ""
        return value
    }

    var body: some View {
        let target = character
        let dark = scheme == .dark && AvatarStage.studioSet
        ZStack {
            // Shows until the 3D set is ready, in colours close to its own.
            LinearGradient(colors: dark ? [Color(red: 0.09, green: 0.09, blue: 0.10),
                                           Color(red: 0.20, green: 0.17, blue: 0.16)]
                                        : [Color(red: 0.97, green: 0.91, blue: 0.81),
                                           Color(red: 0.69, green: 0.78, blue: 0.77)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            if let stage {
                // The 3D set draws its own shadow.
                if !AvatarStage.studioSet && !detail && stage.look == target {
                    GeometryReader { area in
                        Ellipse().fill(.black.opacity(0.17)).frame(width: 116, height: 13)
                            .blur(radius: 7).position(x: area.size.width / 2, y: area.size.height * 0.92)
                    }
                }
                StudioCanvas(stage: stage, angle: Float(angle * .pi / 180), detail: detail, still: still, dark: dark)
                    .opacity(stage.look == target ? 1 : 0)
                    .accessibilityHidden(true)
            }
            if failed == target {
                Button(words: "Retry 3D preview") { failed = nil; retry += 1 }.buttonStyle(.borderedProminent)
            } else if stage?.look != target {
                ProgressView("Preparing preview").foregroundStyle(dark ? Color.white : Color.black)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if desk {
                DeskPreview(kind: look.desk).id(look.desk)
                    .frame(width: 82, height: 82).clipShape(Circle()).padding(8)
                    .accessibilityLabel("Office desk, \(look.desk)")
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .task(id: Request(look: target, attempt: retry)) {
            guard stage?.look != target else { return }
            failed = nil
            do { try await Task.sleep(for: .milliseconds(65)) } catch { return }
            let model = await CompanionLibrary.made(target, light: false)
            guard !Task.isCancelled else { return }
            guard let model else { failed = target; return }
            let next = AvatarStage(look: target, mood: .idle, framing: .full, light: false, model: model)
            guard next.prepareStudio() else { failed = target; return }
            stage = next
        }
    }

    private struct Request: Equatable {
        let look: AgentLook
        let attempt: Int
    }
}

private struct DeskPreview: View {
    let kind: String
    @State private var scene: SCNScene?

    var body: some View {
        ZStack {
            Color.clear
            if let scene {
                SceneView(scene: scene, options: [.autoenablesDefaultLighting], antialiasingMode: .multisampling4X)
            }
        }
        .onAppear {
            guard scene == nil else { return }
            let next = SCNScene()
            next.background.contents = OfficeColor(0xFDF2DB).platformColor
            let item = OfficeCharacter.trinket(kind, night: false)
            next.rootNode.addChildNode(item)
            let camera = SCNNode()
            let lens = SCNCamera()
            lens.usesOrthographicProjection = true
            lens.orthographicScale = Double(item.boundingSphere.radius) * 2.5
            lens.zNear = 0.01
            camera.camera = lens
            let center = item.boundingSphere.center
            let focus = item.simdConvertPosition(v3(Float(center.x), Float(center.y), Float(center.z)), to: nil)
            camera.simdPosition = focus + v3(0.8, 0.65, 1.4)
            camera.simdLook(at: focus)
            next.rootNode.addChildNode(camera)
            scene = next
        }
    }
}

@MainActor
private struct StudioCanvas {
    let stage: AvatarStage
    let angle: Float
    let detail: Bool
    let still: Bool
    let dark: Bool

    func make() -> FigureCanvas {
        let canvas = FigureCanvas(look: stage.look, mood: .idle, framing: .full, voice: nil, still: still, prepared: stage)
        apply(canvas)
        return canvas
    }

    func apply(_ canvas: FigureCanvas) {
        stage.studioBackdrop(dark: dark)
        canvas.displayStudio(stage, angle: angle, detail: detail, still: still)
    }
}

#if canImport(AppKit)
extension StudioCanvas: NSViewRepresentable {
    func makeNSView(context: Context) -> FigureCanvas { make() }
    func updateNSView(_ view: FigureCanvas, context: Context) { apply(view) }
    static func dismantleNSView(_ view: FigureCanvas, coordinator: ()) { view.stop() }
}
#else
extension StudioCanvas: UIViewRepresentable {
    func makeUIView(context: Context) -> FigureCanvas { make() }
    func updateUIView(_ view: FigureCanvas, context: Context) { apply(view) }
    static func dismantleUIView(_ view: FigureCanvas, coordinator: ()) { view.stop() }
}
#endif
