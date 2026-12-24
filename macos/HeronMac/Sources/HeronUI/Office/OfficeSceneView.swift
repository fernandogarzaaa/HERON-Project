import SwiftUI
import SceneKit
import HeronAvatar
import HeronCore

/// The office on the page. Drag to look round, scroll or pinch to come closer, click an agent to choose it.
struct OfficeSceneView: NSViewRepresentable {
    let now: OfficeNow
    let picked: String?
    /// How much of the width the open card covers, in points.
    let cardWidth: CGFloat
    let onPick: (String?) -> Void
    @Environment(\.heronTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.heronSnapshotMode) private var snapshotMode

    func makeNSView(context: Context) -> OfficeCanvas {
        let view = OfficeCanvas(night: theme.isDark, still: reduceMotion, drawsAtOnce: snapshotMode)
        apply(to: view)
        return view
    }

    func updateNSView(_ view: OfficeCanvas, context: Context) { apply(to: view) }

    static func dismantleNSView(_ view: OfficeCanvas, coordinator: ()) { view.stop() }

    private func apply(to view: OfficeCanvas) {
        view.onPick = onPick
        view.show(now, picked: picked, cardWidth: cardWidth, theme: theme, still: reduceMotion)
    }
}

/// Draws the stage and the names over it. It draws only while its window can be seen: as often as the screen allows while
/// someone walks, about 30 times a second otherwise, and with Reduce Motion only when something changed.
@MainActor
final class OfficeCanvas: NSView {
    let stage: OfficeStage
    var onPick: (String?) -> Void = { _ in }
    private let picture = SCNView()
    private var tags: [String: OfficeTagView] = [:]
    private var theme = HeronTheme.resolve(theme: .dusk, accent: .system, isDark: false)
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    private var shown: OfficeNow?
    private var pressed: NSPoint?
    private var dragged = false
    private var pickedID: String?
    private var cardWidth: CGFloat = 0

    init(night: Bool, still: Bool, drawsAtOnce: Bool = false) {
        stage = OfficeStage(night: night, still: still, drawsAtOnce: drawsAtOnce)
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

    // MARK: Drawing

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        visibilityChanged()
    }

    override func layout() {
        super.layout()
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

    @objc private func tick(_ link: CADisplayLink) {
        let passed = last == 0 ? 1.0 / 60 : link.timestamp - last
        if stage.still ? !stage.stale : (!stage.isBusy && !dragged && passed < 0.03) { return }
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
            guard let point = tag.point else {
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
        pressed = convert(event.locationInWindow, from: nil)
        dragged = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let pressed else { return }
        let at = convert(event.locationInWindow, from: nil)
        if hypot(at.x - pressed.x, at.y - pressed.y) > 4 { dragged = true }
        if dragged { stage.turn(yaw: Float(event.deltaX) * 0.006, pitch: Float(event.deltaY) * 0.004) }
    }

    override func mouseUp(with event: NSEvent) {
        defer { pressed = nil; dragged = false }
        guard pressed != nil, !dragged else { return }
        let hits = picture.hitTest(picture.convert(event.locationInWindow, from: nil), options: [.searchMode: SCNHitTestSearchMode.closest.rawValue])
        var node = hits.first?.node
        while let here = node {
            if let name = here.name, name.hasPrefix("agent:") { return onPick(String(name.dropFirst(6))) }
            node = here.parent
        }
        onPick(nil)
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
        for view in tags.values.sorted(by: { $0.frame.minY < $1.frame.minY }) where !view.isHidden {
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

/// A name over a head, and what its agent is doing. It is a button: it can be reached and pressed with VoiceOver.
@MainActor
final class OfficeTagView: NSView {
    private let action: () -> Void
    private var tag_: OfficeStage.Tag?
    private var theme = HeronTheme.resolve(theme: .dusk, accent: .system, isDark: false)
    private var says = NSAttributedString(), name = NSAttributedString()
    private var fits = NSSize.zero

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
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byTruncatingTail
        let ink = tag.state == .waiting ? theme.waiting : theme.ink
        let quiet = tag.state == .waiting ? theme.waiting : tag.state == .error ? theme.danger : theme.ink2
        says = NSAttributedString(string: tag.says, attributes: [.font: NSFont.systemFont(ofSize: 11.5), .foregroundColor: NSColor(quiet), .paragraphStyle: style])
        name = NSAttributedString(string: tag.name, attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor(ink), .paragraphStyle: style])
        let wide = min(180, max(says.size().width, name.size().width).rounded(.up) + 2)
        fits = NSSize(width: wide + 18, height: tag.says.isEmpty ? 23 : 38)
        let free = tag.state == .listening ? "With the team" : "Free"
        setAccessibilityLabel("\(tag.name): \(tag.says.isEmpty ? free : tag.says)\(tag.outside ? ". Has read outside content" : "")")
        needsDisplay = true
    }

    private func same(_ tag: OfficeStage.Tag, _ theme: HeronTheme) -> Bool {
        guard let old = tag_ else { return false }
        return old.name == tag.name && old.says == tag.says && old.state == tag.state && old.outside == tag.outside
            && old.chosen == tag.chosen && self.theme == theme
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let tag = tag_ else { return }
        let waiting = tag.state == .waiting
        let box = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 9, yRadius: 9)
        NSColor(waiting ? theme.waitingSoft : theme.surface).setFill()
        box.fill()
        NSColor(waiting ? theme.waitingMark : tag.state == .error ? theme.danger : tag.chosen ? theme.accent : theme.hairline).setStroke()
        box.stroke()
        let inside = bounds.insetBy(dx: 9, dy: 3)
        if tag.says.isEmpty {
            name.draw(with: inside, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        } else {
            says.draw(with: CGRect(x: inside.minX, y: 4, width: inside.width, height: 15), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            name.draw(with: CGRect(x: inside.minX, y: 19, width: inside.width, height: 16), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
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
