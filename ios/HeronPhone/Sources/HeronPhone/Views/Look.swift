#if os(iOS)
#if !HERON_SHARE_EXTENSION
import HeronAvatar
#endif
import SwiftUI

/// Heron's colours, copied by hand from docs/designs/heron-mac-visual/tokens.json (Dusk). Gold is only for
/// "waiting for you", violet only for something that came from outside.
enum Look {
    static let window = pair(0xFFFFFF, 0x1E1916)
    static let raised = pair(0xF4F0EC, 0x28211D)
    static let hairline = pair(0xE2DBD5, 0x3A302A)
    static let ink = pair(0x221C19, 0xEEE8E3)
    static let ink2 = pair(0x58504A, 0xB9AEA6)
    static let accent = pair(0x0A64D8, 0x4FA3FF)
    static let onAccent = pair(0xFFFFFF, 0x071A33)
    static let waiting = pair(0x7A5500, 0xEDB92B)
    static let waitingMark = pair(0xC98F00, 0xEDB92B)
    static let outside = pair(0x5E4B8B, 0xBBA8E6)
    static let outsideSoft = pair(0xECE7F5, 0x271F38)
    static let danger = pair(0xA8261D, 0xF08A80)
    static let dangerSoft = pair(0xFBE3E0, 0x3B1D1A)
    static let ok = pair(0x24704F, 0x6EC49C)

    private static func pair(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(uiColor: UIColor { UIColor(Color(hex: $0.userInterfaceStyle == .dark ? dark : light)) })
    }

    static let title = Font.system(.largeTitle, design: .serif, weight: .semibold)
    static let panelTitle = Font.system(.title, design: .serif, weight: .semibold)
    static let paper = Color(hex: 0xFFFDF8)
    static let pin = Color(hex: 0xCC7650)
}

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

/// Heron says a lot in small print, so its words are one step larger than iOS would make them. The steps above the usual ones
/// and the sizes somebody chose below the usual one are left as they are.
extension DynamicTypeSize {
    var comfortable: DynamicTypeSize {
        switch self {
        case .large: .xLarge
        case .xLarge: .xxLarge
        case .xxLarge: .xxxLarge
        default: self
        }
    }

    /// From here on, words no longer fit beside each other as they do at the usual sizes.
    var isLarge: Bool { self >= .xxxLarge }
}

extension UIContentSizeCategory {
    /// The same step, for words that are measured before they are drawn.
    var comfortable: UIContentSizeCategory {
        switch self {
        case .large: .extraLarge
        case .extraLarge: .extraExtraLarge
        case .extraExtraLarge: .extraExtraExtraLarge
        default: self
        }
    }
}

private struct ComfortableText: ViewModifier {
    @Environment(\.dynamicTypeSize) private var chosen
    func body(content: Content) -> some View { content.dynamicTypeSize(chosen.comfortable) }
}

extension View {
    /// Once, around everything a window shows. Twice would make the words two steps larger.
    func comfortableText() -> some View { modifier(ComfortableText()) }

    /// For a sign inside a button or tile of a fixed size. It grows with the words until it would leave its place.
    func fixedPlace() -> some View { dynamicTypeSize(...DynamicTypeSize.xxxLarge) }

    /// As many lines as a list has room for. Large words need more of them to say the same.
    func lines(_ most: Int) -> some View { modifier(Lines(most: most)) }
}

extension EnvironmentValues {
    /// Whether a wide button grows to the height of the one beside it.
    @Entry var fillsHeight = false
}

private struct Lines: ViewModifier {
    let most: Int
    @Environment(\.dynamicTypeSize) private var size
    func body(content: Content) -> some View { content.lineLimit(size.isLarge ? most * 3 : most) }
}

/// The app's name as the owner sees it. It is set once, in Signing.xcconfig.
enum AppName {
    static let text = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Heron"
}

/// The pages Apple wants within reach in the app.
#if !HERON_SHARE_EXTENSION
enum Web {
    static let privacy = URL(string: "https://fernandogarzaaa.github.io/HERON-Project/privacy.html")!
    static let help = URL(string: "https://fernandogarzaaa.github.io/HERON-Project/support.html")!
}

/// An agent's face, as a still picture.
struct Face: View {
    let look: AgentLook
    var size = 36.0

    var body: some View {
        AvatarStill(look: look, framing: .portrait, pixels: Int(size * 3))
            .frame(width: size, height: size)
            .background(Look.raised, in: .circle)
            .clipShape(.circle)
            .accessibilityHidden(true)
    }
}

/// The main button, and the quiet one beside it.
#endif
struct WideButton: ButtonStyle {
    var quiet = false
    @Environment(\.fillsHeight) private var fillsHeight
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold)).multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, minHeight: 38, maxHeight: fillsHeight ? .infinity : nil)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .foregroundStyle(quiet ? Look.ink : Look.onAccent)
            .background(quiet ? Look.window : Look.accent, in: .rect(cornerRadius: 14))
            .overlay { if quiet { RoundedRectangle(cornerRadius: 14).stroke(Look.hairline) } }
            .opacity(!enabled ? 0.45 : configuration.isPressed ? 0.75 : 1)
    }
}

/// Text with the simple marks a reply uses. Blocks of code stand apart.
#if !HERON_SHARE_EXTENSION
struct ReplyText: View {
    let text: String
    @State private var link: URL?

    var body: some View {
        // Every second piece between ``` marks is code; its first line may name the language.
        let parts = text.components(separatedBy: "```")
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(parts.enumerated()), id: \.offset) { i, part in
                if i % 2 == 1 {
                    let lines = part.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
                    CodeBox(text: lines.count > 1 ? String(lines[1]) : part)
                } else {
                    let plain = part.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !plain.isEmpty {
                        Text((try? AttributedString(markdown: plain, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(plain))
                    }
                }
            }
        }
        .textSelection(.enabled)
        // A link in a reply opens a web page and nothing else.
        .environment(\.openURL, OpenURLAction { url in
            if ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host() != nil { link = url }
            return .handled
        })
        .modifier(OpenQuestion(link: $link))
    }
}

/// Opens a web page an agent brought, and only after the owner saw which site it is.
struct OpenQuestion: ViewModifier {
    @Binding var link: URL?

    func body(content: Content) -> some View {
        content.alert("Open this website?", isPresented: Binding { link != nil } set: { if !$0 { link = nil } }, presenting: link) { url in
            Button("Open \(url.host() ?? "")") { UIApplication.running?.open(url) }
            Button("Cancel", role: .cancel) {}
        } message: { url in Text(url.absoluteString.prefix(300)) }
    }
}

struct CodeBox: View {
    let text: String
    /// Break long lines instead of scrolling sideways, so nothing is out of sight.
    var wraps = false

    var body: some View {
        Group {
            if wraps { words.frame(maxWidth: .infinity, alignment: .leading) } else { ScrollView(.horizontal, showsIndicators: false) { words } }
        }
        .background(Look.raised, in: .rect(cornerRadius: 12))
    }

    private var words: some View { Text(text.trimmingCharacters(in: .newlines)).font(.footnote.monospaced()).padding(12) }
}
#endif
#endif
