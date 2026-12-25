import Foundation
import LocalAuthentication

/// Whether the Mac's owner is the one asking: Touch ID, an Apple Watch or the login password.
public enum OwnerCheck: Sendable, Equatable {
    case confirmed
    /// The owner closed the prompt. Nothing to say about it.
    case cancelled
    case failed(String)

    /// `reason` completes the system's sentence "Heron is trying to …".
    public static func ask(_ reason: String) async -> OwnerCheck {
        let context = LAContext()
        do {
            return try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) ? .confirmed : .failed(refused)
        } catch let error as LAError where [.userCancel, .appCancel, .systemCancel].contains(error.code) {
            return .cancelled
        } catch let error as LAError where error.code == .passcodeNotSet {
            return .failed("This Mac has no login password, so Heron can't check that it's you. Set one in System Settings first.")
        } catch {
            return .failed(refused)
        }
    }

    private static let refused = "The Mac couldn't confirm that it's you, so nothing changed."
}
