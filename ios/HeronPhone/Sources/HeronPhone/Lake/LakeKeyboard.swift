import Foundation

/// Keyboard and composer rules for the lake. Kept free of UIKit so `swift test` can run them on a Mac.
public enum LakeKeyboard {
    /// What a tap on the scene should do.
    public enum Tap: Equatable, Sendable {
        /// The keyboard was up: put it away and do nothing else.
        case dismissKeyboard
        /// A tap on the water or the sky, with the keyboard already down.
        case background
        /// A tap on someone, with the keyboard already down.
        case character(String)
    }

    /// A tap while the composer is focused only dismisses the keyboard. The drawer stays shut.
    public static func tap(who: String?, typing: Bool) -> Tap {
        if typing { return .dismissKeyboard }
        if let who { return .character(who) }
        return .background
    }

    /// How much of the screen is free above the composer, in points.
    public static func free(screen: CGFloat, foothold: CGFloat) -> CGFloat {
        max(140, foothold + 14)
    }

    /// While typing, Heron is framed in that free part so the head and hat stay above the composer.
    public static func framesHeron(typing: Bool, panelOpen: Bool, inCall: Bool) -> Bool {
        typing && !panelOpen && !inCall
    }

    /// Name pills and sails stay off while the keyboard is up, so they cannot sit on the composer.
    public static func showsMarks(typing: Bool) -> Bool { !typing }
}
