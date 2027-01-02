import SwiftUI

// macOS draws the words of its own buttons, menus and pop-ups at 13 points, whatever font surrounds them. Only a font on the
// label itself changes that, a segmented control takes none at all, and before macOS 27 neither does a menu or a pop-up. These
// follow Settings › Appearance › Text size, and up to the standard size they are exactly macOS's own. On iPhone they always are
// the system's.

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

/// A native menu whose title follows the text size. A menu that shows only a symbol can stay a plain `Menu`.
public struct HMenu<Words: View, Content: View>: View {
    private let bare: Bool
    private let content: Content
    private let words: Words

    /// `bare` is a title without a button around it, macOS's `borderlessButton`.
    public init(bare: Bool = false, @ViewBuilder content: () -> Content, @ViewBuilder label: () -> Words) {
        self.bare = bare
        self.content = content()
        words = label()
    }

    public var body: some View {
        #if os(macOS)
        if MenuFace.isNeeded {
            menu.menuStyle(.button).buttonStyle(MenuFace(symbol: "chevron.down", bare: bare)).menuIndicator(.hidden)
        } else if bare {
            menu.menuStyle(.borderlessButton)
        } else { menu }
        #else
        menu
        #endif
    }

    private var menu: some View { Menu { content } label: { words.nativeWords() } }
}

public extension HMenu where Words == NativeTitle {
    init(_ words: String, bare: Bool = false, @ViewBuilder content: () -> Content) {
        self.init(bare: bare, content: content) { NativeTitle(text: words) }
    }
}

/// A `Picker` whose choices follow the text size. For choices side by side use `HSegments`, for a list of them `HRadios`.
/// Every choice needs a `tag`. The title is what VoiceOver says, also with `labelsHidden()`, so don't add an `accessibilityLabel`.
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
        #if os(macOS)
        // macOS 14 can't tell which choice has which tag, so there the pop-up keeps macOS's size.
        if #available(macOS 15, *), MenuFace.isNeeded {
            PopUp(title: title, selection: $selection, choices: choices)
        } else { native }
        #else
        native
        #endif
    }

    private var native: some View {
        Picker(title, selection: $selection) { Group { choices }.nativeWords() }
    }
}

/// Choices below each other, all in view. macOS gives these the font of their words.
public struct HRadios<Value: Hashable, Choices: View>: View {
    private let title: String
    @Binding private var selection: Value
    private let choices: Choices

    public init(_ title: String, selection: Binding<Value>, @ViewBuilder choices: () -> Choices) {
        self.title = title
        _selection = selection
        self.choices = choices()
    }

    public var body: some View {
        let list = Picker(title, selection: $selection) { Group { choices }.nativeWords() }
        #if os(macOS)
        list.pickerStyle(.radioGroup)
        #else
        list
        #endif
    }
}

#if os(macOS)
/// The button of a menu or a pop-up, drawn by us where macOS would keep its words small.
struct MenuFace: ButtonStyle {
    let symbol: String
    var bare = false
    @Environment(\.isEnabled) private var enabled

    static var isNeeded: Bool {
        if #available(macOS 27, *) { return false }
        return HeronText.scale > 1
    }

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.label.lineLimit(1)
            Image(systemName: symbol).font(HeronText.caption.weight(.semibold)).foregroundStyle(.secondary).accessibilityHidden(true)
        }
        .font(HeronText.body)
        .foregroundStyle(.primary)
        .padding(.horizontal, bare ? 0 : 10)
        .padding(.vertical, bare ? 0 : 5)
        .background(Color.primary.opacity(bare ? 0 : configuration.isPressed ? 0.16 : 0.09), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .opacity(enabled ? 1 : 0.45)
        .contentShape(Rectangle())
    }
}

/// A pop-up that shows the chosen one of its choices.
@available(macOS 15, *)
private struct PopUp<Value: Hashable, Choices: View>: View {
    let title: String
    @Binding var selection: Value
    let choices: Choices

    var body: some View {
        LabeledContent {
            Menu {
                Picker(title, selection: $selection) { choices }.pickerStyle(.inline).labelsHidden()
            } label: {
                Group(subviews: choices) { all in
                    ForEach(all) { choice in
                        if let tag = choice.containerValues.tag(for: Value.self), tag == selection { choice }
                    }
                }
            }
            .menuStyle(.button)
            .buttonStyle(MenuFace(symbol: "chevron.up.chevron.down"))
            .menuIndicator(.hidden)
            // VoiceOver says what it is for and what is chosen. A label set from outside would replace the choice.
            .accessibilityLabel { choice in
                Text(verbatim: title)
                choice
            }
        } label: { Text(verbatim: title).nativeWords() }
    }
}
#endif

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
