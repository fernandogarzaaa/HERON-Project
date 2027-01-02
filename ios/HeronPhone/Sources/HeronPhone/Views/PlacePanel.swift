#if os(iOS)
import HeronAvatar
import HeronPlaces
import SceneKit
import SwiftUI

/// Choose where everyone lives, by tapping or in words. The place behind the panel changes at once, and stays only when told to.
struct PlacePanel: View {
    let model: PhoneModel
    let show: (HeronPlace) -> Void
    let keep: (HeronPlace) -> Void
    @State private var trial: PlaceTrial
    private var place: HeronPlace { trial.place }

    init(model: PhoneModel, show: @escaping (HeronPlace) -> Void, keep: @escaping (HeronPlace) -> Void) {
        (self.model, self.show, self.keep) = (model, show, keep)
        _trial = State(initialValue: PlaceTrial(model.place))
    }

    private static let hours = [("clock", "My time"), ("dawn", "Dawn"), ("day", "Day"), ("dusk", "Dusk"), ("night", "Night")]
    private static let lands = [("#7fae78", "Green"), ("#e6a5b4", "Pink"), ("#cc7650", "Clay"), ("#8fc1e3", "Sky blue"), ("#f7f5f0", "White"), ("#4b5058", "Dark grey")]
    private static let waters = [("#4f86a6", "Blue"), ("#2f9a93", "Lagoon"), ("#e58fb0", "Pink"), ("#74a552", "Green"), ("#e07a45", "Orange"), ("#3a4656", "Night blue")]

    private func go(_ next: HeronPlace) {
        if trial.go(next) { show(next) }
    }

    private func change(_ edit: (inout HeronPlace) -> Void) {
        var next = place
        edit(&next)
        go(next)
    }

    var body: some View {
        let book = PlaceBook.shared, isLake = place.scene == HeronPlace.lake
        VStack(alignment: .leading, spacing: 14) {
            PanelHead("Where should we live?", book.scenes[place.scene]?.about ?? "")
            DescribeBox(hint: "A pink beach at sunset", label: "Make this place") { words in
                await trial.imagine({ await model.imagine(words, from: $0) }, show: show)
            }
            PanelRow {
                ForEach(PlaceBook.sceneOrder, id: \.self) { id in
                    Tile(name: book.scenes[id]?.name ?? id, isOn: place.scene == id, size: CGSize(width: 104, height: 128)) { go(place.moved(to: id)) } picture: { SceneThumb(scene: id) }
                }
            }
            SideBySide {
                Button("Put back") { go(model.place) }.buttonStyle(WideButton(quiet: true))
                Button("Live here") { keep(place) }.buttonStyle(WideButton())
            }
            .disabled(place == model.place)
            title("Time of day")
            PanelRow(spacing: 8) { ForEach(Self.hours, id: \.0) { id, name in Chip(text: name, isOn: place.hour == id) { change { $0.hour = id } } } }
            title("Things, up to three")
            PanelRow {
                ForEach(PlaceBook.thingOrder, id: \.self) { id in
                    let isOn = place.things.contains(id)
                    Tile(name: book.things[id]?.name ?? id, isOn: isOn, isOff: !isOn && place.things.count >= book.most) { go(place.toggled(id)) } picture: { ThingPicture(thing: id) }
                }
            }
            if !isLake {
                title("In the air")
                PanelRow(spacing: 8) { ForEach(PlaceBook.airOrder, id: \.self) { id in Chip(text: book.airs[id] ?? id, isOn: place.air == id) { change { $0.air = id } } } }
            }
            if isLake, let why = model.today.lakeWhy {
                title("Today's weather")
                Text(why).font(.subheadline).foregroundStyle(Look.ink2).fixedSize(horizontal: false, vertical: true)
            }
            title("Colour of the land")
            dots(\.land, Self.lands)
            title("Colour of the water")
            dots(\.water, Self.waters)
        }
        .onDisappear { trial.life.end() }
    }

