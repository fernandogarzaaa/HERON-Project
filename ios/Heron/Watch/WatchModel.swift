import Foundation
import HeronGlance
import Observation
import WatchConnectivity
import WidgetKit

/// What the iPhone last sent. The Watch talks to the iPhone only, never to the computer.
@MainActor
@Observable
final class WatchModel: NSObject, WCSessionDelegate {
    private(set) var glance: Glance?
    /// Counts up when a picture arrives, so the screens look again.
    private(set) var pictures = 0
    nonisolated let store = GlanceStore()

    override init() {
        super.init()
        glance = store?.read()
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    /// Have the iPhone app show this question first. Answering stays there.
    func show(_ ask: Glance.Ask, from computer: String?) -> Bool {
        guard let glance, glance.computer == computer, glance.news() != .old, glance.asks.contains(ask) else { return false }
        let message = GlanceWire.Message.question(.init(need: ask.id, computer: glance.computer))
        if WCSession.default.isReachable {
            WCSession.default.sendMessage(GlanceWire.pack(message), replyHandler: nil) { _ in
                Self.later(GlanceWire.pack(message))
            }
        } else {
            Self.later(GlanceWire.pack(message))
        }
        return true
    }

    private nonisolated static func later(_ packed: [String: Any]) { WCSession.default.transferUserInfo(packed) }

    private nonisolated func hear(_ packed: [String: Any]) {
        guard case .glance(let new) = GlanceWire.open(packed), let store else { return }
        Task { @MainActor in
            if let new {
                // The two ways it comes can overtake each other.
                if let glance, glance.computer == new.computer, glance.at > new.at { return }
                store.write(new)
                store.tidy(new)
                let missing = store.missing(new)
                if !missing.isEmpty { Self.later(GlanceWire.pack(.want(missing))) }
            } else { store.clear() }
            let news = new == nil || glance.map { !$0.says(new!) } ?? true
            let old = glance.map { $0.news() == .old } ?? true
            glance = new
            if news || old { WidgetCenter.shared.reloadAllTimelines() }
        }
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) { hear(session.receivedApplicationContext) }
    nonisolated func session(_ session: WCSession, didReceiveApplicationContext context: [String: Any]) { hear(context) }
    nonisolated func session(_ session: WCSession, didReceiveUserInfo info: [String: Any]) { hear(info) }

    nonisolated func session(_ session: WCSession, didReceive file: WCSessionFile) {
        // The file is gone when this returns, so it is kept here and now.
        guard let name = file.metadata?["name"] as? String, let data = try? Data(contentsOf: file.fileURL), store?.add(data, named: name) == true else { return }
        Task { @MainActor in
            pictures += 1
            WidgetCenter.shared.reloadAllTimelines()
        }
    }
}
