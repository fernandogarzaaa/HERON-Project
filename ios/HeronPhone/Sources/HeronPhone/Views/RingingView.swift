#if os(iOS)
import AVFoundation
import HeronPush
import SwiftUI

/// An agent calls while the app is open.
struct RingingView: View {
    let model: PhoneModel
    let ringing: Ringing
    let answer: () async -> Void
    @State private var bell = Bell()
    @State private var isTaken = false

    var body: some View {
        VStack(spacing: 10) {
            Spacer()
            Face(look: model.look(of: ringing.agentId), size: 168).accessibilityHidden(true)
            Text(ringing.name).font(.largeTitle.weight(.bold))
            Text(ringing.why).font(.title3).opacity(0.85).multilineTextAlignment(.center)
            Spacer()
            HStack(alignment: .top, spacing: 26) {
                key("phone.down.fill", "Decline", Color(hex: 0xD32F26)) { await model.endRing(.declined) }
                key("clock.fill", "In 10 minutes", .white.opacity(0.22)) { await model.endRing(.later) }
                key("phone.fill", "Answer", Color(hex: 0x1E8A4C)) { await answer() }
            }
            .disabled(isTaken)
        }
        .padding(.horizontal, 22).padding(.bottom, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(.white)
        .background(Color(hex: 0x0B1830).opacity(0.94).ignoresSafeArea())
        .accessibilityAddTraits(.isModal)
        .onAppear {
            bell.start()
            UIAccessibility.post(notification: .announcement, argument: "\(ringing.name) is calling. \(ringing.why)")
        }
        .onDisappear { bell.stop() }
    }

    private func key(_ symbol: String, _ label: String, _ back: Color, action: @escaping () async -> Void) -> some View {
        Button {
            Buzz.tap()
            bell.stop()
            isTaken = true
            Task {
                await action()
                // It is still here when the owner has to agree to something first.
                isTaken = false
            }
        } label: {
            VStack(spacing: 6) {
                Image(systemName: symbol).font(.title2).frame(width: 70, height: 70).fixedPlace().background(back, in: .circle)
                Text(label).font(.footnote).multilineTextAlignment(.center)
            }
            .frame(width: 88)
        }
    }
}

/// The ringing inside the app. It keeps to the silent switch, leaves other sound playing, and stays quiet while the app records or speaks.
@MainActor
private final class Bell {
    private var player: AVAudioPlayer?

    func start() {
        guard player == nil, AppSound.isFree, let file = Bundle.main.url(forResource: RingingNote.sound, withExtension: nil) else { return }
        try? AVAudioSession.sharedInstance().setCategory(.ambient)
        player = try? AVAudioPlayer(contentsOf: file)
        player?.play()
    }

    func stop() {
        player?.stop()
        player = nil
    }
}
#endif
