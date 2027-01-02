#if os(iOS)
import SwiftUI

/// A call, face to face. The character behind it is the one on the lake.
struct CallView: View {
    let call: PhoneCall
    /// How many questions the agent has on this phone's screen.
    let needs: Int
    let answer: () -> Void
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 2) {
                Text(call.name).font(.title2.weight(.bold))
                if call.isOn { Text(call.startedAt, style: .timer).monospacedDigit() }
                if call.isOn, call.knowsOwner { Label("Knows it's you", systemImage: "checkmark.seal.fill").font(.footnote.weight(.medium)) }
            }
            .shadow(color: .black.opacity(0.5), radius: 4, y: 1)
            .padding(.top, 8)
            .accessibilityElement(children: .combine)
            Spacer()
            if let card = call.card {
                CallCardView(card: card, look: .call) { withAnimation(.snappy) { call.card = nil } }
                    .id(card)
                    .transition(still ? .opacity : .asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .opacity))
                    .padding(.bottom, 14)
            }
            // What is said gets its lines before the empty space above takes any, so large text wraps and is not cut.
            words.padding(.bottom, 16).layoutPriority(1)
            if needs > 0 {
                Button { answer() } label: { Label("\(call.name) needs your answer", systemImage: "exclamationmark") }
                    .fontWeight(.bold).padding(.horizontal, 18).frame(minHeight: 46)
                    .foregroundStyle(Color(hex: 0x2B1F00)).background(Color(hex: 0xEDB92B), in: .capsule).padding(.bottom, 16)
            }
            HStack(alignment: .top, spacing: 26) {
                key(call.isMuted ? "mic.slash.fill" : "mic.fill", "Mute", on: call.isMuted) { call.setMuted(!call.isMuted) }
                    .accessibilityAddTraits(call.isMuted ? .isSelected : [])
                key("phone.down.fill", "End", back: Color(hex: 0xD32F26)) { call.hangUp() }
                key("arrow.down.right.and.arrow.up.left", "Make small") { call.isSmall = true }
            }
        }
        .padding(.horizontal, 22).padding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(.white)
        .animation(.snappy, value: call.card)
        .onChange(of: call.card) { _, card in
            if let card { UIAccessibility.post(notification: .announcement, argument: "\(call.name) shows \(card.title)") }
        }
        .background {
            let dark = Color(hex: 0x2A1C12)
            LinearGradient(stops: [.init(color: dark.opacity(0.58), location: 0), .init(color: .clear, location: 0.22), .init(color: .clear, location: 0.55), .init(color: dark.opacity(0.84), location: 1)], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea().allowsHitTesting(false)
        }
    }

    /// The last two things that were said, and what is being said now.
    private var words: some View {
        VStack(spacing: 8) {
            ForEach(call.lines.suffix(call.hearing.isEmpty ? 2 : 1)) { line in said(line.text, mine: line.mine) }
            if !call.hearing.isEmpty { said(call.hearing, mine: true) }
            if let note = call.note { Text(note).font(.callout) }
            Text(doing).font(.subheadline.weight(.medium)).opacity(0.85)
        }
        .multilineTextAlignment(.center)
    }

    private func said(_ text: String, mine: Bool) -> some View {
        // Of a long answer the end is shown, which is what is being said.
        Text(mine ? "You: \(text)" : text.count > 220 ? "…\(text.suffix(220))" : text)
            .font(mine ? .callout : .title3).opacity(mine ? 0.85 : 1)
    }

    private var doing: String {
        switch call.phase {
        case .connecting: "Calling"
        case .listening: "Listening"
        case .hearing: "Hearing you"
        case .thinking: "Thinking"
        case .speaking: "Speaking"
        case .muted: "Your microphone is off"
        }
    }

    private func key(_ symbol: String, _ label: String, on: Bool = false, back: Color = .white.opacity(0.22), action: @escaping () -> Void) -> some View {
        Button {
            Buzz.tap()
            action()
        } label: {
            VStack(spacing: 5) {
                Image(systemName: symbol).font(.title2).frame(width: 64, height: 64).fixedPlace().foregroundStyle(on ? Color(hex: 0x17293A) : .white).background(on ? .white : back, in: .circle)
                Text(label).font(.footnote)
            }
            .frame(width: 76)
        }
    }
}
#endif
