import Foundation
import Observation
import HeronCore

/// Why Talk did not start. The microphone and speech recognition are asked for on this Mac only.
public enum TalkBlock: Equatable, Sendable {
    case microphoneDenied
    case speechDenied
    case speechUnavailable

    public var message: String {
        switch self {
        case .microphoneDenied:
            "Heron can't use the microphone. Turn it on in System Settings. Audio stays in memory and is not saved."
        case .speechDenied:
            "Heron can't use speech recognition. Turn it on in System Settings. What you say is turned into text on this Mac."
        case .speechUnavailable:
            "Speech recognition on this Mac isn't available, so Talk stays off. Nothing was recorded."
        }
    }

    public var settingsURL: URL? {
        switch self {
        case .microphoneDenied:
            URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
        case .speechDenied:
            URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_SpeechRecognition")
        case .speechUnavailable:
            nil
        }
    }

    public var actionTitle: String? {
        switch self {
        case .microphoneDenied, .speechDenied: "System Settings"
        case .speechUnavailable: nil
        }
    }
}

public enum TalkReadiness: Equatable, Sendable {
    case ready
    case microphoneDenied
    case speechDenied
    case speechUnavailable
}

public protocol TalkCapture: Sendable {
    func prepare() async -> TalkReadiness
    /// Start listening. `onUtterance` is a finished phrase. The capture keeps audio in memory and writes no file.
    func start(onUtterance: @escaping @Sendable (String) -> Void) throws
    func stop()
}

/// Talk: the button, the hotkey, the microphone indicator, and the rule that speech never approves.
@MainActor
@Observable
public final class VoiceStore {
    public private(set) var microphoneIsOn = false
    public private(set) var block: TalkBlock?
    public private(set) var session = LiveVoiceSession()
    /// The last words that were dropped because an approval card was on screen.
    public private(set) var ignoredUtterance: String?

    private let capture: any TalkCapture
    private let utterances = UtteranceBox()
    /// Wired by the app to the open conversation. Speech is delivered here and nowhere else.
    public var onUtterance: (@MainActor (String) async -> Void)? {
        get { utterances.handler }
        set { utterances.handler = newValue }
    }

    public init(capture: any TalkCapture = SystemTalkCapture()) {
        self.capture = capture
    }

    public func toggle() async {
        if microphoneIsOn {
            end()
            return
        }
        switch await capture.prepare() {
        case .ready:
            do {
                let utterances = utterances
                try capture.start { words in
                    Task { @MainActor in await utterances.handler?(words) }
                }
                _ = session.toggle()
                microphoneIsOn = session.isOpen
                block = nil
            } catch {
                end()
                block = .speechUnavailable
            }
        case .microphoneDenied:
            end()
            block = .microphoneDenied
        case .speechDenied:
            end()
            block = .speechDenied
        case .speechUnavailable:
            end()
            block = .speechUnavailable
        }
    }

    public func dismissBlock() { block = nil }

    /// A finished utterance. While an approval card is up, "yes" and "approve" change nothing.
    public func apply(_ words: String, chat: ChatStore) async {
        let waiting = chat.liveApproval != nil
        let turn = LiveVoiceSession.interpret(words, approvalWaiting: waiting)
        guard turn.send else {
            ignoredUtterance = turn.words
            return
        }
        ignoredUtterance = nil
        await chat.send(turn.words)
    }

    private func end() {
        capture.stop()
        if session.isOpen { _ = session.toggle() }
        microphoneIsOn = false
    }
}

/// The capture callback is not on the main actor. The box is the only thing it holds.
private final class UtteranceBox: @unchecked Sendable {
    var handler: (@MainActor (String) async -> Void)?
}