    private func title(_ text: String) -> some View { Text(text).font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader).padding(.bottom, -6) }

    private func dots(_ path: WritableKeyPath<HeronPlace, String?>, _ all: [(String, String)]) -> some View {
        let now = place[keyPath: path], known = all.contains { $0.0 == now }
        return PanelRow(spacing: 6) {
            Chip(text: "Its own", isOn: now == nil) { change { $0[keyPath: path] = nil } }.padding(.vertical, 4)
            ForEach(now == nil || known ? all : all + [(now ?? "", "Your own colour")], id: \.0) { hex, name in
                ColorDot(color: PlaceColor(hex).color(), name: name, isOn: now == hex) { change { $0[keyPath: path] = hex } }
            }
        }
    }
}

/// A scene as it is by day, without anyone in it.
private struct SceneThumb: View {
    let scene: String

    var body: some View {
        let place = HeronPlace().moved(to: scene), book = PlaceBook.shared
        Canvas { ctx, size in
            // The picture is made for a tall screen, so its upper part is shown.
            let whole = CGSize(width: size.width, height: size.height * 1.6)
            PlacePainter(place, hour: "day", t: 7, horizon: 0.33).draw(ctx, whole)
            guard let rim = book.rim(place, "day") else { return }
            for (color, w, h) in [(rim, CGFloat(0.86), CGFloat(0.23)), (book.water(place, "day"), CGFloat(0.77), CGFloat(0.19))] {
                ctx.fill(Path(ellipseIn: CGRect(x: size.width * (1 - w) / 2, y: size.height * (0.82 - h / 2), width: size.width * w, height: size.height * h)), with: .color(color.color()))
            }
        }
        .drawingGroup()
        .accessibilityHidden(true)
    }
}

/// A thing by itself. Each picture is drawn once.
private struct ThingPicture: View {
    let thing: String
    @State private var picture: UIImage?

    var body: some View {
        ZStack { if let picture = picture ?? Self.kept[thing] { Image(uiImage: picture).resizable().scaledToFit().padding(6) } }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .task {
                guard Self.kept[thing] == nil else { return }
                // One after the other, so the row can move meanwhile.
                await Task.yield()
                picture = Self.draw(thing)
            }
            .accessibilityHidden(true)
    }

    @MainActor private static var kept: [String: UIImage] = [:]
    @MainActor private static let renderer = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)

    @MainActor
    private static func draw(_ thing: String) -> UIImage? {
        guard let shapes = PlaceBook.shared.things[thing]?.shapes else { return nil }
        let scene = SCNScene(), node = LakeProps.node(shapes, night: false), sun = SCNNode(), eye = SCNNode(), lens = SCNCamera()
        scene.background.contents = UIColor.clear
        scene.rootNode.addChildNode(node)
        let light = SCNLight()
        light.type = .directional
        light.intensity = 700
        sun.light = light
        sun.simdPosition = SIMD3(3, 5, 5)
        sun.simdLook(at: .zero)
        scene.rootNode.addChildNode(sun)
        let (low, high) = node.boundingBox
        let middle = SIMD3<Float>(low.x + high.x, low.y + high.y, low.z + high.z) / 2, wide = high.x - low.x, tall = high.y - low.y
        lens.fieldOfView = 24
        lens.zNear = 0.05
        let far = max(tall, wide) / 2 / tan(12 * .pi / 180) * 1.12 + (high.z - low.z) / 2
        eye.camera = lens
        eye.simdPosition = middle + SIMD3(0.2, 0.16, 0.97) * far
        eye.simdLook(at: middle)
        scene.rootNode.addChildNode(eye)
        (renderer.scene, renderer.pointOfView) = (scene, eye)
        let picture = renderer.snapshot(atTime: 0, with: CGSize(width: 240, height: 240), antialiasingMode: .multisampling4X)
        (renderer.scene, renderer.pointOfView) = (nil, nil)
        kept[thing] = picture
        return picture
    }
}
#endif
