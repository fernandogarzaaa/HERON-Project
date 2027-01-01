import CoreGraphics
import Foundation

/// A step card the app shows before an action (heron-computer-use.md §4.2 step 6, and the
/// co-pilot rules: posted input and bringing an app forward also ask).
public struct StepCard: Sendable, Equatable {
    public enum Reason: Sendable, Equatable {
        /// An `irreversible` element.
        case irreversible(role: String, title: String)
        /// A key press that can send or delete, or typed text with a line break.
        case irreversibleKey(String)
        /// Coordinates with no element behind them.
        case unresolvedTarget(x: Double, y: Double)
        /// No Accessibility path: the action needs the owner's pointer or keyboard.
        case needsPointer(String)
        /// Bringing an app to the front.
        case bringToFront(app: String)
    }

    public var app: String
    public var window: String
    public var reason: Reason
    /// Shown as model text, never as Heron's own words.
    public var modelReason: String?
}

public enum StepChoice: Sendable, Equatable { case allowOnce, skip, stop }
public enum PauseChoice: Sendable, Equatable { case resume, stop }

public enum PauseReason: Sendable, Equatable {
    case ownerInput
    case systemPrompt(String)
    case windowLeftDisplay
}

/// The permit sheet's proposal.
public struct PermitProposal: Sendable, Equatable {
    public var goal: String
    public var apps: [String]
    public var allowTyping: Bool
    public var maxSteps: Int
    public var minutes: Int
    /// The session had outside content when the model proposed this.
    public var tainted: Bool
}

/// The app's own surfaces: the permit sheet, step cards, the pill's pause. Drawn and answered
/// by the app only; no other client can answer them (CQ5). Sendable: the driver actor holds it
/// and awaits it from its own executor.
public protocol DriverPresenter: AnyObject, Sendable {
    /// Shows the permit sheet. Returns the (possibly narrowed) proposal, or nil for Cancel.
    func askPermit(_ proposal: PermitProposal) async -> PermitProposal?
    func askStep(_ card: StepCard) async -> StepChoice
    func paused(_ reason: PauseReason) async -> PauseChoice
    /// Closes every prompt still open, answering none of its buttons (the safe answer: Cancel or
    /// Stop). Called when the owner stops the run, so no driver keeps waiting on a card.
    func cancelOpenPrompts()
}

public extension DriverPresenter {
    func cancelOpenPrompts() {}
}

/// A weak, lock-free-to-read reference the nonisolated stop path can reach.
private final class WeakPresenter: @unchecked Sendable {
    private let lock = NSLock()
    private weak var value: DriverPresenter?

    init(_ value: DriverPresenter?) { self.value = value }

