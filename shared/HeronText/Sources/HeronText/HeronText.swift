import Observation
import SwiftUI

/// Heron's text styles. On iPhone they are the system's, which follow the text size chosen in iOS Settings.
///
/// A Mac has no such setting for other apps, and `dynamicTypeSize` changes nothing there: `.callout` is 12 points and
/// `.caption` 10, whatever anyone chooses. So on the Mac these are sizes of our own, a little larger than the system's, times
/// the Text size in Heron's Settings. Use these instead of `.callout` and the like, or the words stay small for good.
public enum HeronText {
    public enum Style: CaseIterable, Sendable {
        case largeTitle, title, title2, title3, headline, body, callout, subheadline, footnote, caption
    }

    /// The Mac's size in points at the standard text size.
    public static func points(_ style: Style) -> CGFloat {
        switch style {
        case .largeTitle: 28
        case .title: 24
        case .title2: 19
        case .title3: 17
        case .headline, .body: 14
        case .callout: 13
        case .subheadline, .footnote, .caption: 12
        }
    }

    /// Nothing that is meant to be read is smaller than this on the Mac, whatever size is chosen.
    public static let smallest: CGFloat = 11

    /// `points` at the chosen text size.
    public static func scaled(_ points: CGFloat) -> CGFloat { max(smallest, points * scale) }

    /// A symbol drawn inside a box of its own, such as a checkbox tick or an avatar's badge or letter. It grows with the
    /// chosen text size and has no floor, because it is sized to its box and not read as words.
    public static func symbol(_ points: CGFloat, weight: Font.Weight? = nil, design: Font.Design? = nil) -> Font {
        .system(size: points * scale, weight: weight, design: design)
    }

    /// The room for a column or a panel that was measured for the standard size. It never gets narrower.
    public static func room(_ width: CGFloat) -> CGFloat { (width * max(1, scale)).rounded(.up) }

    /// The chosen text size, 1 at the standard one. A view that used any of these fonts in its body is drawn again when this changes.
    public static var scale: CGFloat {
        get { Chosen.shared.scale }
        set { if Chosen.shared.scale != newValue { Chosen.shared.scale = newValue } }
    }

    public static func font(_ style: Style, design: Font.Design? = nil, weight: Font.Weight? = nil) -> Font {
        #if os(macOS)
        .system(size: scaled(points(style)), weight: weight ?? (style == .headline ? .semibold : .regular), design: design)
        #else
        .system(style.system, design: design, weight: weight)
        #endif
    }

    public static var largeTitle: Font { font(.largeTitle) }
    public static var title: Font { font(.title) }
    public static var title2: Font { font(.title2) }
    public static var title3: Font { font(.title3) }
    public static var headline: Font { font(.headline) }
    public static var body: Font { font(.body) }
    public static var callout: Font { font(.callout) }
    public static var subheadline: Font { font(.subheadline) }
    public static var footnote: Font { font(.footnote) }
    public static var caption: Font { font(.caption) }

    /// Written on the main thread only, by Heron's display preferences.
    @Observable
    final class Chosen: @unchecked Sendable {
        static let shared = Chosen()
        var scale: CGFloat = 1
    }
}

extension HeronText.Style {
    var system: Font.TextStyle {
        switch self {
        case .largeTitle: .largeTitle
        case .title: .title
        case .title2: .title2
        case .title3: .title3
        case .headline: .headline
        case .body: .body
        case .callout: .callout
        case .subheadline: .subheadline
        case .footnote: .footnote
        case .caption: .caption
        }
    }
}
