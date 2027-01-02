#if os(iOS)
import HeronAvatar
import HeronPlaces
import HeronVisit
import QuartzCore
import SwiftUI
import UIKit

/// The office with everyone in it, each at a desk of their own. One finger moves the room, two come closer or turn it.
struct TeamRoomStage: View {
    let now: OfficeNow
    let plan: OfficePlan
    let night: Bool
    let still: Bool
    /// The computer can't be reached, so nobody knows what they do.
    let away: Bool
    /// Whom a panel or a call is about.
    let subject: String?
    /// Something else covers it, so nothing is drawn.
    let covered: Bool
    let weather: String?
    let marks: VisitMarks
    let handle: TeamRoomHandle
    var meter: StageIntervals?
    /// A touch on somebody's name. False when there is none at that point.
    let named: (CGPoint) -> Bool
    let tapped: (String?) -> Void
    let onProp: (OfficePropAction) -> Void

    var body: some View {
        ZStack {
            // The room stands in quiet light of its own hour. What is outside shows in its windows.
            LinearGradient(colors: night ? [Color(hex: 0x1B2230), Color(hex: 0x2A3040)] : [Color(hex: 0xDCE7EE), Color(hex: 0xF3EDE3)], startPoint: .top, endPoint: .bottom)
            Host(stage: self)
        }
        .ignoresSafeArea()
        .ignoresSafeArea(.keyboard)
    }

    private struct Host: UIViewRepresentable {
        let stage: TeamRoomStage

        func makeUIView(context: Context) -> TeamRoomCanvas {
            let view = TeamRoomCanvas(night: stage.night, still: stage.still, plan: stage.plan)
            apply(to: view)
            return view
        }

        func updateUIView(_ view: TeamRoomCanvas, context: Context) { apply(to: view) }

        static func dismantleUIView(_ view: TeamRoomCanvas, coordinator: ()) { view.stop() }

        private func apply(to view: TeamRoomCanvas) {
            stage.handle.canvas = view
            (view.tapped, view.onProp, view.marks, view.meter, view.isCovered) = (stage.tapped, stage.onProp, stage.marks, stage.meter, stage.covered)
            view.named = stage.named
            view.show(stage.now, plan: stage.plan, night: stage.night, still: stage.still, away: stage.away, weather: stage.weather)
            view.select(stage.subject)
            view.cover(top: stage.handle.top, bottom: stage.handle.bottom)
        }
    }
}

/// What the screen around the office tells it between two drawings of its views: how much of it is covered, and a party.
@MainActor
final class TeamRoomHandle {
    fileprivate weak var canvas: TeamRoomCanvas?
    fileprivate var top: CGFloat = 0, bottom: CGFloat = 0

    /// Points from the top edge and from the bottom edge of the screen that bars and panels take.
    func cover(top: CGFloat, bottom: CGFloat) {
        (self.top, self.bottom) = (max(0, top), max(0, bottom))
        canvas?.cover(top: self.top, bottom: self.bottom)
    }

    func cheer(_ id: String) { canvas?.stage.cheer(id) }
    func feed(_ id: String, _ treat: AvatarTreat) { canvas?.stage.feed(id, treat) }
}

/// Moves the office on for each picture while it can be seen, and has it drawn away from the main thread, as the lake is.
final class TeamRoomCanvas: UIView, UIGestureRecognizerDelegate {
    let stage: OfficeStage
    var marks: VisitMarks?
    var meter: StageIntervals?
    var named: (CGPoint) -> Bool = { _ in false }
    var tapped: (String?) -> Void = { _ in }
    var onProp: (OfficePropAction) -> Void = { _ in }
    var isCovered = false
    private var screen: LakeScreen?
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    private var sharpness: CGFloat = 3
    private var shown: OfficeNow?
    private var air: PlaceAtmosphere?
    private var subject: String?

    override class var layerClass: AnyClass { CAMetalLayer.self }

