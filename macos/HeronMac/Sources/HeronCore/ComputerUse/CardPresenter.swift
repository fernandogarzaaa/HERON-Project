import Foundation

/// One of the app's own prompts: the permit sheet, a step card or a pause. The last button
/// refuses, and Return and Escape press it.
public struct CardPrompt: Sendable, Equatable {
    public var title: String
    public var detail: String
    public var buttons: [String]

    public init(title: String, detail: String, buttons: [String]) {
        self.title = title
        self.detail = detail
        self.buttons = buttons
    }
}

/// Draws a prompt and returns at once; it calls `answer` with the pressed button's index, or nil
/// when the prompt was closed without one.
@MainActor
public protocol CardSurface: AnyObject, Sendable {
    func show(_ prompt: CardPrompt, answer: @escaping @MainActor (Int?) -> Void)
    /// Closes every open prompt, answering each with nil.
    func closeAll()
}

/// The driver's presenter (CQ5). A prompt waits on a continuation rather than a modal run loop,
/// so the main thread, the pill and the stop shortcut keep running while the owner decides.
public final class CardPresenter: DriverPresenter, @unchecked Sendable {
    private let surface: CardSurface

    private let stopKey: @MainActor @Sendable () -> Bool

    /// `stopKey`: whether the stop shortcut works, asked before each permit sheet names it.
    public init(surface: CardSurface, stopKey: @escaping @MainActor @Sendable () -> Bool = { true }) {
        self.surface = surface
        self.stopKey = stopKey
    }

    public func askPermit(_ p: PermitProposal) async -> PermitProposal? {
        await ask(Self.prompt(p, stopKeyWorks: await stopKey())) == 0 ? p : nil
    }

    public func askStep(_ card: StepCard) async -> StepChoice {
        switch await ask(Self.prompt(card)) {
        case 0?: return .allowOnce
        case 1?: return .skip
        default: return .stop
        }
    }

    public func paused(_ reason: PauseReason) async -> PauseChoice {
        await ask(Self.prompt(reason)) == 0 ? .resume : .stop
    }

    public func cancelOpenPrompts() {
        let surface = self.surface
        Task { @MainActor in surface.closeAll() }
    }

    private func ask(_ prompt: CardPrompt) async -> Int? {
        let surface = self.surface
        return await withCheckedContinuation { (done: CheckedContinuation<Int?, Never>) in
            let once = Once(done)
            Task { @MainActor in
                surface.show(prompt) { once.resume($0) }
            }
        }
    }

    public static func prompt(_ p: PermitProposal, stopKeyWorks: Bool = true) -> CardPrompt {
        var text = ""
        if p.tainted { text += "Proposed after Heron read outside content.\n\n" }
        text += "Goal (model text): \(p.goal)\n\nTyping: \(p.allowTyping ? "allowed" : "not allowed") · Up to \(p.maxSteps) steps · \(p.minutes) minutes.\n\nHeron acts without moving your pointer. " + (stopKeyWorks ? "Press ⌃⌥⌘. to stop." : "The ⌃⌥⌘. keys aren't available. Use the Stop button at the top of the screen.")
        return CardPrompt(title: "Let Heron drive \(p.apps.joined(separator: ", "))?", detail: text, buttons: ["Start driving", "Cancel"])
    }

    public static func prompt(_ card: StepCard) -> CardPrompt {
        let what: String
        switch card.reason {
        case let .irreversible(role, title): what = "\(role.replacingOccurrences(of: "AX", with: "")) “\(title)”. This can send, delete or change something."
        case .irreversibleKey(let key): what = "Press \(key). This can send or delete something."
        case let .unresolvedTarget(x, y): what = "Click at \(Int(x)), \(Int(y)), where there's no element Heron can read."
        case .needsPointer(let detail): what = "Heron needs to use your pointer or keyboard for this step: \(detail)."
        case .bringToFront(let app): what = "Bring \(app) to the front."
        }
        return CardPrompt(title: "Heron wants to act in \(card.app)",
                          detail: "Window: \(card.window)\n\n\(what)" + (card.modelReason.map { "\n\nModel's reason: \($0)" } ?? ""),
                          buttons: ["Allow once", "Skip", "Stop driving"])
    }

    public static func prompt(_ reason: PauseReason) -> CardPrompt {
        let title: String
        switch reason {
        case .ownerInput: title = "Paused, you took over"
        case .systemPrompt(let app): title = "Paused while \(app) is asking for something"
        case .windowLeftDisplay:
            return CardPrompt(title: "Heron's window isn't on its display", detail: "Move back puts it on the display you gave Heron.", buttons: ["Move back", "Stop"])
        }
        return CardPrompt(title: title, detail: "", buttons: ["Resume", "Stop"])
    }
}

/// Resumes a continuation once; a surface that answers twice can't crash the driver.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done: CheckedContinuation<Int?, Never>?

    init(_ done: CheckedContinuation<Int?, Never>) { self.done = done }

    func resume(_ value: Int?) {
        lock.lock()
        let pending = done
        done = nil
        lock.unlock()
        pending?.resume(returning: value)
    }
}
