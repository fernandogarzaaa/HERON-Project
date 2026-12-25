#if os(iOS)
import HeronGlance
import SwiftUI

/// Everything behind the characters, painted flat: sky, hills and water. It is decoration, so VoiceOver passes it by.
struct LakeBackdrop: View {
    let sky: LakeSky
    let still: Bool
    /// How far the camera has moved sideways, read for each picture.
    let pan: @MainActor () -> Double
    /// The camera is on its way. The hills then keep the pace of the characters, or they would lag behind them.
    var moves: @MainActor () -> Bool = { false }
    @Environment(\.scenePhase) private var phase

    /// The horizon, in parts of the height. The 3D camera looks down by as much (`LakeLens`).
    private static let horizon = (1 - tan(Double(LakeLens.lift)) / tan(Double(LakeLens.half))) / 2

    var body: some View {
        TimelineView(.animation(minimumInterval: moves() ? 1.0 / 60 : 1.0 / 30, paused: still || phase != .active)) { context in
            let painter = LakePainter(sky: sky, t: still ? 0 : context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 100_000), pan: pan(), horizon: Self.horizon)
            Canvas { ctx, size in painter.draw(ctx, size) }
        }
        .accessibilityHidden(true)
    }
}
#endif
