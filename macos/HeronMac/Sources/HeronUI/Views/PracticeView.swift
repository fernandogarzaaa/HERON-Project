import HeronAvatar
import HeronPractice
import HeronVisit
import SwiftUI

struct PracticeView: View {
    let model: AppModel
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.heronSnapshotMode) private var snapshotMode
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(spacing: 8) {
            if model.practice.isActive, case .stopped = model.coreStatus, let restart = model.restartCore {
                Button("Restart the core", action: restart)
            }
            if model.practice.isVoice {
                if let warning = model.voice.echoLine { Text(warning).font(.callout) }
                if model.audio.fallbackReason != nil {
                    Label("Using the Mac’s voice for this line.", systemImage: "speaker.wave.2").font(.callout)
                }
            }
            PracticeRoomView(store: model.practice) { person in
                if snapshotMode || !AvatarPicture.canDraw {
                    AgentPortrait(look: person.look, size: 152)
                } else {
                    MacVisitStage(visit: VisitPlace(kind: .office, id: "lakeside"),
                                  wardrobe: StageWardrobe(look: person.look, finish: .matte), still: still,
                                  practiceVoice: { model.practice.mouthLevel })
                }
            }
        }
        .tint(theme.accent)
        .background(theme.surface)
    }
}
