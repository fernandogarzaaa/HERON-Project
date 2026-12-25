import HeronGlance
import HeronPush
import UserNotifications
import WidgetKit

/// Opens a sealed notification before the phone shows it. One that can't be opened keeps the words it
/// came with, which say only to open Heron.
final class NotificationService: UNNotificationServiceExtension {
    private var show: ((UNNotificationContent) -> Void)?
    private var plain: UNNotificationContent?

    override func didReceive(_ request: UNNotificationRequest, withContentHandler show: @escaping (UNNotificationContent) -> Void) {
        (self.show, plain) = (show, request.content)
        guard let box = PushNote.box(in: request.content.userInfo),
              let note = PushNote.open(box, keys: KeychainPushKeys().all())?.now(), note.isFresh(),
              let content = request.content.mutableCopy() as? UNMutableNotificationContent else { return show(request.content) }
        content.title = note.title
        content.body = note.body
        content.threadIdentifier = note.session ?? note.kind.rawValue
        content.userInfo = ["heron-note": note.payload]
        switch note.level {
        case "time-sensitive": content.interruptionLevel = .timeSensitive
        case "passive": (content.interruptionLevel, content.sound) = (.passive, nil)
        default: content.interruptionLevel = .active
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

    override func serviceExtensionTimeWillExpire() {
        if let plain { show?(plain) }
    }
}
