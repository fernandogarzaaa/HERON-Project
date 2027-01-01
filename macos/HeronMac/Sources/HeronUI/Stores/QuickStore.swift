import AppKit
import Foundation
import Observation
import HeronCore

/// The keys that call Quick Heron from any app. A short list rather than a recorder, so none of them is one macOS uses.
public enum QuickShortcut: String, CaseIterable, Sendable, Identifiable {
    case controlOptionH, optionSpace, controlShiftSpace, off
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .controlOptionH: "⌃⌥H"
        case .optionSpace: "⌥Space"
        case .controlShiftSpace: "⌃⇧Space"
        case .off: "Off"
        }
    }
}

/// What the buttons ask. The words are Heron's own; the selected text goes along as a shared document.
public enum QuickAction: Equatable, Sendable {
    case explain, improve, shorten, reply, task
    case translate(to: String)

    /// The buttons, in order. Translate has a menu of its own after these.
    public static let buttons: [QuickAction] = [.explain, .improve, .shorten, .reply, .task]

    public var title: String {
        switch self {
        case .explain: "Explain"
        case .improve: "Improve"
        case .shorten: "Shorten"
        case .reply: "Draft a reply"
        case .task: "Make a task"
        case .translate(let language): "Translate to \(language)"
        }
    }

    /// The answer is a new version of the text, so it can take its place.
    public var rewrites: Bool {
        switch self {
        case .improve, .shorten, .translate: true
        case .explain, .reply, .task: false
        }
    }

    var prompt: String {
        switch self {
        case .explain: "Explain the text I selected in plain words. Keep it short."
        case .improve: "Improve the writing of the text I selected. Keep its meaning, its language and its tone. Answer with the new text only."
        case .shorten: "Make the text I selected much shorter. Keep its language and every fact that matters. Answer with the new text only."
        case .reply: "Write a reply to the text I selected, in its language. Answer with the reply only, and don't send it."
        case .task: "Add a task to my list for what the text I selected asks of me, with its due date if it gives one."
        case .translate(let language): "Translate the text I selected into \(language). Answer with the translation only."
        }
    }

    /// The owner's own languages first, then common ones.
    public static func languages(preferred: [String] = Locale.preferredLanguages) -> [String] {
        let english = Locale(identifier: "en")
        var names: [String] = []
        for id in preferred + ["en", "es", "fr", "de", "pt", "it", "ja", "zh", "ko"] {
            guard let code = Locale(identifier: id).language.languageCode?.identifier,
                  let name = english.localizedString(forLanguageCode: code), !names.contains(name) else { continue }
            names.append(name)
        }
        return names
    }
}

/// Quick Heron: the small panel a shortcut opens over any app. It has a conversation of its own, so the one open in the
/// main window stays as it is, and nothing is sent before the owner presses a button or Return.
@MainActor
@Observable
public final class QuickStore {
    public enum Replaced: Equatable, Sendable { case no, done, unsure, refused, putBack, couldNotPutBack }

    public let chat: ChatStore
    @ObservationIgnored private let source: (any QuickSource)?
    @ObservationIgnored private let preferences: DisplayPreferences

    public private(set) var isShown = false
    /// Goes up each time the panel opens, so the view puts the cursor in the box.
    public private(set) var openings = 0
    public private(set) var reading: QuickReading = .nothing
    /// The text that goes along with the first question. Nil when there is none, or the owner took it off.
    public private(set) var selection: QuickSelection?
    /// What the owner asked last, as the panel shows it.
    public private(set) var asked: String?
    public private(set) var lastAction: QuickAction?
    public private(set) var replaced: Replaced = .no
    public private(set) var isReplacing = false
    public private(set) var copied = false
    public private(set) var clipboardError: String?
    public private(set) var shortcutError: String?
    @ObservationIgnored private var isOpening = false
    /// A question is on its way to the core.
    public private(set) var isSending = false
    /// The run and the message that asked for a new version of the selected text. Only their answer can take its place:
    /// the conversation may go on in the main window.
    @ObservationIgnored private var rewrite: (run: String, message: String)?

    /// The apps the owner excluded. Nil while that isn't known, and then nothing is read.
    @ObservationIgnored var excluded: () -> [String]? = { nil }

