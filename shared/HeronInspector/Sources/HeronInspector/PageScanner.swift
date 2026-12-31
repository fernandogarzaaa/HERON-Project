#if os(macOS) || os(iOS)
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import Vision

struct ScanRequest: Identifiable, Sendable {
    let id = UUID()
    let url: URL
    var number = 1
}

struct ScannedPage: Sendable {
    let image: CGImage
    let pageCount: Int
    let text: ScanText
}

enum ScanFailure: LocalizedError {
    case access
    case link
    case changed
    case large
    case locked
    case unreadable
    case unavailable

    var errorDescription: String? {
        switch self {
        case .access: "Choose a file you can open on this device."
        case .link: "This is a link to another file. Choose the file itself."
        case .changed: "The file changed or became unavailable. Choose it again to read the current version."
        case .large: "Choose a smaller image or a PDF under 40 MB."
        case .locked: "This PDF restricts reading or copying."
        case .unreadable: "Choose a PDF or a clear photo of a page."
        case .unavailable: "Text recognition could not read this page on this device."
        }
    }
}

private final class ScanAccess {
    let id: UUID
    let file: FileHandle
    private let watch: any DispatchSourceFileSystemObject

    init(_ request: ScanRequest, invalidated: @escaping @Sendable () -> Void) throws {
        id = request.id
        let url = request.url
        guard url.isFileURL else { throw ScanFailure.access }
        let scoped = url.startAccessingSecurityScopedResource()
        let fd = url.withUnsafeFileSystemRepresentation { path in
            path.map { Darwin.open($0, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC) } ?? -1
        }
        let isLink = fd < 0 && errno == ELOOP
        var attributes = stat()
        guard fd >= 0, fstat(fd, &attributes) == 0, attributes.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else {
            if fd >= 0 { Darwin.close(fd) }
            if scoped { url.stopAccessingSecurityScopedResource() }
            throw isLink ? ScanFailure.link : .access
        }
        file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        watch = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.delete, .rename, .revoke, .attrib, .write, .extend], queue: .main)
        watch.setEventHandler(handler: invalidated)
        watch.setCancelHandler { [file] in
            try? file.close()
            if scoped { url.stopAccessingSecurityScopedResource() }
        }
        watch.activate()
    }

    deinit { watch.cancel() }
}

actor PageScanner {
    private var access: ScanAccess?
    private static let maxBytes = 40_000_000
    private static let longEdge = 2_048

    func close(_ id: UUID) {
        if access?.id == id { access = nil }
    }

    func read(_ request: ScanRequest, invalidated: @escaping @Sendable () -> Void) throws -> ScannedPage {
        try Task.checkCancellation()
        access = nil
        let chosen = try ScanAccess(request, invalidated: invalidated)
        let size = try chosen.file.seekToEnd()
        guard size <= Self.maxBytes else { throw ScanFailure.large }
        try chosen.file.seek(toOffset: 0)
        guard let bytes = try chosen.file.read(upToCount: Int(size) + 1), bytes.count == size else { throw ScanFailure.changed }
        let (image, count) = try Self.render(bytes, page: request.number)
        try Task.checkCancellation()
        let text = try Self.readText(image)
        try Task.checkCancellation()
        access = chosen
        return ScannedPage(image: image, pageCount: count, text: text)
    }

    static func render(_ bytes: Data, page: Int) throws -> (CGImage, Int) {
        guard page > 0 else { throw ScanFailure.unreadable }
        if bytes.starts(with: "%PDF-".utf8) {
            guard let source = CGDataProvider(data: bytes as CFData),
                  let pdf = CGPDFDocument(source) else { throw ScanFailure.unreadable }
            guard pdf.isUnlocked, pdf.allowsCopying else { throw ScanFailure.locked }
            guard let item = pdf.page(at: page) else { throw ScanFailure.unreadable }
            let crop = item.getBoxRect(.cropBox).intersection(item.getBoxRect(.mediaBox))
            guard !crop.isEmpty, crop.width.isFinite, crop.height.isFinite else { throw ScanFailure.unreadable }
            let size = item.rotationAngle % 180 != 0 ? CGSize(width: crop.height, height: crop.width) : crop.size
            let scale = CGFloat(longEdge) / max(size.width, size.height)
            let w = (size.width * scale).rounded(), h = (size.height * scale).rounded()
            guard w >= 1, h >= 1, w.isFinite, h.isFinite,
                  let canvas = CGContext(data: nil, width: Int(w), height: Int(h), bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { throw ScanFailure.unreadable }
            canvas.setFillColor(gray: 1, alpha: 1)
            canvas.fill(CGRect(x: 0, y: 0, width: canvas.width, height: canvas.height))
            // The drawing transform makes a page smaller to fit, but never larger.
            canvas.scaleBy(x: scale, y: scale)
            canvas.concatenate(item.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: size), rotate: 0, preserveAspectRatio: true))
            canvas.drawPDFPage(item)
            guard let image = canvas.makeImage() else { throw ScanFailure.unreadable }
            return (image, pdf.numberOfPages)
        }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: longEdge,
        ]
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              page <= CGImageSourceGetCount(source),
              let metadata = CGImageSourceCopyPropertiesAtIndex(source, page - 1, nil) as? [CFString: Any],
              let width = metadata[kCGImagePropertyPixelWidth] as? Int, let height = metadata[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { throw ScanFailure.unreadable }
        guard width <= 80_000_000 / height else { throw ScanFailure.large }
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, page - 1, options as CFDictionary) else {
            throw ScanFailure.unreadable
        }
        return (image, CGImageSourceGetCount(source))
    }

    private static func readText(_ image: CGImage) throws -> ScanText {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.automaticallyDetectsLanguage = true
        request.usesLanguageCorrection = false
        do {
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        } catch {
            throw ScanFailure.unavailable
        }
        let cells = (request.results ?? []).compactMap { observation -> ScanCell? in
            guard let word = observation.topCandidates(1).first else { return nil }
            let text = word.string
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            var zone: CGRect?
            if let range = ScanCell.amounts(in: text).first {
                zone = try? word.boundingBox(for: range)?.boundingBox
            }
            return ScanCell(text: text, box: observation.boundingBox, confidence: word.confidence, amountBox: zone)
        }
        return ScanText(cells: cells)
    }
}
#endif
