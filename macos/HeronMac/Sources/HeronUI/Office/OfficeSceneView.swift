import SwiftUI
import HeronText
import SceneKit
import HeronAvatar
import HeronCore
import HeronPlaces
import HeronVisit

private func v3(_ x: Float, _ y: Float, _ z: Float) -> SIMD3<Float> { SIMD3<Float>(x, y, z) }

/// The office on the page. Drag to look round, scroll or pinch to come closer, click an agent to choose it.
struct OfficeSceneView: NSViewRepresentable {
    let now: OfficeNow
    let picked: String?
    /// How much of the width the open card covers, in points.
    let cardWidth: CGFloat
    /// The room as its owner arranged it. nil is the first room.
    var plan: OfficePlan?
    /// Set while the owner changes the room: then a click chooses a piece of furniture, and a drag moves it.
    var hands: OfficeHands?
    var weather: String? = nil
    var feedTick = 0
    var treat: AvatarTreat?
    let onPick: (String?) -> Void
    var onProp: (OfficePropAction) -> Void = { _ in }
    @Environment(\.heronTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.heronSnapshotMode) private var snapshotMode
    @Environment(\.scenesRest) private var rests

    func makeNSView(context: Context) -> OfficeCanvas {
        let view = OfficeCanvas(night: theme.isDark, still: reduceMotion, plan: plan, drawsAtOnce: snapshotMode)
        view.fedTick = feedTick
        apply(to: view)
        return view
    }

    func updateNSView(_ view: OfficeCanvas, context: Context) {
        apply(to: view)
        view.serve(treat, tick: feedTick)
    }

    static func dismantleNSView(_ view: OfficeCanvas, coordinator: ()) { view.stop() }

    private func apply(to view: OfficeCanvas) {
        view.onPick = onPick
        view.onProp = onProp
        view.rests = rests
        view.weather = weather
        view.arrange(plan, hands: hands)
        view.show(now, picked: picked, cardWidth: cardWidth, theme: theme, still: reduceMotion)
    }
}

/// What the owner does with the furniture. Whoever holds the plan decides what comes of it.
struct OfficeHands {
    enum Key { case left, right, up, down, turn, remove, done }

    /// The chosen piece.
    var picked: String?
    var onPick: (String?) -> Void
    /// Where a piece was let go, in metres, and on which wall. Returns false when it may not stand there.
    var onMove: (_ id: String, _ place: SIMD3<Float>, _ wall: String?) -> Bool
    var onKey: (Key) -> Void
}

/// Draws the stage and the names over it. It draws only while its window can be seen: smoothly while someone walks or the
/// view turns, calmly otherwise (`ScenePace`), and with Reduce Motion only when something changed.
@MainActor
final class OfficeCanvas: NSView {
    let stage: OfficeStage
    var onPick: (String?) -> Void = { _ in }
    var onProp: (OfficePropAction) -> Void = { _ in }
    var weather: String?
    /// The last treat that was given before or since this office was shown.
    var fedTick = 0
    /// Covered by something else: it holds still until it can be seen again.
    var rests = false
    private let picture = SCNView()
    private var tags: [String: OfficeTagView] = [:]
    private let bubble = OfficeBubbleView()
    private var theme = HeronTheme.resolve(theme: .dusk, accent: .system, isDark: false)
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    private var shown: OfficeNow?
    private var pressed: NSPoint?
    private var dragged = false
    private var pickedID: String?
    private var cardWidth: CGFloat = 0
    private var hands: OfficeHands?
    /// The piece in the hand: where it stood, how far the pointer is from its middle, and where it is now.
    private var held: Held?

    private struct Held {
        let piece: OfficeBuilt.Standing
        let off: SIMD3<Float>
        var to: (place: SIMD3<Float>, wall: String?)?
    }

