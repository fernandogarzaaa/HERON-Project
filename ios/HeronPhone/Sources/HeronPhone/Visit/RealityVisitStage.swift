#if os(iOS) && canImport(RealityKit)
import Combine
import HeronAvatar
import HeronPlaces
import Observation
import RealityKit
import simd
import SwiftUI
import UIKit

/// Where the heads of everyone in a visit are on the screen, for the names above them. It changes only while the camera moves.
@MainActor @Observable
final class VisitMarks {
    struct Head: Equatable { var crown: CGPoint, chin: CGPoint }
    fileprivate(set) var heads: [String: Head] = [:]

    func show(_ next: [String: Head]) {
        let moved = next.count != heads.count || next.contains { id, head in
            guard let old = heads[id] else { return true }
            return abs(old.crown.x - head.crown.x) > 0.5 || abs(old.crown.y - head.crown.y) > 0.5
        }
        if moved { heads = next }
    }
}

/// The RealityKit stage for Mobile Office rooms and outdoor floors. The lake keeps its SceneKit world.
struct RealityVisitStage: UIViewRepresentable {
    let visit: VisitPlace
    let wardrobe: StageWardrobe
    let night: Bool
    let still: Bool
    /// The other agents, who stand around the main one.
    var guests: [VisitGuest] = []
    /// Whom the panel is about. Nil is nobody, or all of them.
    var subject: String? = nil
    var marks: VisitMarks? = nil
    var meter: StageIntervals? = nil
    var typing = false
    var sheet = false
    /// A call is on the whole screen: the camera frames the face above the call's card and keys.
    var call = false
    var feedTick = 0
    var treat: VisitTreat?
    var weather: String? = nil
    var speechLevel: () -> Float = { 0 }
    var tapped: () -> Void = {}
    var tappedGuest: (String) -> Void = { _ in }
    var onProp: (OfficePropAction) -> Void = { _ in }

    func makeUIView(context: Context) -> RealityVisitCanvas {
        let canvas = RealityVisitCanvas(
            visit: visit, wardrobe: wardrobe, night: night, still: still, typing: typing,
            sheet: sheet, weather: weather, initialFeed: feedTick, meter: meter, tapped: tapped
        )
        canvas.onProp = onProp
        canvas.speechLevel = speechLevel
        canvas.inCall = call
        canvas.subject = subject
        canvas.marks = marks
        canvas.tappedGuest = tappedGuest
        canvas.seat(guests)
        canvas.snapCamera()
        return canvas
    }

    func updateUIView(_ view: RealityVisitCanvas, context: Context) {
        view.onProp = onProp
        view.speechLevel = speechLevel
        view.measure(with: meter)
        view.show(visit: visit, wardrobe: wardrobe, night: night, still: still, typing: typing, sheet: sheet, weather: weather)
        view.inCall = call
        view.subject = subject
        view.marks = marks
        view.tappedGuest = tappedGuest
        view.seat(guests)
        view.serve(treat: treat, tick: feedTick)
        view.tapped = tapped
    }
}

/// Holds the ARView, the studio lights and the scene that Travel rebuilds.
final class RealityVisitCanvas: UIView {
    private let view = ARView(frame: .zero, cameraMode: .nonAR, automaticallyConfigureSession: false)
    private var visit = VisitPlace.lake
    private var wardrobe = StageWardrobe()
    private var night = false
    private var still = false
    private var typing = false
    private var sheet = false
    var tapped: () -> Void
    var onProp: (OfficePropAction) -> Void = { _ in }
    var speechLevel: () -> Float = { 0 }
    private var air = PlaceAtmosphere.goldenFallback
    private let root = AnchorEntity(world: .zero)
    private var figure = Entity()
    private var camera = Entity()
    private let post = VisitPostProcess()
    private var meter: StageIntervals?
    private let acting = VisitActing()
    private var update: Cancellable?
    private var eye = SIMD3<Float>(0.72, 1.78, 6.45)
    private var aim = SIMD3<Float>(0.12, 0.74, 1.40)
    private var closeUp = false
    /// A full-screen call. The shot changes with it; under Reduce Motion at once.
    var inCall = false { didSet { for mate in mates.values { mate.figure.isEnabled = !inCall } } }
    /// Whom the panel is about.
    var subject: String?
    var marks: VisitMarks?
    var tappedGuest: (String) -> Void = { _ in }

