#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif
import HeronAvatar

/// The few things the office draws with that have another name on the Mac than on the iPhone.
enum OfficePlatform {
    #if canImport(AppKit)
    typealias Picture = NSImage
    typealias Font = NSFont

    /// The colour of a lamp. Each part goes from 0 to 1.
    static func lamp(_ red: Double, _ green: Double, _ blue: Double, _ alpha: Double = 1) -> PlatformColor {
        NSColor(calibratedRed: CGFloat(red), green: CGFloat(green), blue: CGFloat(blue), alpha: CGFloat(alpha))
    }

    /// A flat ring around the middle, or a disc when `inner` is 0.
    static func ring(inner: CGFloat, outer: CGFloat) -> NSBezierPath {
        let shape = NSBezierPath()
        shape.appendArc(withCenter: .zero, radius: outer, startAngle: 0, endAngle: 360)
        if inner > 0 { shape.append(NSBezierPath(ovalIn: CGRect(x: -inner, y: -inner, width: inner * 2, height: inner * 2)).reversed) }
        shape.flatness = 0.004
        return shape
    }

    /// Lets words be drawn into a picture that is measured from the top left.
    static func writing(in context: CGContext, _ body: () -> Void) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        body()
        NSGraphicsContext.restoreGraphicsState()
    }
    #else
    typealias Picture = UIImage
    typealias Font = UIFont

    /// The colour of a lamp. Each part goes from 0 to 1.
    static func lamp(_ red: Double, _ green: Double, _ blue: Double, _ alpha: Double = 1) -> PlatformColor {
        UIColor(red: CGFloat(red), green: CGFloat(green), blue: CGFloat(blue), alpha: CGFloat(alpha))
    }

    /// A flat ring around the middle, or a disc when `inner` is 0.
    static func ring(inner: CGFloat, outer: CGFloat) -> UIBezierPath {
        let shape = UIBezierPath(arcCenter: .zero, radius: outer, startAngle: 0, endAngle: 2 * .pi, clockwise: true)
        if inner > 0 { shape.append(UIBezierPath(ovalIn: CGRect(x: -inner, y: -inner, width: inner * 2, height: inner * 2)).reversing()) }
        shape.flatness = 0.004
        return shape
    }

    /// Lets words be drawn into a picture that is measured from the top left.
    static func writing(in context: CGContext, _ body: () -> Void) {
        UIGraphicsPushContext(context)
        body()
        UIGraphicsPopContext()
    }
    #endif
}
