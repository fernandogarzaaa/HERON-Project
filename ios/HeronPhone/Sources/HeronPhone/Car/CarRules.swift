#if os(iOS)
import AVFoundation
import Speech
import UIKit

/// When a call may start from the car. Nothing can be set up or allowed there, so whatever is missing is named, to be done on
/// the iPhone after the drive.
enum CarRules {
    /// The app has been on a car's screen, so its settings are worth showing.
    static let seen = "car-seen"
    /// The owner lets calls in the car start while the iPhone is locked.
    static let whileLocked = "car-while-locked"

    /// What stands in the way before anything is tried.
    struct State {
        var isPaired: Bool
        var isLocked: Bool
        var mayWhileLocked: Bool
        var mayListen: Bool

        @MainActor
        static func now(_ model: PhoneModel) -> State {
            State(isPaired: model.chosen != nil, isLocked: UIApplication.running?.isProtectedDataAvailable != true, mayWhileLocked: UserDefaults.standard.bool(forKey: whileLocked),
                  mayListen: AVAudioApplication.shared.recordPermission == .granted && SFSpeechRecognizer.authorizationStatus() == .authorized)
        }

        /// Why no call can start, in words for a driver. Nil when one can.
        var refusal: String? {
            if !isPaired { return "Pair your computer first. Do it on your iPhone once you've parked." }
            if isLocked, !mayWhileLocked { return "Your iPhone is locked. Once you've parked, you can allow calls while it is locked in the app's settings." }
            if !mayListen { return "Make one call on your iPhone first, so it can ask for the microphone. Do it once you've parked." }
            return nil
        }
    }

    static let noAnswer = "Your computer doesn't answer. Check on it once you've parked."
    static let needsYes = "Your iPhone has a question about who reads what you say. Answer it there once you've parked."
}
#endif
