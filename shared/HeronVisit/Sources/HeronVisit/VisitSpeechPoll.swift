import Foundation

/// The visit-stage beak follows call amplitude. The 33 ms poll runs only while a call is live.
public enum VisitSpeechPoll {
    public static let intervalMs = 33

    public static func shouldPoll(callIsOn: Bool) -> Bool { callIsOn }

    public static func amplitude(callIsOn: Bool, visitUsesReality: Bool, level: @autoclosure () -> Float) -> Float {
        guard shouldPoll(callIsOn: callIsOn), visitUsesReality else { return 0 }
        return min(1, max(0, level()))
    }
}
