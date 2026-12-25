import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import Vision
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// Turns what another app or the camera hands over into something an agent can take. All of it happens on this phone:
/// pictures get smaller and lose the place and the camera they were made with, and documents become their words.
public enum ShareReader {
    public struct Failed: LocalizedError, Equatable {
        let words: String
        public var errorDescription: String? { words }
    }

    static let noFilm = Failed(words: "Heron can't watch a video. Send a picture from it.")
    /// The longest side of a picture, in pixels. Providers scale larger ones down themselves.
    static let largestSide = 2_048
    /// The most pages of a scan that go along, each as a picture.
    static let mostPages = 4

    /// The things in a file. More than one for a scan, whose pages become pictures.
    public static func read(_ file: URL, type: UTType?, name: String) throws -> [SharedThing] {
        if let type {
            if type.conforms(to: .image), !type.conforms(to: .svg) { return [try picture(CGImageSourceCreateWithURL(file as CFURL, nil), name: name)] }
            if type.conforms(to: .movie) { throw noFilm }
            if type.conforms(to: .audio) { throw Failed(words: "Heron can't take a recording from the iPhone. Share it in the Mac app.") }
            if type.conforms(to: .pdf) { return try pdf(file, name: name) }
            if type.conforms(to: .rtf) {
                let text = try NSAttributedString(url: file, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil).string
                return [try document(text, name: name)]
            }
        }
        let refusal = Failed(words: "Heron can't open \(name) here. Send a link, a picture, a PDF or a text file.")
        // The size first, so a large file is not read into memory to find out that it is no text.
        guard let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= SharedThing.mostText * 8,
              let text = String(data: try Data(contentsOf: file), encoding: .utf8), !text.contains("\0") else { throw refusal }
        return [try document(text, name: name)]
    }

    public static func picture(_ data: Data, name: String) throws -> SharedThing {
        try picture(CGImageSourceCreateWithData(data as CFData, nil), name: name)
    }

    /// The words in a picture, read on this phone. Nil when there are none.
    public static func words(in picture: SharedThing) -> SharedThing? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.automaticallyDetectsLanguage = true
        guard (try? VNImageRequestHandler(data: picture.data).perform([request])) != nil else { return nil }
        let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        return try? document(lines.joined(separator: "\n"), name: "Words the iPhone read in \(picture.name)")
    }

    /// Words, cut where the computer would refuse them. The name says so.
    public static func document(_ text: String, name: String) throws -> SharedThing {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw Failed(words: "There are no words in \(name).") }
        guard text.unicodeScalars.count > SharedThing.mostText else { return SharedThing(name: name, text: text) }
        // The name counts up to 80 characters at the computer, so what matters stands first.
        return SharedThing(name: "The first part of \(name)", text: String(String.UnicodeScalarView(text.unicodeScalars.prefix(SharedThing.mostText))))
    }

    // MARK: Pictures

    private static func picture(_ source: CGImageSource?, name: String) throws -> SharedThing {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: largestSide,
        ]
        guard let source, let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { throw Failed(words: "Heron can't open the picture \(name).") }
        return try jpeg(name, CGSize(width: image.width, height: image.height)) { $0.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height)) }
    }

    /// Drawn anew on white, so nothing but what can be seen goes along.
    private static func jpeg(_ name: String, _ size: CGSize, draw: (CGContext) -> Void) throws -> SharedThing {
        let failure = Failed(words: "Heron can't open the picture \(name).")
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw failure }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(origin: .zero, size: size))
        draw(context)
        guard let image = context.makeImage() else { throw failure }
        for quality in [0.85, 0.6, 0.35] {
            let out = NSMutableData()
            guard let to = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { throw failure }
            CGImageDestinationAddImage(to, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
            guard CGImageDestinationFinalize(to) else { throw failure }
            if out.length <= SharedThing.mostData { return SharedThing(name: name, data: out as Data) }
        }
        throw Failed(words: "\(name) is too large to send.")
    }

    // MARK: PDF

    private static func pdf(_ file: URL, name: String) throws -> [SharedThing] {
        guard let pdf = PDFDocument(url: file), pdf.pageCount > 0 else { throw Failed(words: "Heron can't open \(name).") }
        guard !pdf.isLocked else { throw Failed(words: "\(name) has a password. Open it, and share a picture of the page.") }
        if let text = pdf.string, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return [try document(text, name: name)] }
        // A scan has no words, so its pages go as pictures.
        return try (0..<min(pdf.pageCount, mostPages)).compactMap { i in
            guard let page = pdf.page(at: i) else { return nil }
            let box = page.bounds(for: .cropBox)
            let turned = page.rotation % 180 != 0
            let wide = turned ? box.height : box.width, high = turned ? box.width : box.height
            guard wide > 0, high > 0 else { return nil }
            let scale = 1_800 / max(wide, high)
            return try jpeg("Page \(i + 1) of \(pdf.pageCount), \(name)", CGSize(width: max(1, wide * scale), height: max(1, high * scale))) { context in
                context.scaleBy(x: scale, y: scale)
                page.draw(with: .cropBox, to: context)
            }
        }
    }
}