    init(night: Bool, still: Bool, plan: OfficePlan, drawsAtOnce: Bool = false) {
        stage = OfficeStage(night: night, still: still, plan: plan, drawsAtOnce: drawsAtOnce, screen: .phone)
        super.init(frame: .zero)
        backgroundColor = .clear
        isMultipleTouchEnabled = true
        if let layer = layer as? CAMetalLayer {
            screen = LakeScreen(stage.scene, camera: stage.camera, on: layer) { [weak self] in Task { @MainActor in self?.drawCoarser() } }
        }
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tap(_:))))
        let pan = UIPanGestureRecognizer(target: self, action: #selector(pan(_:)))
        pan.maximumNumberOfTouches = 2
        let two: [UIGestureRecognizer] = [pan, UIPinchGestureRecognizer(target: self, action: #selector(pinch(_:))),
                                          UIRotationGestureRecognizer(target: self, action: #selector(twist(_:)))]
        for gesture in two {
            gesture.delegate = self
            addGestureRecognizer(gesture)
        }
        for name in [UIApplication.didEnterBackgroundNotification, UIApplication.willEnterForegroundNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(seen(_:)), name: name, object: nil)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("TeamRoomCanvas is made in code") }

    func show(_ now: OfficeNow, plan: OfficePlan, night: Bool, still: Bool, away: Bool, weather: String?) {
        if stage.still != still { stage.still = still }
        stage.setNight(night)
        if plan != stage.plan { stage.arrange(plan) }
        let next = PlaceAtmosphere.live(weather: weather)
        if next != air {
            air = next
            stage.applyAtmosphere(next)
        }
        if now != shown {
            shown = now
            stage.update(now)
        }
        stage.isAway = away
    }

    func select(_ id: String?) {
        guard id != subject else { return }
        subject = id
        stage.select(id)
    }

    func cover(top: CGFloat, bottom: CGFloat) { stage.cover(top: top, bottom: bottom) }

    override func layoutSubviews() {
        super.layoutSubviews()
        fit()
        stage.resize(bounds.size)
    }

    private func fit() {
        let scale = min(sharpness, traitCollection.displayScale)
        (layer as? CAMetalLayer)?.drawableSize = CGSize(width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
    }

    private func drawCoarser() {
        guard sharpness > 1.5 else { return }
        sharpness = min(sharpness, traitCollection.displayScale) - 0.5
        fit()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { start() } else { stop() }
    }

    @objc private func seen(_ note: Notification) {
        if window != nil, note.name != UIApplication.didEnterBackgroundNotification { start() } else { stop() }
    }

    private func start() {
        guard link == nil else { return }
        last = 0
        let new = CADisplayLink(target: self, selector: #selector(tick(_:)))
        new.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        new.add(to: .main, forMode: .common)
        link = new
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    @objc private func tick(_ link: CADisplayLink) {
        // One whole picture when it is uncovered again, also under Reduce Motion.
        if isCovered { last = 0; return }
        if stage.still, !stage.stale, last != 0 { return }
        guard let screen, !screen.isBusy, bounds.width > 0 else { return }
        let passed = last == 0 ? 1.0 / 60 : link.timestamp - last
        // Everyone at a desk needs only half the pictures. That keeps the phone cool.
        if last != 0, passed < 0.03, !stage.isBusy || ProcessInfo.processInfo.isLowPowerModeEnabled { return }
        last = link.timestamp
        step(Float(max(0, min(0.05, passed))))
        screen.draw(at: link.targetTimestamp, meter: meter)
    }

    /// Moves everyone on and says where the heads are now.
    func step(_ dt: Float) {
        stage.frame(dt)
        guard let marks else { return }
        marks.show(Dictionary(stage.heads().map { ($0.id, VisitMarks.Head(crown: $0.crown, chin: $0.chin, away: $0.away)) }, uniquingKeysWith: { first, _ in first }))
        marks.hear(stage.speech)
    }

    // MARK: Fingers

    func gestureRecognizer(_ one: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        one.view === self && other.view === self
    }

    @objc private func tap(_ touch: UITapGestureRecognizer) {
        let point = touch.location(in: self)
        if named(point) { return }
        if let who = stage.person(at: point) { return tapped(who) }
        // With a panel open, a tap beside it closes the panel and does nothing else.
        if subject == nil, let id = stage.piece(at: point), let piece = stage.room.standing.first(where: { $0.id == id }),
           let action = OfficePropShortcut.action(for: piece.kind) ?? OfficePropShortcut.action(for: id) {
            return onProp(action)
        }
        tapped(nil)
    }

    @objc private func pan(_ drag: UIPanGestureRecognizer) {
        let way = drag.translation(in: self)
        drag.setTranslation(.zero, in: self)
        guard drag.state == .began || drag.state == .changed else { return }
        stage.drag(by: CGSize(width: way.x, height: way.y))
    }

    @objc private func pinch(_ pinch: UIPinchGestureRecognizer) {
        guard pinch.state == .began || pinch.state == .changed else { return }
        stage.zoom(by: Float(pinch.scale))
        pinch.scale = 1
    }

    @objc private func twist(_ twist: UIRotationGestureRecognizer) {
        guard twist.state == .began || twist.state == .changed else { return }
        stage.turn(yaw: -Float(twist.rotation), pitch: 0)
        twist.rotation = 0
    }
}
#endif
