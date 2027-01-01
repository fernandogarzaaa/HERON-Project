#if os(iOS) || os(watchOS)
import SwiftUI
import UIKit

/// Colours on the dark ground that widgets and the Watch have. Gold is only for "waiting for you".
public enum GlanceLook {
    public static let ground = Color(hex: 0x1E1916)
    public static let raised = Color(hex: 0x28211D)
    public static let ink = Color(hex: 0xEEE8E3)
    public static let ink2 = Color(hex: 0xB9AEA6)
    public static let gold = Color(hex: 0xEDB92B)
    public static let onGold = Color(hex: 0x2B1F00)
    public static let accent = Color(hex: 0x4FA3FF)
    public static let onAccent = Color(hex: 0x071A33)
    public static let deep = Color(hex: 0x0B1830)
    public static let app = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Heron"
}

/// The heron in one colour, for places that have no more.
public struct HeronGlyph: Shape {
    public init() {}

    public func path(in rect: CGRect) -> Path {
        func at(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x, y: y) }
        var legs = Path()
        legs.addLines([at(-1, 0), at(1, -24), at(-1, -48)])
        legs.addLines([at(9, 0), at(12, -23), at(9, -47)])
        var neck = Path()
        neck.move(to: at(-9, -72))
        neck.addCurve(to: at(-17, -102), control1: at(-27, -80), control2: at(-30, -93))
        neck.addCurve(to: at(-21, -127), control1: at(-5, -110), control2: at(-8, -124))
        var body = Path()
        body.move(to: at(-18, -72))
        body.addCurve(to: at(25, -77), control1: at(-16, -88), control2: at(8, -90))
        body.addCurve(to: at(55, -42), control1: at(39, -66), control2: at(49, -54))
        body.addCurve(to: at(1, -46), control1: at(38, -41), control2: at(14, -41))
        body.addCurve(to: at(-18, -72), control1: at(-11, -51), control2: at(-19, -60))
        body.closeSubpath()
        var beak = Path()
        beak.addLines([at(-24, -133), at(-64, -122.5), at(-24, -121)])
        beak.closeSubpath()
        // One outline, so where the parts meet nothing shows twice.
        let whole = body.union(legs.strokedPath(StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round)))
            .union(neck.strokedPath(StrokeStyle(lineWidth: 10, lineCap: .round)))
            .union(beak).union(beak.strokedPath(StrokeStyle(lineWidth: 2, lineJoin: .round)))
        // It was drawn in a box of 136 by 146, with its feet on zero.
        let scale = min(rect.width / 136, rect.height / 146)
        return whole.applying(CGAffineTransform(translationX: rect.midX, y: rect.midY).scaledBy(x: scale, y: scale).translatedBy(x: 0, y: 67))
    }
}

/// A picture the iPhone app drew. Nothing where it isn't there yet.
public struct GlancePicture: View {
    private let file: URL?

    public init(_ name: String?, in store: GlanceStore?) { file = name.flatMap { store?.picture($0) } }

    public var body: some View {
        if let file, let picture = UIImage(contentsOfFile: file.path) { Self.plain(Image(uiImage: picture).resizable()).scaledToFit().accessibilityHidden(true) }
    }

    /// On a tinted Home Screen or watch face it keeps its own colours.
    @ViewBuilder
    fileprivate static func plain(_ image: Image) -> some View {
        if #available(iOS 18, watchOS 11, *) { image.widgetAccentedRenderingMode(.fullColor) } else { image }
    }
}

/// A character standing by the lake in 3D, as the iPhone app drew it for the hour.
public struct GlanceScene: View {
    private let picture: UIImage
    /// Read once: a screen asks again every time it draws itself.
    private static let kept: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 4
        return cache
    }()

    /// nil until the app has drawn it; the flat lake and the cut-out picture stand in until then. `side` is the most
    /// pixels across that are wanted: a card on the Lock Screen may refuse a picture much larger than itself.
    public init?(_ figure: String?, at date: Date, in store: GlanceStore?, side: CGFloat? = nil) {
        let sky = LakeSky.at(hour: Calendar.current.component(.hour, from: date))
        guard let figure, let file = store?.picture(Glance.scenic(figure, sky)) else { return nil }
        // The file's length tells a redrawn picture from the old one. Its date would too, but reading dates needs a
        // declared reason in the App Store privacy file, and the length needs none.
        let length = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? Int
        let key = "\(file.path)|\(length ?? 0)|\(side ?? 0)" as NSString
        if let known = Self.kept.object(forKey: key) {
            picture = known
            return
        }
        guard var read = UIImage(contentsOfFile: file.path) else { return nil }
        #if !os(watchOS) // The Watch has no such call, and no card with that limit.
        if let side, read.size.width > side, let small = read.preparingThumbnail(of: CGSize(width: side, height: side)) { read = small }
        #endif
        Self.kept.setObject(read, forKey: key)
        picture = read
    }

    public var body: some View { GlancePicture.plain(Image(uiImage: picture).resizable()).scaledToFill().accessibilityHidden(true) }
}

/// An agent's face, with a gold ring while it waits.
public struct GlanceFace: View {
    private let agent: Glance.Agent, store: GlanceStore?, size: Double

    public init(_ agent: Glance.Agent, in store: GlanceStore?, size: Double) { (self.agent, self.store, self.size) = (agent, store, size) }

    public var body: some View {
        ZStack {
            Circle().fill(Color(hex: 0x33475C))
            GlancePicture(agent.face, in: store)
        }
        .frame(width: size, height: size)
        .clipShape(.circle)
        .overlay { if agent.state == .waiting { Circle().stroke(GlanceLook.gold, lineWidth: max(2, size / 20)) } }
        .accessibilityHidden(true)
    }
}

/// The lake at this hour, dark at the foot so words can be read there.
public struct GlanceLake: View {
    private let date: Date

    public init(date: Date = .now) { self.date = date }

    public var body: some View {
        let sky = LakeSky.at(hour: Calendar.current.component(.hour, from: date))
        Canvas { ctx, size in LakePainter(sky: sky, horizon: 0.5).draw(ctx, size) }
            .overlay { LinearGradient(stops: [.init(color: GlanceLook.deep.opacity(0), location: 0.45), .init(color: GlanceLook.deep.opacity(0.9), location: 0.82)], startPoint: .top, endPoint: .bottom) }
            .accessibilityHidden(true)
    }
}

extension Glance.State {
    public var words: String {
        switch self {
        case .waiting: "Needs you"
        case .working: "Working"
        case .resting: "Resting"
        }
    }
}
#endif
