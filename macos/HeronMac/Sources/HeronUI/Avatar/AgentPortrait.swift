import SwiftUI
import AppKit
import HeronAvatar
import HeronCore

private struct AgentFacesKey: EnvironmentKey { static let defaultValue = AgentFaces() }

public extension EnvironmentValues {
    /// How Heron and the saved agents look.
    var agentFaces: AgentFaces {
        get { self[AgentFacesKey.self] }
        set { self[AgentFacesKey.self] = newValue }
    }
}

/// An agent's face in a round frame, for lists. It never moves, and the agent's name stands beside it.
struct AgentPortrait: View {
    let look: AgentLook
    var size: CGFloat = 32
    @Environment(\.heronTheme) private var theme

    var body: some View {
        if let face = AvatarPicture.image(look: look, pixels: Int(size * 2), night: theme.isDark) {
            Image(decorative: face, scale: 2)
                .resizable().interpolation(.high)
                .frame(width: size, height: size)
                .background(Circle().fill(theme.raised))
                .clipShape(Circle())
                .overlay(Circle().stroke(theme.hairline, lineWidth: 1))
                .accessibilityHidden(true)
        }
    }
}
