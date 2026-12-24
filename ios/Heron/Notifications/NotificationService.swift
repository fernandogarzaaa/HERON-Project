import HeronPush
import UserNotifications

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
        show(content)
    }

    override func serviceExtensionTimeWillExpire() {
        if let plain { show?(plain) }
    }
}
