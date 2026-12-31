import Foundation
import Observation

/// The share sheet: what another app handed over, the owner's words with it, and how sending it goes.
@MainActor
@Observable
public final class ShareModel {
    public enum Phase: Equatable, Sendable {
        case reading, ready
        /// Whether these companies' AI may read it.
        case asks([String])
        case sending, sent
        /// The computer doesn't answer. It can wait here.
        case away
        case kept
        /// There is nothing to be done from here.
        case stuck(String)
    }

    public private(set) var phase = Phase.reading
    public private(set) var links: [URL] = []
    public private(set) var things: [SharedThing] = []
    /// What could not come along, and why.
    public private(set) var left: [String] = []
    /// What went wrong the last time, when it can be tried again.
    public private(set) var problem: String?
    /// It stays as it is while it is on its way, so the sheet never shows other words than went out.
    public var note: String {
        get { words }
        set { if phase != .sending { words = newValue } }
    }
    private var words = ""

    /// The computer it goes to: the one the app shows.
    public let computer: Computer?
    @ObservationIgnored private let link: (any HeronLink)?
    @ObservationIgnored private let outbox: Outbox
    @ObservationIgnored private let settings: UserDefaults
    /// Made once, so that a second try is known to be the same message.
    @ObservationIgnored private var message: Outgoing?

    public init(vault: any ComputerVault = KeychainVault(), outbox: Outbox = Outbox(), settings: UserDefaults = AppGroup.settings, connect: (Computer) -> any HeronLink = { ComputerLink($0) }) {
        let paired = Result { try vault.load().first }
        let first = (try? paired.get()) ?? nil
        (self.outbox, self.settings, computer, link) = (outbox, settings, first, first.map(connect))
        switch paired {
        case .failure(let why): phase = .stuck(LinkError.describe(why))
        case .success(nil): phase = .stuck("Pair this phone with your computer first. Open the app to do that.")
        case .success: break
        }
    }

    public var isEmpty: Bool { links.isEmpty && things.isEmpty }

    /// Take in what was handed over. Whatever is over the limit stays behind, and the sheet says so.
    public func take(links: [URL], things: [SharedThing], left: [String]) {
        guard phase == .reading else { return }
        let room = SharedThing.most - min(links.count, SharedThing.most)
        (self.links, self.things, self.left) = (Array(links.prefix(SharedThing.most)), Array(things.prefix(room)), left)
        if links.count + things.count > SharedThing.most { self.left.append("Only the first \(SharedThing.most) go along.") }
        phase = isEmpty ? .stuck(left.first ?? "There is nothing here that Heron can take.") : .ready
    }

    public func send() async {
        guard phase == .ready || phase == .away, let link, let computer else { return }
        (phase, problem) = (.sending, nil)
        let message = outgoing()
        do {
            let hello = try await link.hello()
            let new = AIConsent.newAI(hello, computer: computer.id, settings)
            guard new.isEmpty else { return phase = .asks(new) }
            _ = try await link.send(message)
            phase = .sent
        } catch let away as LinkError where away == .unreachable || away == .anotherComputer {
            // Another computer may be here only for now. If Heron was set up again, waiting alone never helps.
            (phase, problem) = (.away, away == .anotherComputer ? LinkError.describe(away) : nil)
        } catch LinkError.notPaired(let why) {
            phase = .stuck(why)
        } catch {
            (phase, problem) = (.ready, LinkError.describe(error))
        }
        await link.rest()
    }

    /// The owner said yes to the companies just named.
    public func allowAI() async {
        guard case .asks(let names) = phase, let computer else { return }
        AIConsent.allowAI(names, computer: computer.id, settings)
        phase = .ready
        await send()
    }

    /// Back to the words, with nothing sent.
    public func back() {
        switch phase {
        case .asks, .away: phase = .ready
        default: break
        }
    }

    /// Leave it for the app to send.
    public func keep() {
        guard phase == .away, let computer else { return }
        do {
            try outbox.keep(outgoing(), for: computer.id)
            phase = .kept
        } catch { (phase, problem) = (.ready, LinkError.describe(error)) }
    }

    /// Changed words make it another message.
    private func outgoing() -> Outgoing {
        let now = Outgoing(note: note, links: links, things: things)
        if let message, message.text == now.text { return message }
        message = now
        return now
    }
}
