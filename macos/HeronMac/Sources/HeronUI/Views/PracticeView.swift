import HeronAvatar
import HeronPractice
import HeronVisit
import SwiftUI
import HeronText

struct PracticeView: View {
    let model: AppModel
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.heronSnapshotMode) private var snapshotMode
    @Environment(\.heronTheme) private var theme
    @State private var showingCast = false

    var body: some View {
        VStack(spacing: 8) {
            if !model.practice.isActive && !snapshotMode && AvatarPicture.canDraw {
                PracticeCastButton(look: model.practice.castPreviewPerson?.look, isPresented: $showingCast)
                    .frame(maxWidth: 760, alignment: .trailing)
                    .padding(.horizontal).padding(.top, Spacing.s3)
            }
            if model.practice.isActive, case .stopped = model.coreStatus, let restart = model.restartCore {
                Button(words: "Restart the core", action: restart)
            }
            if model.practice.isVoice {
                if let warning = model.voice.echoLine { Text(warning).font(HeronFont.callout) }
                if model.audio.fallbackReason != nil {
                    Label("Using the Mac’s voice for this line.", systemImage: "speaker.wave.2").font(HeronFont.callout)
                }
            }
            if !model.practice.isActive && !snapshotMode {
                LivePracticeEntry(model: model)
            }
            PracticeRoomView(store: model.practice, portrait: PracticePartnerStage.portrait(for:)) { person in
                if snapshotMode || !AvatarPicture.canDraw {
                    if let image = PracticePartnerStage.portrait(for: person.look) {
                        image.resizable().interpolation(.high).scaledToFill()
                            .frame(width: 152, height: 152)
                            .clipShape(Circle())
                    } else {
                        AgentPortrait(look: person.look, size: 152)
                    }
                } else {
                    PracticePartnerStage(wardrobe: StageWardrobe(look: person.look, finish: .matte), still: still || showingCast) {
                        model.practice.mouthLevel
                    }
                }
            }
        }
        .onChange(of: model.practice.isActive) { if model.practice.isActive { showingCast = false } }
        .tint(theme.accent)
        .background(theme.surface)
    }
}
