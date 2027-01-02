import SwiftUI

// macOS draws the words of its own buttons, menus and pop-ups at 13 points, whatever font surrounds them. Only a font on the
// label itself changes that, and a segmented control takes none at all. These follow Settings › Appearance › Text size, and up
// to the standard size they are exactly macOS's own. On iPhone they always are the system's.

/// The words of a control of macOS's own.
struct NativeWords: ViewModifier {
    func body(content: Content) -> some View {
        #if os(macOS)
        if HeronText.scale > 1 { content.font(HeronText.body) } else { content }
        #else
        content
        #endif
    }
}

public extension View {
    /// For the label of a native button or menu, and for the words of a `List` row.
    func nativeWords() -> some View { modifier(NativeWords()) }
}

/// The title of a native button or menu.
public struct NativeTitle: View {
    let text: String
    public var body: some View { Text(verbatim: text).nativeWords() }
}

public extension Button where Label == NativeTitle {
    /// A native button whose title follows the text size. In a menu or an alert plain `Button(_:)` is right: macOS draws those.
    init(words: String, role: ButtonRole? = nil, action: @escaping @MainActor () -> Void) {
        self.init(role: role, action: action) { NativeTitle(text: words) }
    }
}

public extension Menu where Label == NativeTitle {
    init(words: String, @ViewBuilder content: () -> Content) {
        self.init(content: content) { NativeTitle(text: words) }
    }
}

/// A `Picker` whose choices follow the text size. For choices side by side use `HSegments`.
public struct HPicker<Value: Hashable, Choices: View>: View {
    private let title: String
    @Binding private var selection: Value
    private let choices: Choices

    public init(_ title: String, selection: Binding<Value>, @ViewBuilder choices: () -> Choices) {
        self.title = title
        _selection = selection
        self.choices = choices()
    }

    public var body: some View {
        Picker(title, selection: $selection) { Group { choices }.nativeWords() }
    }
}

/// Choices side by side: macOS's segmented control, and above the standard text size one of our own with larger words.
public struct HSegments<Value: Hashable>: View {
    private let title: String
    @Binding private var selection: Value
    private let values: [Value]
    private let showsTitle: Bool
    private let name: (Value) -> String
    @Environment(\.isEnabled) private var enabled

    public init(_ title: String, selection: Binding<Value>, _ values: [Value], showsTitle: Bool = false, name: @escaping (Value) -> String) {
        self.title = title
        _selection = selection
        self.values = values
        self.showsTitle = showsTitle
        self.name = name
    }

    public var body: some View {
        if HeronText.scale <= 1 {
            if showsTitle { native } else { native.labelsHidden() }
        } else if showsTitle {
            HStack(spacing: 8) {
                Text(verbatim: title).accessibilityHidden(true)
                large
            }
        } else { large }
    }

    private var native: some View {
        Picker(title, selection: $selection) {
            ForEach(values, id: \.self) { Text(verbatim: name($0)).tag($0) }
        }
        .pickerStyle(.segmented)
    }

    /// In a row, or below each other where the words don't fit.
    private var large: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 2) { parts }.padding(2).background(Color.primary.opacity(0.07), in: Capsule())
            VStack(spacing: 2) { parts }.padding(2).background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .opacity(enabled ? 1 : 0.45)
        // VoiceOver and the keyboard's rotor meet the same control at every size.
        .accessibilityRepresentation { native }
    }

    private var parts: some View {
        ForEach(values, id: \.self) { value in
            let chosen = value == selection
            Button { selection = value } label: {
                Text(verbatim: name(value)).font(HeronText.body.weight(chosen ? .semibold : .regular)).foregroundStyle(.primary).lineLimit(1)
                    .padding(.horizontal, 12).padding(.vertical, 4)
                    // Its own width at least, so the longest name is not cut to an equal share.
                    .fixedSize()
                    .frame(maxWidth: .infinity)
                    .background(chosen ? Color.primary.opacity(0.14) : .clear, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
        }
    }
}
