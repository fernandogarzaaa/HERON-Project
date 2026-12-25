import HeronGlance
import HeronPush
import UserNotifications
import WidgetKit

/// Opens a sealed notification before the phone shows it. Everything shown comes from the opened box. When there is
/// none, the phone shows words of our own that only say to open Heron.
final class NotificationService: UNNotificationServiceExtension {
    private var show: ((UNNotificationContent) -> Void)?

    override func didReceive(_ request: UNNotificationRequest, withContentHandler show: @escaping (UNNotificationContent) -> Void) {
        self.show = show
        guard let box = PushNote.box(in: request.content.userInfo),
              let note = PushNote.open(box, keys: KeychainPushKeys().all())?.now(), note.isFresh() else { return show(Self.plain) }
        let content = UNMutableNotificationContent()
        content.title = note.title
        content.body = note.body
        content.threadIdentifier = note.session ?? note.kind.rawValue
        content.userInfo = ["heron-note": note.payload]
        switch note.level {
        case "time-sensitive": (content.interruptionLevel, content.sound) = (.timeSensitive, .default)
        case "passive": (content.interruptionLevel, content.sound) = (.passive, nil)
        default: (content.interruptionLevel, content.sound) = (.active, .default)
        }
        if note.kind == .call {
            content.categoryIdentifier = RingingNote.category
            content.sound = UNNotificationSound(named: UNNotificationSoundName(RingingNote.sound))
        }
        tellWidgets(note)
        show(content)
    }

    /// The numbers for the widgets. A computer that didn't count, or didn't say when, changes nothing.
    private func tellWidgets(_ note: PushNote) {
        guard let working = note.working, let waiting = note.waiting, let at = note.at, let store = GlanceStore(), var glance = store.read(),
              glance.hear(working: working, waiting: waiting, from: note.computer, at: Date(timeIntervalSince1970: at)) else { return }
        store.write(glance)
        WidgetCenter.shared.reloadAllTimelines()
    }

    override func serviceExtensionTimeWillExpire() { show?(Self.plain) }

    /// Leads nowhere, makes no sound and has no buttons.
    private static var plain: UNNotificationContent {
        let content = UNMutableNotificationContent()
        (content.title, content.body, content.interruptionLevel) = ("Heron", "Open Heron to see what's new.", .passive)
        return content
    }
}