    private struct Mate { let guest: VisitGuest, acting: VisitActing, figure: Entity, top: Float }
    private var guests: [VisitGuest] = []
    private var mates: [String: Mate] = [:]
    private var seats: [String: Int] = [:]
    private var arriving: Task<Void, Never>?
    private var top: Float = 1.3
    private var motes: [ModelEntity] = []
    private var fedTick = 0
    private var props = VisitProps()

    init(
        visit: VisitPlace, wardrobe: StageWardrobe, night: Bool, still: Bool, typing: Bool,
        sheet: Bool, weather: String? = nil, initialFeed: Int = 0, meter: StageIntervals? = nil, tapped: @escaping () -> Void
    ) {
        self.tapped = tapped
        super.init(frame: .zero)
        fedTick = initialFeed
        (self.visit, self.wardrobe, self.night, self.still, self.typing, self.sheet) = (visit, wardrobe, night, still, typing, sheet)
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: leadingAnchor),
            view.trailingAnchor.constraint(equalTo: trailingAnchor),
            view.topAnchor.constraint(equalTo: topAnchor),
            view.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        air = PlaceAtmosphere.live(weather: weather)
        view.scene.addAnchor(root)
        VisitShaders.prepare()
        view.renderCallbacks.prepareWithDevice = { [weak self] device in self?.post.prepare(device) }
        measure(with: meter)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(onTap(_:))))
        rebuild()
        update = view.scene.subscribe(to: SceneEvents.Update.self) { [weak self] event in
            self?.tick(Float(event.deltaTime))
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("RealityVisitCanvas is made in code") }

    func measure(with meter: StageIntervals?) {
        guard self.meter !== meter || view.renderCallbacks.postProcess == nil else { return }
        self.meter = meter
        view.renderCallbacks.postProcess = { [weak self] context in
            guard let self else { return }
            self.post.render(context)
            meter?.frame()
        }
    }

    func show(visit: VisitPlace, wardrobe: StageWardrobe, night: Bool, still: Bool, typing: Bool, sheet: Bool, weather: String? = nil) {
        let next = PlaceAtmosphere.live(weather: weather)
        let sceneChanged = visit != self.visit || night != self.night || next != air
        let motionChanged = still != self.still
        air = next
        let dressed = wardrobe != self.wardrobe
        (self.visit, self.wardrobe, self.night, self.still, self.typing, self.sheet) = (visit, wardrobe, night, still, typing, sheet)
        acting.typing = typing
        acting.reduceMotion(still)
        for mate in mates.values { mate.acting.reduceMotion(still) }
        if sceneChanged {
            rebuild()
        } else if dressed {
            replaceFigure()
        } else if motionChanged {
            updateBreathing()
        }
        if motionChanged, !sceneChanged {
            if still {
                props.clearSparkles()
                for mote in motes { mote.removeFromParent() }
                motes.removeAll()
            } else {
                addMotes()
            }
        }
        if dressed, !still, figure.isEnabled {
            acting.celebrate()
            props.celebrateOutfit(at: figure.position, in: root)
        }
    }

    func serve(treat: VisitTreat?, tick: Int) {
        guard tick > fedTick, let treat else { return }
        fedTick = tick
        props.serve(treat, at: figure.position, in: root, still: still)
        guard !still else { return }
        acting.eatTreat()
        acting.lookCurious()
    }

    /// The other agents come in one after another, so the room itself is there at once.
    func seat(_ next: [VisitGuest]) {
        let next = Array(next.prefix(VisitCrowd.most))
        guard next != guests else { return }
        guests = next
        seats = VisitCrowd.seats(next.map(\.id), kept: seats)
        for (id, mate) in mates {
            guard let guest = next.first(where: { $0.id == id }), guest.wardrobe == mate.guest.wardrobe else {
                mate.figure.removeFromParent()
                mates[id] = nil
                continue
            }
            mate.acting.typing = guest.isBusy
        }
        guard arriving == nil, absent != nil else { return }
        arriving = Task { [weak self] in
            while let guest = self?.absent {
                await VisitActing.prepare(guest.wardrobe)
                await Task.yield()
                // Whoever was sent away meanwhile does not come in.
                guard self?.absent == guest else { continue }
                self?.welcome(guest)
            }
            self?.arriving = nil
        }
    }

    private var absent: VisitGuest? { guests.first { mates[$0.id] == nil } }

    private func welcome(_ guest: VisitGuest) {
        let acting = VisitActing(), figure = acting.makeFigure(guest.wardrobe)
        figure.name = "guest:" + guest.id
        figure.isEnabled = !inCall
        let mate = Mate(guest: guest, acting: acting, figure: figure, top: Self.height(of: figure))
        mates[guest.id] = mate
        stand(mate)
    }

    private func stand(_ mate: Mate) {
        let spots = VisitCrowd.spots(visit.kind)
        guard let seat = seats[mate.guest.id], spots.indices.contains(seat) else { return }
        root.addChild(mate.figure)
        mate.acting.place(mate.figure, at: spots[seat], from: Float(seat + 1) * 1.7)
        mate.acting.typing = guests.first { $0.id == mate.guest.id }?.isBusy ?? false
        mate.acting.reduceMotion(still)
    }

    /// Hat and ears included.
    private static func height(of figure: Entity) -> Float {
        let top = figure.visualBounds(relativeTo: figure).max.y * figure.scale.y
        return top.isFinite ? min(max(top, 0.8), 2) : 1.3
    }

    private var shot: VisitShot {
        guard !guests.isEmpty, !inCall else { return .alone }
        guard sheet, let subject else { return .everyone }
        let spots = VisitCrowd.spots(visit.kind)
        guard let seat = seats[subject], spots.indices.contains(seat) else { return .alone }
        return .guest(spots[seat])
    }

    private func target() -> (eye: SIMD3<Float>, aim: SIMD3<Float>, fov: Float) {
        VisitLighting.camera(visit: visit, typing: typing, sheet: sheet, closeUp: closeUp, call: inCall, crowd: shot)
    }

    private func reportHeads() {
        guard let marks, bounds.width > 0 else { return }
        var heads: [String: VisitMarks.Head] = [:]
        func add(_ id: String, _ figure: Entity, _ top: Float) {
            // Breath and hops leave the name where it is.
            let feet = SIMD3(figure.position.x, 0, figure.position.z)
            guard let crown = view.project(feet + SIMD3(0, top, 0)), let chin = view.project(feet + SIMD3(0, top * 0.55, 0)) else { return }
            heads[id] = .init(crown: crown, chin: chin)
        }
        add("heron", figure, top)
        for (id, mate) in mates { add(id, mate.figure, mate.top) }
        marks.show(heads)
    }

    private func replaceFigure() {
        let previous = figure
        figure = acting.makeFigure(wardrobe)
        if previous.parent != nil {
            figure.isEnabled = previous.isEnabled
            previous.removeFromParent()
        }
        root.addChild(figure)
        top = Self.height(of: figure)
        acting.place(figure, in: visit)
        acting.typing = typing
        acting.reduceMotion(still)
        updateBreathing()
    }

    private func updateBreathing() {
        if still {
            figure.components.remove(BreathingComponent.self)
        } else {
            figure.components.set(BreathingComponent())
        }
    }

    private func rebuild() {
        root.children.removeAll()
        motes.removeAll()
        VisitLighting.present(view, air: air)
        root.addChild(VisitLighting.rig(air))
        switch visit.kind {
        case .lake:
            break
        case .office:
            root.addChild(RealityOffice.interactiveRoom(style: visit.id, night: night || air.isNight))
        case .outdoor:
            if let floor = VisitCatalog.outdoor(visit.id) { root.addChild(RealityOutdoors.floor(floor, night: night || air.isNight)) }
        }
        props = VisitProps(in: root)
        replaceFigure()
        for mate in mates.values { stand(mate) }
        camera = PerspectiveCamera()
        root.addChild(camera)
        addMotes()
        snapCamera()
    }

    func tick(_ deltaTime: Float) {
        let dt = props.advance(deltaTime, still: still)
        if !inCall { for mate in mates.values { mate.acting.tick(dt: dt, voice: 0) } }
        acting.tick(dt: dt, voice: speechLevel())
        let target = target()
        let k = min(1, dt * 4.2)
        let nextEye = still ? target.eye : eye + (target.eye - eye) * k
        let nextAim = still ? target.aim : aim + (target.aim - aim) * k
        if nextEye != eye || nextAim != aim {
            (eye, aim) = (nextEye, nextAim)
            camera.look(at: aim, from: eye, relativeTo: nil)
        }
        if let lens = camera as? PerspectiveCamera, lens.camera.fieldOfViewInDegrees != target.fov {
            let lensNow = lens.camera.fieldOfViewInDegrees, step = (target.fov - lensNow) * k
            lens.camera.fieldOfViewInDegrees = still || abs(target.fov - lensNow) < 0.02 ? target.fov : lensNow + step
        }
        reportHeads()
        let rain = air.particles == .rain
        if !still {
            for (i, mote) in motes.enumerated() {
                if rain {
                    mote.position.y -= dt * (0.55 + Float(i % 5) * 0.08)
                    if mote.position.y < 0.2 { mote.position.y = 2.3 }
                } else {
                    mote.position.y += dt * (0.04 + Float(i % 5) * 0.01)
                    if mote.position.y > 2.4 { mote.position.y = 0.3 }
                }
            }
        }
    }

    func snapCamera() {
        let target = target()
        (eye, aim) = (target.eye, target.aim)
        camera.look(at: aim, from: eye, relativeTo: nil)
        if let lens = camera as? PerspectiveCamera { lens.camera.fieldOfViewInDegrees = target.fov }
    }

    private func addMotes() {
        guard !still, air.particles != .none else { return }
        let rain = air.particles == .rain
        for i in 0..<(rain ? 28 : 18) {
            let mote = ModelEntity(
                mesh: rain ? .generateBox(size: SIMD3(0.006, 0.05, 0.006)) : VisitParticles.mote,
                materials: [UnlitMaterial(color: rain ? UIColor(red: 0.72, green: 0.80, blue: 0.90, alpha: 0.7) : UIColor(red: 1, green: 0.9, blue: 0.55, alpha: 0.55))]
            )
            mote.position = SIMD3(Float(i % 6) * 0.35 - 0.8, 0.4 + Float(i) * 0.08, 1.2 + Float(i % 4) * 0.2)
            mote.name = rain ? "rain" : "mote"
            root.addChild(mote)
            motes.append(mote)
        }
    }

    @objc private func onTap(_ gesture: UITapGestureRecognizer) {
        let point = gesture.location(in: view)
        let nx = Float(point.x / max(view.bounds.width, 1) * 2 - 1)
        let ny = Float(1 - point.y / max(view.bounds.height, 1) * 2)
        acting.lookToward(SIMD2(nx, ny))
        let hit = view.entity(at: point)
        if let mate = mates.values.first(where: { $0.acting.isFigure(hit) }) {
            closeUp = false
            tappedGuest(mate.guest.id)
            return
        }
        if visit.kind == .office, let action = RealityOffice.propAction(in: view.scene, along: view.ray(through: point)) {
            onProp(action)
            return
        }
        if acting.isFigure(hit) {
            closeUp.toggle()
            if !still { acting.celebrate() }
        } else {
            closeUp = false
        }
        tapped()
    }
}

/// A small idle breath so the figure is not frozen. Reduce Motion leaves it still.
struct BreathingComponent: Component {}
#endif