    init(night: Bool, still: Bool, plan: OfficePlan? = nil, drawsAtOnce: Bool = false) {
        stage = OfficeStage(night: night, still: still, plan: plan, drawsAtOnce: drawsAtOnce)
        super.init(frame: .zero)
        picture.scene = stage.scene
        picture.pointOfView = stage.camera
        picture.antialiasingMode = .multisampling4X
        picture.allowsCameraControl = false
        picture.autoenablesDefaultLighting = false
        picture.rendersContinuously = false
        picture.isPlaying = false
        picture.setAccessibilityElement(false)
        addSubview(picture)
        bubble.isHidden = true
        addSubview(bubble)
        NotificationCenter.default.addObserver(self, selector: #selector(visibilityChanged), name: NSWindow.didChangeOcclusionStateNotification, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("OfficeCanvas is made in code") }

    override var isFlipped: Bool { true }

    func show(_ now: OfficeNow, picked: String?, cardWidth: CGFloat, theme: HeronTheme, still: Bool) {
        self.theme = theme
        picture.backgroundColor = NSColor(theme.surface)
        if stage.still != still { stage.still = still }
        stage.setNight(theme.isDark)
        stage.applyAtmosphere(PlaceAtmosphere.live(weather: weather))
        if shown != now {
            shown = now
            stage.update(now)
        }
        if picked != pickedID || cardWidth != self.cardWidth {
            pickedID = picked
            self.cardWidth = cardWidth
            stage.select(picked, card: bounds.width > 0 ? cardWidth / bounds.width : 0)
        }
    }

    /// A treat is for Heron, who takes care of the visits.
    func serve(_ treat: AvatarTreat?, tick: Int) {
        guard tick > fedTick, let treat else { return }
        fedTick = tick
        stage.feed("heron", treat)
    }

    func arrange(_ plan: OfficePlan?, hands: OfficeHands?) {
        let moved = plan.map { $0 != stage.plan } ?? false
        if moved, let plan {
            held = nil
            stage.arrange(plan)
        }
        let before = self.hands?.picked, wasOn = self.hands != nil
        self.hands = hands
        if stage.isChanging != (hands != nil) { stage.isChanging = hands != nil }
        guard moved || before != hands?.picked || wasOn != (hands != nil) else { return }
        if hands == nil { held = nil }
        markPicked()
        placeTags()
    }

    /// Marks the place of the chosen piece.
    private func markPicked() {
        guard let id = hands?.picked, let o = stage.room.standing.first(where: { $0.id == id }) else { return stage.mark(nil, wall: nil, refused: false) }
        let place = OfficePlanner.shared.test(stage.plan, rows: stage.rows, id: id, x: o.x, z: o.z, y: o.y, wall: o.wall)
        stage.mark(place?.ground, wall: o.wall, refused: false)
    }

    // MARK: Drawing

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        visibilityChanged()
    }

    override func layout() {
        super.layout()
        guard bounds.width >= 1, bounds.height >= 1 else { return }
        picture.frame = bounds
        stage.resize(bounds.size)
        if pickedID != nil { stage.select(pickedID, card: cardWidth / max(1, bounds.width)) }
        placeTags()
    }

    @objc private func visibilityChanged() {
        if let window, window.occlusionState.contains(.visible) { start() } else { stop() }
    }

    private func start() {
        guard link == nil else { return }
        last = 0
        let link = displayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    /// The first tick after a start has nothing to measure from, so it always draws. Without that, an office where nobody moves
    /// would never get past it.
    static func draws(first: Bool, still: Bool, stale: Bool, moving: Bool, passed: CFTimeInterval, refresh: CFTimeInterval = 1.0 / 60, sparing: Bool = false) -> Bool {
        still ? stale : first || (moving ? ScenePace.smooth : .calm).isDue(passed: passed, refresh: refresh, sparing: sparing)
    }

    @objc private func tick(_ link: CADisplayLink) {
        let passed = last == 0 ? 1.0 / 60 : link.timestamp - last
        guard Self.draws(first: last == 0, still: stage.still || rests, stale: stage.stale, moving: stage.isBusy || dragged, passed: passed,
                         refresh: link.refresh, sparing: ScenePace.isSparing) else { return }
        last = link.timestamp
        draw(after: Float(min(0.1, passed)))
    }

    func draw(after dt: Float) {
        stage.frame(dt)
        placeTags()
    }

    /// Names follow their agents, and move up when two would overlap.
    private func placeTags() {
        let all = stage.tags()
        for (id, tag) in tags where !all.contains(where: { $0.id == id }) {
            tag.removeFromSuperview()
            tags[id] = nil
        }
        var taken: [CGRect] = []
        for tag in all.sorted(by: { ($0.point?.y ?? -1) > ($1.point?.y ?? -1) }) {
            let view = tags[tag.id] ?? addTag(tag.id)
            view.show(tag, theme: theme)
            // The names step aside while the room is changed, except for who waits for the owner.
            guard let point = tag.point, hands == nil || tag.state == .waiting else {
                view.isHidden = true
                continue
            }
            let size = view.fittingSize
            var box = CGRect(x: point.x - size.width / 2, y: point.y - size.height, width: size.width, height: size.height)
            // A name under the open card would show as a cut-off piece beside it.
            if pickedID != nil, tag.id != pickedID, box.maxX > bounds.width - cardWidth {
                view.isHidden = true
                continue
            }
            for _ in 0..<6 {
                guard let hit = taken.first(where: { $0.insetBy(dx: -3, dy: -3).intersects(box) }) else { break }
                box.origin.y = hit.minY - size.height - 4
            }
            taken.append(box)
            box.origin.x = min(max(4, box.origin.x), max(4, bounds.width - size.width - 4))
            box.origin.y = max(4, box.origin.y)
            view.isHidden = false
            if view.frame != box { view.frame = box }
        }
        placeBubble(over: all.first { !$0.bubble.isEmpty })
    }

    /// One agent speaks at a time. Its words are over its name, and over everything else.
    private func placeBubble(over tag: OfficeStage.Tag?) {
        guard let tag, let name = tags[tag.id], !name.isHidden else {
            bubble.isHidden = true
            return
        }
        bubble.show(tag.bubble, theme: theme)
        let size = bubble.fittingSize, middle = name.frame.midX
        let x = min(max(4, middle - size.width / 2), max(4, bounds.width - size.width - 4))
        bubble.frame = CGRect(x: x, y: max(4, name.frame.minY - size.height - 2), width: size.width, height: size.height)
        bubble.point(at: middle - x)
        if bubble.isHidden || subviews.last !== bubble { addSubview(bubble) }
        bubble.isHidden = false
    }

    private func addTag(_ id: String) -> OfficeTagView {
        let view = OfficeTagView { [weak self] in self?.onPick(id) }
        tags[id] = view
        addSubview(view)
        return view
    }

    // MARK: Hands on

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === picture ? self : hit
    }

    override func mouseDown(with event: NSEvent) {
        let at = convert(event.locationInWindow, from: nil)
        pressed = at
        dragged = false
        guard hands != nil else { return }
        window?.makeFirstResponder(self)
        grab(at)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let pressed else { return }
        let at = convert(event.locationInWindow, from: nil)
        if hypot(at.x - pressed.x, at.y - pressed.y) > 4 { dragged = true }
        if held != nil { return carry(to: at) }
        if dragged { stage.turn(yaw: Float(event.deltaX) * 0.006, pitch: Float(event.deltaY) * 0.004) }
    }

    override func mouseUp(with event: NSEvent) {
        defer { pressed = nil; dragged = false }
        if held != nil { return letGo() }
        guard pressed != nil, !dragged else { return }
        if let hands { return hands.onPick(nil) }
        if let id = stage.person(at: convert(event.locationInWindow, from: nil)) { return onPick(id) }
        if let id = stage.piece(at: convert(event.locationInWindow, from: nil)),
           let piece = stage.room.standing.first(where: { $0.id == id }),
           let action = OfficePropShortcut.action(for: piece.kind) ?? OfficePropShortcut.action(for: id) {
            return onProp(action)
        }
        onPick(nil)
    }

    private func grab(_ point: NSPoint) {
        guard let id = stage.piece(at: point), let piece = stage.room.standing.first(where: { $0.id == id }) else { return }
        hands?.onPick(id)
        guard let at = stage.ground(at: point, hanging: piece.wall != nil) else { return }
        held = Held(piece: piece, off: v3(Float(piece.x), Float(piece.y ?? 0), Float(piece.z)) - at.place)
    }

    private func carry(to point: NSPoint) {
        guard dragged, var now = held, let at = stage.ground(at: point, hanging: now.piece.wall != nil) else { return }
        // On the other wall the old distance from the middle means nothing.
        var to = at.wall == now.piece.wall ? at.place + now.off : at.place
        let b = stage.room.bounds
        to = v3((to.x * 20).rounded() / 20, (to.y * 20).rounded() / 20, (to.z * 20).rounded() / 20)
        to.x = at.wall == "left" ? b.x0 : min(b.x1, max(b.x0, to.x))
        to.z = at.wall == "back" ? b.z0 : min(b.z1, max(b.z0, to.z))
        to.y = at.wall == nil ? 0.05 : min(2.7, max(0.4, to.y))
        now.to = (to, at.wall)
        held = now
        let trial = OfficePlanner.shared.test(stage.plan, rows: stage.rows, id: now.piece.id, x: Double(to.x), z: Double(to.z),
                                              y: at.wall == nil ? nil : Double(to.y), wall: at.wall)
        stage.hold(now.piece.id, at: to, wall: at.wall)
        stage.mark(trial?.ground, wall: at.wall, refused: trial?.why != nil)
    }

    private func letGo() {
        guard let was = held else { return }
        held = nil
        guard let to = was.to else { return }
        // It goes back first: a new plan draws it where it now stands, and one that may not stand there is home again.
        stage.hold(was.piece.id, at: nil, wall: nil)
        markPicked()
        _ = hands?.onMove(was.piece.id, to.place, to.wall)
    }

    override var acceptsFirstResponder: Bool { hands != nil }

    override func keyDown(with event: NSEvent) {
        guard let hands, hands.picked != nil, event.modifierFlags.isDisjoint(with: [.command, .control, .option]) else { return super.keyDown(with: event) }
        switch event.specialKey {
        case .leftArrow?: hands.onKey(.left)
        case .rightArrow?: hands.onKey(.right)
        case .upArrow?: hands.onKey(.up)
        case .downArrow?: hands.onKey(.down)
        case .delete?, .deleteForward?, .backspace?: hands.onKey(.remove)
        default:
            if event.keyCode == 53 { hands.onKey(.done) }
            else if event.charactersIgnoringModifiers?.lowercased() == "r" { hands.onKey(.turn) }
            else { super.keyDown(with: event) }
        }
    }

    override func scrollWheel(with event: NSEvent) {
        let step = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY * 0.004 : event.scrollingDeltaY * 0.06
        stage.zoom(by: Float(exp(step)))
    }

    override func magnify(with event: NSEvent) { stage.zoom(by: Float(1 + event.magnification)) }

    /// Puts a still of the room where the live one is, for pictures in tests: AppKit can't copy what SceneKit draws.
    func holdStill(settled seconds: Float) {
        let still = NSImageView(image: photograph(settled: seconds))
        still.frame = bounds
        still.imageScaling = .scaleAxesIndependently
        addSubview(still, positioned: .above, relativeTo: picture)
    }

    /// The scene as it is now, for pictures in tests. The names are drawn on top.
    func photograph(settled seconds: Float) -> NSImage {
        layoutSubtreeIfNeeded()
        var left = seconds
        while left > 0 {
            stage.frame(1 / 30)
            left -= 1 / 30
        }
        placeTags()
        let scene = picture.snapshot()
        let image = NSImage(size: bounds.size)
        image.lockFocusFlipped(true)
        scene.draw(in: bounds, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
        let names: [NSView] = tags.values.sorted { $0.frame.minY < $1.frame.minY }
        for view in names + [bubble] where !view.isHidden {
            NSGraphicsContext.saveGraphicsState()
            let move = NSAffineTransform()
            move.translateX(by: view.frame.minX, yBy: view.frame.minY)
            move.concat()
            view.draw(view.bounds)
            NSGraphicsContext.restoreGraphicsState()
        }
        image.unlockFocus()
        return image
    }
}

/// What an agent says to another one, in a speech bubble. It is small talk for the eye, so VoiceOver passes it by and
/// clicks go through it.
@MainActor
final class OfficeBubbleView: NSView {
    private static let tail: CGFloat = 7
    private var text = "", words = NSAttributedString(), fits = NSSize.zero, tip: CGFloat = 0, scale: CGFloat = 0
    private var theme = HeronTheme.resolve(theme: .dusk, accent: .system, isDark: false)

    override var isFlipped: Bool { true }
    override var fittingSize: NSSize { fits }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ text: String, theme: HeronTheme) {
        guard text != self.text || theme != self.theme || scale != HeronText.scale || fits == .zero else { return }
        self.text = text
        self.theme = theme
        scale = HeronText.scale
        setAccessibilityElement(false)
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        words = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: HeronText.scaled(14)), .foregroundColor: NSColor(theme.surface), .paragraphStyle: style])
        let box = words.boundingRect(with: NSSize(width: HeronText.room(184), height: 400), options: [.usesLineFragmentOrigin])
        fits = NSSize(width: box.width.rounded(.up) + 26, height: box.height.rounded(.up) + 16 + Self.tail)
        needsDisplay = true
    }

    /// Where the tail points, measured from the left.
    func point(at x: CGFloat) {
        let x = min(max(18, x), max(18, fits.width - 18))
        if x != tip { tip = x; needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        let body = CGRect(x: 0, y: 0, width: bounds.width, height: bounds.height - Self.tail)
        NSColor(theme.ink).setFill()
        NSBezierPath(roundedRect: body, xRadius: 14, yRadius: 14).fill()
        let tail = NSBezierPath()
        tail.move(to: CGPoint(x: tip - 7, y: body.maxY - 1))
        tail.line(to: CGPoint(x: tip, y: bounds.maxY))
        tail.line(to: CGPoint(x: tip + 7, y: body.maxY - 1))
        tail.close()
        tail.fill()
        words.draw(with: body.insetBy(dx: 12, dy: 8), options: [.usesLineFragmentOrigin])
    }
}

