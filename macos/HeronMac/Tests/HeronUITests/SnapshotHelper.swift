import XCTest
import SwiftUI
import AppKit
@testable import HeronUI

/// A small in-package snapshot helper (heron-v1.md item 41). It renders a view with `ImageRenderer` at a
/// fixed size and scale and compares the pixels against a PNG in `__Snapshots__/`, with a 1% tolerance.
///
/// - A missing reference is recorded, and the test fails once, so the picture must be reviewed.
/// - References record the macOS major version in their name (`name.macos27.png`). If only references for
///   another major exist, the comparison is skipped.
enum Snapshot {
    static let scale: CGFloat = 1
    /// A pixel counts as different when any channel moves by more than this (anti-aliasing noise is smaller).
    static let channelTolerance = 10
    /// The share of pixels that may differ.
    static let pixelTolerance = 0.01

    static var directory: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("__Snapshots__", isDirectory: true)
    }

    static var macOSMajor: Int { ProcessInfo.processInfo.operatingSystemVersion.majorVersion }

    static func referenceURL(_ name: String, major: Int = macOSMajor) -> URL {
        directory.appendingPathComponent("\(name).macos\(major).png")
    }

    enum Outcome: Equatable {
        case matched(difference: Double)
        case recorded(URL)
        case skippedOtherMacOS
        case mismatch(difference: Double, sizeChanged: Bool)
    }

    /// A reference exists for another macOS major and not for this one. Rendering is skipped:
    /// the picture would be thrown away, and drawing it can stall the test runner.
    static func skipForOtherMacOS(_ name: String) -> Bool {
        let fm = FileManager.default
        if fm.fileExists(atPath: referenceURL(name).path) { return false }
        let prefix = "\(name).macos"
        return (try? fm.contentsOfDirectory(atPath: directory.path))?.contains { $0.hasPrefix(prefix) && $0.hasSuffix(".png") } ?? false
    }

    /// Renders `view` in a light or dark Dusk theme with the default accent, and returns the outcome.
    @MainActor
    static func check<V: View>(_ view: V, name: String, size: CGSize, dark: Bool, record: Bool = false) throws -> Outcome {
        if !record && skipForOtherMacOS(name) { return .skippedOtherMacOS }
        let theme = HeronTheme.resolve(theme: .dusk, accent: .system, isDark: dark)
        let content = view
            .environment(\.colorScheme, dark ? .dark : .light)
            .environment(\.heronTheme, theme)
            .environment(\.heronSnapshotMode, true)
            .font(HeronFont.body)
            .environment(\.heronFlatScroll, true)
            .frame(width: size.width, height: size.height > 0 ? size.height : nil, alignment: .topLeading)
            .background(theme.window)
        let image = try render(content, width: size.width, height: size.height)
        return try compare(image, name: name, forceRecord: record)
    }

    /// Like `check`, but renders through an `NSHostingView` so scroll views are real: `ImageRenderer` can't draw
    /// them. Used by the overflow snapshots (heron-v1.md item 41b), which must show where content scrolls.
    /// The view is drawn at exactly `size`, light or dark, 1 pt = 1 pixel. With `scrolledTo`, the page is first
    /// scrolled so the view with that id is at the top.
    @MainActor
    static func checkScrolling<V: View>(_ view: V, name: String, size: CGSize, dark: Bool, scrollerStyle: NSScroller.Style, scrolledTo id: String? = nil) throws -> Outcome {
        if skipForOtherMacOS(name) { return .skippedOtherMacOS }
        let scroller = Scroller()
        // SwiftUI reserves scrollbar space before AppKit exposes the scroll view. Use the reference's layout on every Mac.
        let gutter = scrollerStyle == .overlay ? 0 : NSScroller.scrollerWidth(for: .regular, scrollerStyle: scrollerStyle)
        let content = scrollingContent(view, size: size, dark: dark, scroller: scroller)
            .scrollIndicators(.never, axes: .vertical)
            .contentMargins(.trailing, gutter, for: .scrollContent)
        let image = try renderHosted(content, size: size, dark: dark) { hostedView in
            if let id { try scroller.scroll(to: id, in: hostedView) }
        }
        return try compare(image, name: name)
    }

    @MainActor
    private static func scrollingContent<V: View>(_ view: V, size: CGSize, dark: Bool, scroller: Scroller) -> some View {
        let theme = HeronTheme.resolve(theme: .dusk, accent: .system, isDark: dark)
        return ScrollViewReader { proxy in
            let _ = scroller.hold(proxy)
            view
        }
        .environment(\.colorScheme, dark ? .dark : .light)
        .environment(\.heronTheme, theme)
        .environment(\.heronSnapshotMode, true)
            .font(HeronFont.body)
        .environment(\.heronFlatScroll, false)
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .background(theme.window)
    }

    /// Scrolls a hosted page to a view by its id, and fails when the page did not move.
    @MainActor
    final class Scroller {
        private var held: ScrollViewProxy?

        func hold(_ proxy: ScrollViewProxy) { held = proxy }

        func scroll(to id: String, in hostedView: NSView) throws {
            let proxy = try XCTUnwrap(held, "the page has not been drawn")
            let page = try XCTUnwrap(Snapshot.scrollView(in: hostedView), "the page has no scroll view")
            let before = page.contentView.bounds.origin.y
            proxy.scrollTo(id, anchor: .top)
            Snapshot.settle(hostedView)
            if page.contentView.bounds.origin.y == before { throw DidNotScroll(id: id) }
        }
    }

    struct DidNotScroll: Error, CustomStringConvertible {
        let id: String
        var description: String { "the page did not scroll to \(id); is that id still on the page?" }
    }

    @MainActor
    fileprivate static func scrollView(in view: NSView) -> NSScrollView? {
        if let found = view as? NSScrollView { return found }
        for child in view.subviews { if let found = scrollView(in: child) { return found } }
        return nil
    }

    /// Lays the page out and scrolls it to `id` without drawing or comparing a picture, so it runs on every
    /// macOS version, also where the pictures are skipped.
    @MainActor
    static func checkScrolls<V: View>(_ view: V, to id: String, size: CGSize) throws {
        let scroller = Scroller()
        let hosted = makeHosted(scrollingContent(view, size: size, dark: false, scroller: scroller), size: size)
        settle(hosted.view)
        try scroller.scroll(to: id, in: hosted.view)
        withExtendedLifetime(hosted) {}
    }

    /// An `NSHostingView` for a view, sized to `size` and put in an off-screen window, so it lays out and draws.
    /// Keep the result alive while using the view: the window goes away with it.
    struct Hosted<V: View> {
        let view: NSHostingView<V>
        let window: NSWindow
    }

    @MainActor
    static func makeHosted<V: View>(_ content: V, size: CGSize, dark: Bool = false) -> Hosted<V> {
        _ = NSApplication.shared
        let hosting = NSHostingView(rootView: content)
        hosting.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = hosting
        return Hosted(view: hosting, window: window)
    }

    /// Measured heights (the risk box) and scroll views settle over a few turns of the run loop.
    @MainActor
    static func settle(_ hostedView: NSView) {
        for _ in 0..<8 {
            hostedView.layoutSubtreeIfNeeded()
            hostedView.displayIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        hostedView.layoutSubtreeIfNeeded()
    }

    @MainActor
    static func renderHosted<V: View>(_ content: V, size: CGSize, dark: Bool, beforeDrawing: (NSView) throws -> Void = { _ in }) throws -> CGImage {
        let hosted = makeHosted(content, size: size, dark: dark)
        let hostedView = hosted.view
        settle(hostedView)
        defer { withExtendedLifetime(hosted) {} }
        try beforeDrawing(hostedView)
        let rep = try XCTUnwrap(hostedView.bitmapImageRepForCachingDisplay(in: hostedView.bounds), "the hosting view can't be drawn")
        hostedView.cacheDisplay(in: hostedView.bounds, to: rep)
        let drawn = try XCTUnwrap(rep.cgImage, "the hosting view drew nothing")
        // Whatever the screen's scale, keep 1 pt = 1 pixel, like `ImageRenderer` at scale 1.
        let w = Int(size.width), h = Int(size.height)
        let ctx = try XCTUnwrap(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.interpolationQuality = .high
        ctx.draw(drawn, in: CGRect(x: 0, y: 0, width: w, height: h))
        return try XCTUnwrap(ctx.makeImage())
    }

    @MainActor
    static func render<V: View>(_ view: V, width: CGFloat, height: CGFloat) throws -> CGImage {
        let renderer = ImageRenderer(content: view)
        renderer.scale = scale
        renderer.proposedSize = ProposedViewSize(width: width, height: height > 0 ? height : nil)
        return try XCTUnwrap(renderer.cgImage, "the view did not render")
    }

    static func compare(_ image: CGImage, name: String, forceRecord: Bool = false) throws -> Outcome {
        let fm = FileManager.default
        let url = referenceURL(name)
        if fm.fileExists(atPath: url.path) && !forceRecord {
            let reference = try loadPNG(url)
            let d = difference(image, reference)
            if d.ratio <= pixelTolerance && !d.sizeChanged { return .matched(difference: d.ratio) }
            // Keep the failing picture outside the package so it is never committed.
            let actual = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("\(name).macos\(macOSMajor).actual.png")
            try? pngData(image).write(to: actual)
            return .mismatch(difference: d.ratio, sizeChanged: d.sizeChanged)
        }
        let others = (try? fm.contentsOfDirectory(atPath: directory.path))?.contains { $0.hasPrefix("\(name).macos") && $0.hasSuffix(".png") } ?? false
        if others && !forceRecord { return .skippedOtherMacOS }
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        try pngData(image).write(to: url)
        return .recorded(url)
    }

    /// Fraction of pixels that differ by more than `channelTolerance`. Different sizes count as fully different.
    static func difference(_ a: CGImage, _ b: CGImage) -> (ratio: Double, sizeChanged: Bool) {
        guard a.width == b.width, a.height == b.height else { return (1, true) }
        let pa = pixels(a), pb = pixels(b)
        var differing = 0
        var i = 0
        while i < pa.count {
            var moved = false
            for c in 0..<4 where abs(Int(pa[i + c]) - Int(pb[i + c])) > channelTolerance { moved = true }
            if moved { differing += 1 }
            i += 4
        }
        let total = max(1, a.width * a.height)
        return (Double(differing) / Double(total), false)
    }

    /// RGBA bytes in sRGB, premultiplied, so two images compare the same however they were encoded.
    static func pixels(_ image: CGImage) -> [UInt8] {
        let w = image.width, h = image.height
        var data = [UInt8](repeating: 0, count: w * h * 4)
        data.withUnsafeMutableBytes { raw in
            let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return data
    }

    static func pngData(_ image: CGImage) throws -> Data {
        try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
    }

    static func loadPNG(_ url: URL) throws -> CGImage {
        let data = try Data(contentsOf: url)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        return try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }
}

extension XCTestCase {
    /// Asserts a snapshot, following the record-and-fail-once rule.
    @MainActor
    func assertSnapshot<V: View>(_ view: V, name: String, size: CGSize, dark: Bool, file: StaticString = #filePath, line: UInt = #line) throws {
        try reportSnapshot(try Snapshot.check(view, name: name, size: size, dark: dark), name: name, file: file, line: line)
    }

    /// Asserts a snapshot rendered with real scroll views (`Snapshot.checkScrolling`), with the same rules.
    @MainActor
    func assertScrollingSnapshot<V: View>(_ view: V, name: String, size: CGSize, dark: Bool = false, scrollerStyle: NSScroller.Style = .legacy, scrolledTo id: String? = nil, file: StaticString = #filePath, line: UInt = #line) throws {
        try reportSnapshot(try Snapshot.checkScrolling(view, name: name, size: size, dark: dark, scrollerStyle: scrollerStyle, scrolledTo: id), name: name, file: file, line: line)
    }

    private func reportSnapshot(_ outcome: Snapshot.Outcome, name: String, file: StaticString, line: UInt) throws {
        switch outcome {
        case .matched:
            break
        case .recorded(let url):
            XCTFail("Recorded a new reference at \(url.lastPathComponent). Review the picture, then run the tests again.", file: file, line: line)
        case .skippedOtherMacOS:
            throw XCTSkip("References for \(name) were recorded on another macOS major version; this is macOS \(Snapshot.macOSMajor).")
        case .mismatch(let d, let sizeChanged):
            XCTFail(sizeChanged ? "\(name): the image size changed" : "\(name): \(String(format: "%.2f", d * 100))% of pixels differ (limit 1%). The new picture is in \(NSTemporaryDirectory()).",
                    file: file, line: line)
        }
    }
}
