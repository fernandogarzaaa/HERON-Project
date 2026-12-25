#if os(iOS)
import HeronGlance
import HeronPlaces
import SwiftUI

/// The painted part of a place that isn't the plain lake. It is decoration, so VoiceOver passes it by.
struct PlaceBackdrop: View {
    let place: HeronPlace
    let sky: LakeSky
    let still: Bool
    /// How far the camera has moved sideways, read for each picture.
    let pan: @MainActor () -> Double
    let moves: @MainActor () -> Bool
    @Environment(\.scenePhase) private var phase

    var body: some View {
        TimelineView(.animation(minimumInterval: moves() ? 1.0 / 60 : 1.0 / 30, paused: still || phase != .active)) { context in
            let painter = PlacePainter(place, hour: sky.rawValue, t: still ? 0 : context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 100_000), pan: pan(), horizon: LakeBackdrop.horizon)
            Canvas { ctx, size in painter.draw(ctx, size) }
        }
        .accessibilityHidden(true)
    }
}
#endif