/// A name over a head, and what its agent is doing. It is a button: it can be reached and pressed with VoiceOver.
@MainActor
final class OfficeTagView: NSView {
    private let action: () -> Void
    private var tag_: OfficeStage.Tag?
    private var theme = HeronTheme.resolve(theme: .dusk, accent: .system, isDark: false)
    private var says = NSAttributedString(), name = NSAttributedString()
    private var fits = NSSize.zero, saysTall: CGFloat = 0, scale: CGFloat = 0

    init(action: @escaping () -> Void) {
        self.action = action
        super.init(frame: .zero)
        wantsLayer = true
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.12
        layer?.shadowRadius = 5
        layer?.shadowOffset = CGSize(width: 0, height: 2)
        layer?.masksToBounds = false
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("OfficeTagView is made in code") }

    override var isFlipped: Bool { true }
    override var fittingSize: NSSize { fits }

    func show(_ tag: OfficeStage.Tag, theme: HeronTheme) {
        guard !same(tag, theme) else { return }
        tag_ = tag
        self.theme = theme
        scale = HeronText.scale
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byTruncatingTail
        let ink = tag.state == .waiting ? theme.waiting : theme.ink
        let quiet = tag.state == .waiting ? theme.waiting : tag.state == .error ? theme.danger : theme.ink2
        says = NSAttributedString(string: tag.says, attributes: [.font: NSFont.systemFont(ofSize: HeronText.scaled(12.5)), .foregroundColor: NSColor(quiet), .paragraphStyle: style])
        name = NSAttributedString(string: tag.name, attributes: [.font: NSFont.systemFont(ofSize: HeronText.scaled(13), weight: .semibold), .foregroundColor: NSColor(ink), .paragraphStyle: style])
        let wide = min(HeronText.room(196), max(says.size().width, name.size().width).rounded(.up) + 2)
        saysTall = tag.says.isEmpty ? 0 : says.size().height.rounded(.up)
        fits = NSSize(width: wide + 18, height: saysTall + name.size().height.rounded(.up) + 8)
        // A free agent's line is its title, which alone would not say that it is free.
        let doing = tag.state == .idle ? (tag.says.isEmpty ? "Free" : "Free. " + tag.says) : tag.says.isEmpty ? "With the team" : tag.says
        setAccessibilityLabel("\(tag.name): \(doing)\(tag.outside ? ". Has read outside content" : "")")
        needsDisplay = true
    }