    /// The app target shows and hides the panel, and registers the keys. `register` answers whether macOS took them.
    @ObservationIgnored public var onShown: ((Bool) -> Void)?
    @ObservationIgnored public var register: ((QuickShortcut) -> Bool)?
    /// A question was sent, so the main window's list has a new conversation.
    @ObservationIgnored var onSent: (() async -> Void)?

    public init(client: any CoreClientProtocol, preferences: DisplayPreferences, source: (any QuickSource)? = nil) {
        chat = ChatStore(client: client)
        self.preferences = preferences
        self.source = source
    }

    // MARK: The shortcut

    public var shortcut: QuickShortcut { preferences.quickShortcut }
    public var hotKeyEnabled: Bool { preferences.quickAskEnabled }

    var shortcutStatus: String {
        guard hotKeyEnabled, shortcut != .off else { return "Off" }
        return shortcutError == nil ? "On" : "Not working"
    }

    /// Registers the keys the owner chose. Called at launch and after each change.
    public func installShortcut() {
        let config = QuickAskHotKeyConfig(isEnabled: preferences.quickAskEnabled, shortcut: shortcut)
        shortcutError = QuickAskHotKey.apply(config, register: register)
    }

    public func setHotKeyEnabled(_ on: Bool) {
        preferences.quickAskEnabled = on
        installShortcut()
    }

    public func choose(_ shortcut: QuickShortcut) {
        preferences.quickShortcut = shortcut
        installShortcut()
    }

    // MARK: Opening and closing

    /// The shortcut: opens the panel, or closes it when it is open.
    public func toggle() async {
        if isShown { close() } else { await open() }
    }

    public func open() async {
        guard !isShown, !isOpening else { return }
        isOpening = true
        defer { isOpening = false }
        // A question on its way, an answer still being written, or a request waiting for the owner is shown again and
        // not thrown away.
        if !isSending, !chat.isRunning, chat.liveApproval == nil {
            startOver()
            if let source, let excluded = excluded() { reading = await source.read(excluded: excluded) }
            if case .selected(let found) = reading { selection = found }
        }
        isShown = true
        openings += 1
        onShown?(true)
    }

    /// Closing stops nothing: an answer goes on and stays in the owner's conversations.
    public func close() {
        guard isShown else { return }
        isShown = false
        onShown?(false)
    }

    /// The owner clicked somewhere else. An empty panel goes away; one with words or an answer in it stays.
    public func lostFocus() {
        if asked == nil, chat.composer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { close() }
    }

    /// Clears the panel for a new question. A reply under way goes on in its own conversation.
    public func startOver() {
        guard !isSending else { return }
        chat.startNewConversation()
        chat.composer = ""
        chat.share([])
        chat.clearRiskNoticeRequest()
        reading = .nothing
        selection = nil
        asked = nil
        lastAction = nil
        rewrite = nil
        replaced = .no
        copied = false
        clipboardError = nil
    }

    // MARK: The text

    public func removeSelection() {
        guard asked == nil else { return }
        selection = nil
        reading = .nothing
    }

    public func requestAccess() {
        source?.requestAccess()
        // macOS's request shows behind a floating panel.
        close()
    }

    /// Types password apps put beside what they copy.
    private static let secret = ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType"].map { NSPasteboard.PasteboardType($0) }

    /// Uses what the owner copied, for apps that don't say what is selected. Only ever from a click.
    public func useClipboard(_ pasteboard: NSPasteboard = .general) {
        guard asked == nil else { return }
        clipboardError = nil
        if pasteboard.availableType(from: Self.secret) != nil {
            clipboardError = "What you copied is marked as secret, so Heron didn't read it."
        } else if let text = pasteboard.string(forType: .string), let found = QuickSelection(app: "the clipboard", text: text) {
            selection = found
        } else {
            clipboardError = "There is no text on the clipboard."
        }
    }

    // MARK: Asking

    public var canAsk: Bool { chat.canSend && !isSending }

    public func ask(_ action: QuickAction) async {
        guard selection != nil, asked == nil, !isSending else { return }
        await send(action.prompt, showing: action.title, action: action)
    }

    /// Return in the box.
    public func askTyped() async {
        let words = chat.composer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, canAsk else { return }
        await send(words, showing: words, action: nil)
    }

