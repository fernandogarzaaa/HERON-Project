#if os(iOS) || os(macOS)
import Foundation
import HeronAvatar

struct CastMember: Identifiable, Sendable {
    let id: StudioPartner
    let look: AgentLook
    static let all: [Self] = AgentLook.bodies.compactMap { body in
        var look = AgentLook()
        look.body = body
        guard let partner = StudioPartner(look) else { return nil }
        return Self(id: partner, look: look)
    }.sorted { $0.id.rawValue < $1.id.rawValue }
}

enum CastMotion: String, CaseIterable {
    case listen = "Listen", speak = "Speak", turn = "Turn"
}

struct CastPreview {
    let motion: CastMotion
    private var elapsed: Float = 0
    private var performance = PracticePerformance()

    init(_ motion: CastMotion) { self.motion = motion }

    mutating func advance(_ seconds: Float, still: Bool) -> PracticePerformance.Pose {
        guard !still, seconds.isFinite, seconds >= 0, seconds <= 1 else {
            self = Self(motion)
            return .neutral
        }
        elapsed = (elapsed + seconds).truncatingRemainder(dividingBy: 12)
        let cycle = elapsed.truncatingRemainder(dividingBy: 2)
        let sound: Float = motion == .speak && cycle < 1.55 ? 0.49 + 0.39 * sin(8 * .pi * cycle) : 0
        var pose = performance.step(seconds, still: false, level: sound)
        if motion == .turn { pose.turn = 0.29 * sin(.pi * elapsed / 2) }
        return pose
    }
}
#endif