    private func same(_ tag: OfficeStage.Tag, _ theme: HeronTheme) -> Bool {
        guard let old = tag_ else { return false }
        return old.name == tag.name && old.says == tag.says && old.state == tag.state && old.outside == tag.outside
            && old.chosen == tag.chosen && self.theme == theme && scale == HeronText.scale
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let tag = tag_ else { return }
        let waiting = tag.state == .waiting
        let box = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 9, yRadius: 9)
        NSColor(waiting ? theme.waitingSoft : theme.surface).setFill()
        box.fill()
        NSColor(waiting ? theme.waitingMark : tag.state == .error ? theme.danger : tag.chosen ? theme.accent : theme.hairline).setStroke()
        box.stroke()
        let inside = bounds.insetBy(dx: 9, dy: 4)
        if tag.says.isEmpty {
            name.draw(with: inside, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        } else {
            says.draw(with: CGRect(x: inside.minX, y: inside.minY, width: inside.width, height: saysTall), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            name.draw(with: CGRect(x: inside.minX, y: inside.minY + saysTall, width: inside.width, height: inside.height - saysTall), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
    }

    override func mouseUp(with event: NSEvent) { action() }
    override func mouseDown(with event: NSEvent) {}
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override func accessibilityPerformPress() -> Bool {
        action()
        return true
    }
}
