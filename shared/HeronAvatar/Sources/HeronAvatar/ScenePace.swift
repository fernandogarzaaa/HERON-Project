import Foundation
import QuartzCore
import SwiftUI

/// How often a moving scene takes a step. Every step is the same whole number of the screen's own pictures after the one
/// before, because the eye sees uneven steps as stutter even when there are many: 30 steps a second don't fit a screen
/// that shows 100 pictures a second, and came out as a mix of 30 and 40 milliseconds.
public enum ScenePace: Sendable {
    /// About 60 steps a second, for what fills a page or moves far.
    case smooth
    /// About 30, for something small, or where hardly anything moves.
    case calm

    /// How many of the screen's pictures one step lasts. `refresh` is the time between two of them, in seconds.
    public func pictures(refresh: CFTimeInterval, sparing: Bool = false) -> Int {
        guard refresh > 0 else { return 1 }
        let wanted: Double = self == .calm || sparing ? 30 : 60
        return max(1, Int((1 / (wanted * refresh)).rounded()))
    }

    /// Whether the next step is due, `passed` seconds after the last one. Half a picture of slack, so a screen that is a
    /// little early or late never makes one step longer than the next.
    public func isDue(passed: CFTimeInterval, refresh: CFTimeInterval, sparing: Bool = false) -> Bool {
        guard refresh > 0 else { return true }
        return passed > (Double(pictures(refresh: refresh, sparing: sparing)) - 0.5) * refresh
    }

    /// In Low Power Mode, and when the computer or phone is hot, everything keeps to the calm pace.
    public static var isSparing: Bool {
        let now = ProcessInfo.processInfo
        return now.isLowPowerModeEnabled || now.thermalState == .serious || now.thermalState == .critical
    }
}

public extension CADisplayLink {
    /// The time between two pictures on the screen it runs on.
    var refresh: CFTimeInterval {
        let now: CFTimeInterval = targetTimestamp - timestamp
        return now > 0 ? now : duration
    }
}

private struct ScenesRestKey: EnvironmentKey { static let defaultValue = false }

public extension EnvironmentValues {
    /// True under something that covers the whole page, such as a call. Scenes there hold still and cost nothing.
    var scenesRest: Bool {
        get { self[ScenesRestKey.self] }
        set { self[ScenesRestKey.self] = newValue }
    }
}