    var presenter: DriverPresenter? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

/// Hooks for the co-pilot overlays (ghost cursor, dedicated display). No-ops by default.
/// Sendable: the driver actor holds it and calls it from its own executor.
public protocol DriverOverlay: AnyObject, Sendable {
    /// Called before an action on `frame` (global, top-left origin); the driver waits for it.
    func willAct(on frame: CGRect, bundleID: String) async
    /// Whether a window may be acted on; `nil` means yes. A refusal answers that code.
    func refusal(forWindow frame: CGRect, bundleID: String) -> DriverError?
    /// The driver opened a permitted app, or the owner asked for its window to be moved back. True
    /// when the overlay moved the window (onto the dedicated display).
    func place(bundleID: String, windowFrame: CGRect) -> Bool
}

public extension DriverOverlay {
    func willAct(on frame: CGRect, bundleID: String) async {}
    func refusal(forWindow frame: CGRect, bundleID: String) -> DriverError? { nil }
    func place(bundleID: String, windowFrame: CGRect) -> Bool { false }
}

/// Runs each `computer_request` through the checks, in order, and stops at the first failure
/// (heron-computer-use.md §4.2). The `PermitBook` is the authority, not the core.
public actor DriverBridge {
    public struct Limits: Sendable {
        public var maxElements = 300
        public var maxCharacters = 12_000
        public var staleTolerance: CGFloat = 20
        public var settle: Duration = .milliseconds(1_500)
        public var settleQuiet: Duration = .milliseconds(300)
        public var defaultSteps = 60
        public var defaultMinutes = 20
        public var maxSteps = 200
        public var maxMinutes = 60
        public init() {}
    }

    /// Nonisolated: the book is locked, not actor-isolated (see `PermitBook`), so the stop
    /// shortcut on the main actor reads and clears it without waiting for the driver (G5).
    public nonisolated let book: PermitBook
    private let desktop: Desktop
    private weak var presenter: DriverPresenter?
    private nonisolated let stopPresenter: WeakPresenter
    private weak var overlay: DriverOverlay?
    private let policy: @Sendable () -> AppPolicy
    private let limits: Limits
    private let now: @Sendable () -> Date
    private var lastActionAt: Date?
    /// The last observation of each app in this permit.
    private var observed: [String: ElementTree] = [:]

    public init(desktop: Desktop, book: PermitBook, presenter: DriverPresenter?, overlay: DriverOverlay? = nil,
                policy: @escaping @Sendable () -> AppPolicy, limits: Limits = Limits(), now: @escaping @Sendable () -> Date = { Date() }) {
        self.desktop = desktop
        self.book = book
        self.presenter = presenter
        self.stopPresenter = WeakPresenter(presenter)
        self.overlay = overlay
        self.policy = policy
        self.limits = limits
        self.now = now
    }

    public func setOverlay(_ overlay: DriverOverlay?) { self.overlay = overlay }

    // MARK: Events

    public func handle(_ event: DriverEvent) async -> DriverAnswer? {
        switch event {
        case .request(let r): return await handle(r)
        case .permitEnded(let permit, _):
            if book.end(id: permit) { observed = [:] }
            return nil
        case .runEnded(let run):
            book.runEnded(run)
            return nil
        }
    }

    public func handle(_ request: DriverRequest) async -> DriverAnswer {
        switch request.action {
        case let .start(goal, apps, typing, steps, minutes, tainted):
            return await start(request, PermitProposal(goal: goal, apps: apps, allowTyping: typing, maxSteps: steps, minutes: minutes, tainted: tainted))
        case .observe(let app):
            return observe(request, app: app)
        case .act(let a):
            return await self.act(request, a)
        case .openApp(let app):
            return await openApp(request, app)
        case .stop:
            book.end(id: request.permit)
            observed = [:]
            return DriverAnswer(id: request.id, ok: true)
        }
    }

    // MARK: Start

    private func start(_ r: DriverRequest, _ asked: PermitProposal) async -> DriverAnswer {
        if book.current != nil { return .refused(r.id, .busy) }
        let appPolicy = self.policy()
        var proposal = asked
        proposal.apps = asked.apps.filter { appPolicy.mayPermit($0, category: desktop.appInfo(bundleID: $0)?.category) }
        proposal.maxSteps = min(max(asked.maxSteps, 1), limits.maxSteps)
        proposal.minutes = min(max(asked.minutes, 1), limits.maxMinutes)
        if proposal.apps.isEmpty { return .refused(r.id, asked.apps.contains { AppPolicy.isDenied($0) } ? .appDenied : .appNotInPermit) }
        guard let presenter = presenter, let answer = await presenter.askPermit(proposal) else { return .refused(r.id, .sheetCancelled) }
        // The sheet may narrow the proposal, never widen it.
        let apps = answer.apps.filter { proposal.apps.contains($0) }
        guard !apps.isEmpty else { return .refused(r.id, .sheetCancelled) }
        let permit = DrivingPermit(id: UUID().uuidString, goal: proposal.goal, apps: apps, allowTyping: proposal.allowTyping && answer.allowTyping,
                                   maxSteps: min(answer.maxSteps, proposal.maxSteps), expiresAt: Int(now().timeIntervalSince1970) + 60 * min(answer.minutes, proposal.minutes))
        guard book.begin(permit, sessionID: r.sessionID, runID: r.runID) else { return .refused(r.id, .busy) }
        observed = [:]
        // The owner's own clicks on the sheet are not "taking over".
        lastActionAt = now()
        return DriverAnswer(id: r.id, ok: true, permit: permit)
    }

    // MARK: Observe

    private func target(_ live: PermitBook.Live, app: String?) -> String? {
        if let app { return app }
        if let front = desktop.frontmostBundleID(), live.permit.apps.contains(front) { return front }
        return live.permit.apps.first { desktop.isRunning(bundleID: $0) } ?? live.permit.apps.first
    }

    private func observe(_ r: DriverRequest, app: String?) -> DriverAnswer {
        guard let live = book.live(id: r.permit) else { return .refused(r.id, .noPermit) }
        guard let bundle = target(live, app: app) else { return .refused(r.id, .appNotInPermit) }
        if AppPolicy.isDenied(bundle, category: desktop.appInfo(bundleID: bundle)?.category) { return .refused(r.id, .appDenied) }
        guard live.permit.apps.contains(bundle) else { return .refused(r.id, .appNotInPermit) }
        guard let tree = read(bundle) else { return .refused(r.id, .actionFailed) }
        return DriverAnswer(id: r.id, ok: true, observation: tree)
    }

    /// Puts an app's window where Heron may act. Only opening the app and the owner's Move back do this; reading a window never does.
    private func place(_ bundle: String) {
        guard let frame = desktop.observe(bundleID: bundle)?.windowFrame else { return }
        _ = overlay?.place(bundleID: bundle, windowFrame: frame)
    }

    /// Reads, caps and remembers an app's window. Secure-field values are dropped here, so they
    /// never leave the driver.
    private func read(_ bundle: String) -> ElementTree? {
        guard var tree = desktop.observe(bundleID: bundle) else { return nil }
        tree.elements = tree.elements.map { e in
            var e = e
            if Classifier.isSecure(e) { e.value = "" }
            return e
        }
        tree = Self.capped(tree, maxElements: limits.maxElements, maxCharacters: limits.maxCharacters)
        observed[bundle] = tree
        return tree
    }

    /// The observation cap: off-screen elements go first, then the rest in reading order,
    /// always keeping the focused element and its parents.
    public static func capped(_ tree: ElementTree, maxElements: Int, maxCharacters: Int) -> ElementTree {
        var keep = Set<Int>()
        if let focused = tree.focused {
            var n: Int? = focused.n
            while let cur = n, let e = tree.element(cur), !keep.contains(cur) {
                keep.insert(cur)
                n = e.parent
            }
        }
        let visible = tree.elements.filter { $0.onScreen }
            .sorted { ($0.frame.minY, $0.frame.minX, $0.n) < ($1.frame.minY, $1.frame.minX, $1.n) }
        var chosen: [ElementInfo] = tree.elements.filter { keep.contains($0.n) }
        var characters = chosen.reduce(0) { $0 + $1.role.count + $1.label.count + $1.value.count + 16 }
        for e in visible where !keep.contains(e.n) {
            let cost = e.role.count + e.label.count + e.value.count + 16
            if chosen.count >= maxElements || characters + cost > maxCharacters { break }
            chosen.append(e)
            characters += cost
        }
        var out = tree
        let order = Dictionary(uniqueKeysWithValues: tree.elements.enumerated().map { ($1.n, $0) })
        out.elements = chosen.sorted { (order[$0.n] ?? 0) < (order[$1.n] ?? 0) }
        return out
    }

    // MARK: Act

    /// Checks 1 to 3: the permit, physical input, the app.
    private func gate(_ r: DriverRequest, bundle: String?) async -> (PermitBook.Live, String)? {
        guard let live = book.live(id: r.permit) else { return nil }
        // 2. Physical input since the driver's last action pauses the run.
        if let last = lastActionAt, desktop.secondsSinceUserInput() < now().timeIntervalSince(last) {
            guard await pause(.ownerInput) else { return nil }
            lastActionAt = now()
        }
        // A system prompt in front (a password dialog) pauses, even though Heron acts without focus.
        if let front = desktop.frontmostBundleID(), AppPolicy.pausesWhenFrontmost.contains(front) {
            guard await pause(.systemPrompt(front)) else { return nil }
        }
        guard book.live(id: r.permit) != nil else { return nil }
        let resolved = bundle ?? target(live, app: nil) ?? ""
        return (live, resolved)
    }

    private func pause(_ reason: PauseReason) async -> Bool {
        guard let presenter = presenter else { return false }
        switch await presenter.paused(reason) {
        case .resume: return book.current != nil
        case .stop:
            book.end()
            return false
        }
    }

    /// Ends the permit's step, answering `limit` when it was the last.
    private func counted(_ r: DriverRequest, _ answer: DriverAnswer) -> DriverAnswer {
        guard let id = r.permit else { return answer }
        let step = book.countStep(id: id)
        guard step.counted, step.last else { return answer }
        book.end(id: id)
        observed = [:]
        return DriverAnswer(id: answer.id, ok: false, observation: answer.observation, error: .limit)
    }

    /// Whether the permit ended (Stop, or its time ran out) while a step waited for a card or the pointer. Checked last before each action.
    private func gone(_ r: DriverRequest) -> Bool { book.live(id: r.permit) == nil }

    private func stopped(_ r: DriverRequest) -> DriverAnswer {
        book.end(id: r.permit)
        observed = [:]
        return .refused(r.id, .ownerStopped)
    }

    private func act(_ r: DriverRequest, _ a: DriverAct) async -> DriverAnswer {
        guard book.live(id: r.permit) != nil else { return .refused(r.id, .noPermit) }
        guard let gated = await gate(r, bundle: nil) else {
            return book.current == nil ? .refused(r.id, .ownerStopped) : .refused(r.id, .noPermit)
        }
        let answer = await runAct(r, a, live: gated.0, bundle: gated.1)
        return counted(r, answer)
    }

    private func runAct(_ r: DriverRequest, _ a: DriverAct, live: PermitBook.Live, bundle: String) async -> DriverAnswer {
        // 3. The app: in the permit and not denied.
        if AppPolicy.isDenied(bundle, category: desktop.appInfo(bundleID: bundle)?.category) { return .refused(r.id, .appDenied) }
        guard live.permit.apps.contains(bundle) else { return .refused(r.id, .appNotInPermit) }
        guard let seen = observed[bundle] else { return .refused(r.id, .staleElement) }
        let words = policy().extraWords

        // The window must still be where Heron may act (the dedicated display), then resolve the
        // element (5) against a fresh read. Element numbers now refer to that read, so typing and
        // keys check and act on its focus, not the last observation's.
        guard let fresh = desktop.observe(bundleID: bundle) else { return .refused(r.id, .staleElement) }
        if let refusal = overlay?.refusal(forWindow: fresh.windowFrame, bundleID: bundle) {
            return await outside(r, refusal, bundle: bundle)
        }
        var element: ElementInfo?
        if let n = a.element {
            guard let old = seen.element(n), let cur = fresh.element(n),
                  cur.role == old.role, cur.label == old.label,
                  abs(cur.frame.midX - old.frame.midX) <= limits.staleTolerance, abs(cur.frame.midY - old.frame.midY) <= limits.staleTolerance
            else { return .refused(r.id, .staleElement) }
            element = cur
        }
        if let e = element, Classifier.isRefused(e) { return .refused(r.id, .appDenied) }
        let cls = element.map { Classifier.classify($0, extraWords: words) }

        switch a.kind {
        case .type:
            let text = a.text ?? ""
            let target = element ?? fresh.focused
            if let refusal = typingRefusal(text, into: target, live) { return .refused(r.id, refusal) }
            guard let field = target else { return .refused(r.id, .staleElement) }
            if text.contains(where: { $0 == "\n" || $0 == "\r" }) {
                switch await card(seen, .irreversibleKey("a line break in typed text"), r) {
                case .allowOnce: break
                case .skip: return .refused(r.id, .declined)
                case .stop: return stopped(r)
                }
            }
            await overlay?.willAct(on: field.frame, bundleID: bundle)
            if gone(r) { return stopped(r) }
            guard desktop.insertText(text, element: field.n, bundleID: bundle) else { return .refused(r.id, .actionFailed) }
        case .key:
            guard let chord = KeyChord.parse(a.keys ?? ""), KeyChords.allowed(chord) else { return .refused(r.id, .keyNotAllowed) }
            let focused = fresh.focused
            if KeyChords.pastes(chord) {
                if let refusal = typingRefusal(desktop.pasteboardText() ?? "", into: focused, live) { return .refused(r.id, refusal) }
                guard focused != nil else { return .refused(r.id, .staleElement) }
            }
            // A card can stay open for long: afterwards the keys must still go where they were meant to, and
            // the clipboard may hold something else. Nil when all is as it was.
            func changedMeanwhile() -> DriverError? {
                guard let after = desktop.observe(bundleID: bundle) else { return .targetMoved }
                if let refusal = overlay?.refusal(forWindow: after.windowFrame, bundleID: bundle) { return refusal }
                guard after.focused?.role == focused?.role, after.focused?.label == focused?.label, after.focused?.n == focused?.n else { return .targetMoved }
                return KeyChords.pastes(chord) ? typingRefusal(desktop.pasteboardText() ?? "", into: after.focused, live) : nil
            }
            let focusedClass = focused.map { Classifier.classify($0, extraWords: words) }
            if KeyChords.irreversible(chord, focusedClass: focusedClass, focusedRole: focused?.role) {
                switch await card(seen, .irreversibleKey(chord.description), r) {
                case .allowOnce: break
                case .skip: return .refused(r.id, .declined)
                case .stop: return stopped(r)
                }
                if let refusal = changedMeanwhile() { return .refused(r.id, refusal) }
            }
            // Return and Escape have Accessibility actions; other keys need the keyboard.
            let axAction: AXAction? = chord == KeyChord(key: "return") || chord == KeyChord(key: "enter") ? .confirm : (chord == KeyChord(key: "escape") ? .cancel : nil)
            if let axAction, let focused, focused.actions.contains(axAction.rawValue) {
                await overlay?.willAct(on: focused.frame, bundleID: bundle)
                if gone(r) { return stopped(r) }
                guard desktop.perform(axAction, element: focused.n, bundleID: bundle) else { return .refused(r.id, .actionFailed) }
            } else {
                switch await card(seen, .needsPointer("press \(chord.description) with your keyboard focus"), r) {
                case .allowOnce: break
                case .skip: return .refused(r.id, .declined)
                case .stop: return stopped(r)
                }
                if gone(r) { return stopped(r) }
                if let refusal = changedMeanwhile() { return .refused(r.id, refusal) }
                guard desktop.postKey(chord, bundleID: bundle) else { return .refused(r.id, .actionFailed) }
            }
        case .click, .rightClick:
            let wanted: AXAction = a.kind == .click ? .press : .showMenu
            if let e = element {
                if cls == .irreversible {
                    switch await card(seen, .irreversible(role: e.role, title: e.names), r) {
                    case .allowOnce: break
                    case .skip: return .refused(r.id, .declined)
                    case .stop: return stopped(r)
                    }
                }
                await overlay?.willAct(on: e.frame, bundleID: bundle)
                if e.actions.contains(wanted.rawValue) {
                    if gone(r) { return stopped(r) }
                    guard desktop.perform(wanted, element: e.n, bundleID: bundle) else { return .refused(r.id, .actionFailed) }
                } else {
                    // No Accessibility path: a posted click moves the owner's pointer, so it asks first.
                    switch await card(seen, .needsPointer("click \(e.names.isEmpty ? e.role : e.names) with your pointer"), r) {
                    case .allowOnce: break
                    case .skip: return .refused(r.id, .declined)
                    case .stop: return stopped(r)
                    }
                    guard let hit = desktop.hitTest(e.center), hit.bundleID == bundle, pidMatches(hit, bundle),
                          hit.element.role == e.role, hit.element.label == e.label else { return .refused(r.id, .targetMoved) }
                    if gone(r) { return stopped(r) }
                    guard desktop.postClick(at: e.center, right: a.kind == .rightClick) else { return .refused(r.id, .actionFailed) }
                }
            } else if let x = a.x, let y = a.y {
                let point = CGPoint(x: x, y: y)
                // Inside the window as read now, on a display, and on Heron's own display when it has
                // one (a window counts as on it at 90%, so the point is checked too). An unknown
                // (zero) window frame contains no point, so it refuses too.
                func landsInside(_ window: CGRect) -> Bool {
                    window.contains(point) && desktop.displayBounds().contains(where: { $0.contains(point) })
                        && overlay?.refusal(forWindow: CGRect(origin: point, size: .zero), bundleID: bundle) == nil
                }
                guard landsInside(fresh.windowFrame) else { return .refused(r.id, .targetMoved) }
                // CQ9: coordinates with no element always ask, and the click is posted.
                switch await card(seen, .unresolvedTarget(x: x, y: y), r) {
                case .allowOnce: break
                case .skip: return .refused(r.id, .declined)
                case .stop: return stopped(r)
                }
                // The window and displays can change while the card is open: read them again, then
                // check whatever is under the point now belongs to this app.
                guard let after = desktop.observe(bundleID: bundle), landsInside(after.windowFrame) else { return .refused(r.id, .targetMoved) }
                guard let hit = desktop.hitTest(point), let owner = hit.bundleID else { return .refused(r.id, .targetMoved) }
                if AppPolicy.isDenied(owner, category: desktop.appInfo(bundleID: owner)?.category) { return .refused(r.id, .appDenied) }
                guard owner == bundle, pidMatches(hit, bundle) else { return .refused(r.id, .targetMoved) }
                await overlay?.willAct(on: CGRect(origin: point, size: .zero), bundleID: bundle)
                if gone(r) { return stopped(r) }
                guard desktop.postClick(at: point, right: a.kind == .rightClick) else { return .refused(r.id, .actionFailed) }
            } else {
                return .refused(r.id, .staleElement)
            }
        case .scroll:
            guard let e = element else { return .refused(r.id, .staleElement) }
            await overlay?.willAct(on: e.frame, bundleID: bundle)
            if gone(r) { return stopped(r) }
            guard desktop.scroll(element: e.n, bundleID: bundle, direction: a.direction ?? .down, amount: min(max(a.amount ?? 3, 1), 10)) else {
                return .refused(r.id, .actionFailed)
            }
        }
        lastActionAt = now()
        await settle(bundle)
        lastActionAt = now()
        guard let tree = read(bundle) else { return .refused(r.id, .actionFailed) }
        return DriverAnswer(id: r.id, ok: true, observation: tree)
    }

    /// Two processes can share a bundle ID. A posted click lands only when the hit's process is the
    /// app's. One side known and the other missing is not that proof, so the click is refused. Both
    /// unknown means this desktop does not report pids; the bundle-id check still applies.
    private func pidMatches(_ hit: DesktopHit, _ bundle: String) -> Bool {
        switch (hit.pid, desktop.processID(bundleID: bundle)) {
        case let (hitPid?, appPid?):
            return hitPid == appPid
        case (nil, nil):
            return true
        default:
            // Exactly one pid is known. That is not proof the click lands on the app we observed.
            return false
        }
    }

    /// 4. Typing rules, for typed text and for a paste. They hold before any card: no approval lifts them.
    private func typingRefusal(_ text: String, into target: ElementInfo?, _ live: PermitBook.Live) -> DriverError? {
        guard live.permit.allowTyping else { return .typingNotAllowed }
        if let target, Classifier.isSecure(target) { return .secureField }
        if desktop.secureInputOn() { return .secureInputOn }
        if Classifier.isCardNumber(text) || Classifier.containsCardNumber(text) { return .cardNumber }
        return nil
    }

    /// D3: a driven window is not on Heron's display. The run pauses; on Move back the window is moved
    /// there, and the model is told to observe again. Nothing is acted on.
    private func outside(_ r: DriverRequest, _ refusal: DriverError, bundle: String) async -> DriverAnswer {
        guard refusal == .windowOutsideDisplay else { return .refused(r.id, refusal) }
        guard await pause(.windowLeftDisplay) else { return stopped(r) }
        observed[bundle] = nil
        place(bundle)
        _ = read(bundle)
        return .refused(r.id, .windowOutsideDisplay)
    }

    private func card(_ seen: ElementTree, _ reason: StepCard.Reason, _ r: DriverRequest) async -> StepChoice {
        guard let presenter = presenter else { return .skip }
        let choice = await presenter.askStep(StepCard(app: seen.app, window: seen.window, reason: reason, modelReason: nil))
        // The owner's own clicks on the card are not "taking over".
        lastActionAt = now()
        if book.live(id: r.permit) == nil { return .stop }
        return choice
    }

    /// Waits until the window's tree is unchanged for the quiet time, at most the settle time.
    private func settle(_ bundle: String) async {
        guard limits.settle > .zero else { return }
        let clock = ContinuousClock()
        let deadline = clock.now + limits.settle
        var last = desktop.observe(bundleID: bundle)
        var quietSince = clock.now
        while clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(100))
            let cur = desktop.observe(bundleID: bundle)
            if cur != last {
                last = cur
                quietSince = clock.now
            } else if clock.now - quietSince >= limits.settleQuiet {
                return
            }
        }
    }

    // MARK: Open

    private func openApp(_ r: DriverRequest, _ app: String) async -> DriverAnswer {
        guard book.live(id: r.permit) != nil else { return .refused(r.id, .noPermit) }
        guard let gated = await gate(r, bundle: app) else {
            return book.current == nil ? .refused(r.id, .ownerStopped) : .refused(r.id, .noPermit)
        }
        let live = gated.0
        let answer: DriverAnswer
        if AppPolicy.isDenied(app, category: desktop.appInfo(bundleID: app)?.category) {
            answer = .refused(r.id, .appDenied)
        } else if !live.permit.apps.contains(app) {
            answer = .refused(r.id, .appNotInPermit)
        } else if !desktop.open(bundleID: app, activate: false) {
            // Opened without taking the front; bringing it forward is a step card, never a default.
            answer = .refused(r.id, .actionFailed)
        } else {
            lastActionAt = now()
            await settle(app)
            if !gone(r) { place(app) }
            answer = read(app).map { DriverAnswer(id: r.id, ok: true, observation: $0) } ?? .refused(r.id, .actionFailed)
        }
        return counted(r, answer)
    }

    /// Brings a permitted app to the front, only after a step card (co-pilot rule P4).
    public func bringToFront(_ bundle: String) async -> Bool {
        guard let live = book.current, live.permit.apps.contains(bundle), !AppPolicy.isDenied(bundle) else { return false }
        let seen = observed[bundle] ?? ElementTree(app: desktop.appInfo(bundleID: bundle)?.name ?? bundle, bundleID: bundle, window: "", elements: [])
        guard let presenter = presenter else { return false }
        let choice = await presenter.askStep(StepCard(app: seen.app, window: seen.window, reason: .bringToFront(app: seen.app), modelReason: nil))
        lastActionAt = now()
        guard choice == .allowOnce, book.current != nil else { return false }
        return desktop.open(bundleID: bundle, activate: true)
    }

    /// The stop shortcut, the pill's Stop, a card's Stop driving. Clears the permit at once and
    /// answers the id of the permit it ended, if one was live, so the app can tell the core.
    @discardableResult
    public nonisolated func stopNow() -> String? {
        let ended = book.endAny()
        // A card left open would keep the driver waiting on an answer nobody will give.
        stopPresenter.presenter?.cancelOpenPrompts()
        return ended
    }
}
