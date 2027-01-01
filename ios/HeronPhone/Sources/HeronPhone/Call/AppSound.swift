#if os(iOS)
import AVFoundation

/// The phone gives the whole app one audio session. Whoever took it last has it, and only they switch it off.
enum AppSound {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var owner: ObjectIdentifier?
    nonisolated(unsafe) private static var lost: (@Sendable () -> Void)?

    static var isFree: Bool { lock.withLock { owner == nil } }

    /// `lost` is called when somebody else takes the sound.
    static func take(_ who: AnyObject, lost: @escaping @Sendable () -> Void, onlyIfFree: Bool = false, _ open: () throws -> Void) throws {
        let before = try lock.withLock { () -> (@Sendable () -> Void)? in
            if onlyIfFree, owner != nil { throw LinkError.refused("Finish using audio, then try voice practice again.") }
            let before = owner == ObjectIdentifier(who) ? nil : self.lost
            (owner, self.lost) = (ObjectIdentifier(who), lost)
            do { try open() } catch {
                (owner, self.lost) = (nil, nil)
                before?()
                throw error
            }
            return before
        }
        before?()
    }

    static func release(_ who: AnyObject, _ close: () -> Void = { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }) {
        lock.withLock {
            guard owner == ObjectIdentifier(who) else { return }
            (owner, lost) = (nil, nil)
            close()
        }
    }
}
#endif