    private func send(_ words: String, showing shown: String, action: QuickAction?) async {
        let first = asked == nil
        let typed = chat.composer
        let before = (asked, lastAction, rewrite)
        isSending = true
        rewrite = nil
        chat.clearRiskNoticeRequest()
        asked = shown
        lastAction = action
        replaced = .no
        copied = false
        chat.composer = words
        if first, let selection {
            chat.share([SharedItem(kind: .document, name: "Text from \(selection.app)", text: selection.text)])
        }
        await chat.send(title: first ? title(shown) : nil)
        isSending = false
        if chat.composerError != nil || chat.needsRiskNotice {
            // Nothing was sent. The panel goes back to where it was, with what the owner typed.
            (asked, lastAction, rewrite) = before
            chat.composer = typed
            chat.share([])
            return
        }
        if action?.rewrites == true, let run = chat.currentRunID, let message = lastQuestion { rewrite = (run, message) }
        await onSent?()
    }

    private func title(_ shown: String) -> String {
        let name = shown.count > 40 ? String(shown.prefix(40)) + "…" : shown
        guard let selection else { return name }
        return "\(name) · \(selection.app)"
    }

    // MARK: The answer

    /// Cleaned, so what the owner reads is what Copy and Replace put elsewhere.
    public var answer: String { QuickRules.cleaned(chat.messages.last { $0.role == .assistant }?.text ?? "") }
    public var answerError: ChatErrorCard? { chat.composerError ?? (asked == nil ? nil : chat.messages.last { $0.role == .assistant }?.error) }
    /// There is a whole answer to copy or use.
    public var hasAnswer: Bool { asked != nil && !isSending && !chat.isRunning && answerError == nil && !answer.isEmpty }
    public var needsSetup: Bool { chat.needsRiskNotice }

    /// The face the panel shows: this conversation's, not what Heron does elsewhere.
    public var mood: AvatarState {
        if chat.liveApproval != nil { return .awaitingApproval }
        if answerError != nil { return .error }
        guard chat.isRunning else { return .idle }
        return answer.isEmpty ? .thinking : .speaking
    }

    public func copyAnswer(to pasteboard: NSPasteboard = .general) {
        guard hasAnswer else { return }
        pasteboard.clearContents()
        copied = pasteboard.setString(answer, forType: .string)
    }

    public func copyOriginal(to pasteboard: NSPasteboard = .general) {
        guard let selection else { return }
        pasteboard.clearContents()
        pasteboard.setString(selection.text, forType: .string)
    }

    private var lastQuestion: String? { chat.messages.last { $0.role == .user }?.id }

    /// The answer on screen is the new version of the selected text, not of something asked later or elsewhere.
    private var isRewrite: Bool {
        guard hasAnswer, let rewrite else { return false }
        return rewrite.run == chat.currentRunID && rewrite.message == lastQuestion
    }

    /// It could be replaced, but the answer has line breaks and the selected text had none.
    public var addsLines: Bool {
        guard isRewrite, let selection, selection.canReplace else { return false }
        return QuickRules.addsLines(answer, over: selection.text)
    }

    public var canReplace: Bool {
        isRewrite && !isReplacing && (replaced == .no || replaced == .putBack) && selection?.canReplace == true && !addsLines
    }

    /// Puts the answer where the selected text is. Only ever from a click: Heron never does this by itself.
    public func replaceSelection() async {
        guard canReplace, let source else { return }
        let text = answer
        isReplacing = true
        defer { isReplacing = false }
        switch await source.replace(with: text) {
        case .done: replaced = .done
        case .unsure: replaced = .unsure
        case .refused: replaced = .refused
        }
    }

    public func putBack() async {
        guard replaced == .done, !isReplacing, let source else { return }
        isReplacing = true
        defer { isReplacing = false }
        replaced = await source.putBack() ? .putBack : .couldNotPutBack
    }

    // MARK: Events

    /// Only this conversation's events, and all of them while a question is on its way.
    func handle(_ event: CoreEvent) {
        if chat.isHoldingEvents || chat.accepts(event) { chat.handle(event) }
    }

    /// After the event stream lost its place.
    func resynchronize(live: [ApprovalRequest]?) async {
        guard let id = chat.currentSessionID else { return }
        await chat.open(id: id)
        if let request = live?.first(where: { $0.sessionID == id }) { chat.restore(liveApproval: request) }
    }
}
