import AppKit
import AVFoundation
import Foundation
import HeronCore
import ImageIO
import PDFKit
import Speech
import UniformTypeIdentifiers

/// Why a file could not be shared, in words for the owner.
public struct AttachmentError: LocalizedError, Equatable {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// Turns a file the owner picked, dropped or pasted into something an agent can take. All of it happens on this Mac:
/// pictures are made smaller and lose their location and camera details, documents become their text, and a recording gets
/// its words written down by the Mac's own speech recognition, for the agents that can't hear.
public enum AttachmentReader {
    /// The most things one message can carry, as the core has it.
    public static let maxItems = 6
    public static let maxTextCharacters = 100_000
    /// The longest side of a picture, in pixels. Providers scale larger ones down themselves.
    static let maxImageSide = 2_048
    /// The core takes 15 MB of sound, which is about this long in the format recordings are sent in.
    static let maxRecordingSeconds = 7 * 60.0
    private static let recordingRate = 16_000.0

    public static func read(_ url: URL) async throws -> SharedItem {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let name = url.lastPathComponent
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .contentTypeKey])
        if values?.isDirectory == true { throw AttachmentError("\(name) is a folder. Share the files in it, or ask an agent to look in the folder.") }
        let type = values?.contentType ?? UTType(filenameExtension: url.pathExtension)
        if let type {
            if type.conforms(to: .image), !type.conforms(to: .svg) { return try image(try Data(contentsOf: url), name: name) }
            if type.conforms(to: .audio) { return try await recording(url, name: name) }
            if type.conforms(to: .movie) { throw AttachmentError("Heron can't watch a video. Share a picture from it, or its sound.") }
            if type.conforms(to: .pdf) { return try document(PDFDocument(url: url)?.string, name: name) }
            if let kind = richText(type) {
                return try document(try NSAttributedString(url: url, options: [.documentType: kind], documentAttributes: nil).string, name: name)
            }
        }
        // A size check first, so a disk image is not read into memory to find out that it is no text.
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard size <= maxTextCharacters * 4 else { throw AttachmentError("\(name) is too large to share. Ask an agent to read it from the working folder.") }
        guard let text = String(data: try Data(contentsOf: url), encoding: .utf8), !text.contains("\0") else {
            throw AttachmentError("Heron can't open \(name). Share a picture, a recording, a PDF, a Word document or a text file.")
        }
        return try document(text, name: name)
    }

    /// A picture as a JPEG no agent refuses for its size.
    public static func image(_ data: Data, name: String) throws -> SharedItem {
        let failure = AttachmentError("Heron can't open the picture \(name).")
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { throw failure }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxImageSide,
        ]
        guard let picture = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { throw failure }
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { throw failure }
        CGImageDestinationAddImage(destination, opaque(picture), [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw failure }
        return SharedItem(kind: .picture, name: name, data: out as Data)
    }

    /// The picture on the clipboard, or the files copied in Finder.
    @MainActor
    public static func clipboard(_ pasteboard: NSPasteboard = .general) async throws -> [SharedItem] {
        let files = Self.files(on: pasteboard)
        let picture = pictureType(on: pasteboard)
        if !files.isEmpty {
            do {
                var items: [SharedItem] = []
                for file in files { items.append(try await read(file)) }
                return items
            } catch {
                // Another app's file can be closed to Heron while the picture itself is on the clipboard too. A TIFF
                // beside a file is only its icon.
                guard files.count == 1, let picture, picture != .tiff, let data = pasteboard.data(forType: picture),
                      let item = try? image(data, name: files[0].lastPathComponent) else { throw error }
                return [item]
            }
        }
        if let picture, let data = pasteboard.data(forType: picture) { return [try image(data, name: "Pasted picture")] }
        throw AttachmentError("There is no picture or file on the clipboard.")
    }

    /// Whether a plain ⌘V means sharing what is on the clipboard, and not pasting words. Office apps put a picture
    /// beside the words they copy: the words win. A folder can't be shared, so it is pasted as before.
    @MainActor
    static func isToShare(_ pasteboard: NSPasteboard) -> Bool {
        let files = Self.files(on: pasteboard)
        if !files.isEmpty { return !files.contains { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true } }
        guard pictureType(on: pasteboard) != nil else { return false }
        let words = (pasteboard.string(forType: .string) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        // Safari puts a picture's address beside it.
        return words.isEmpty || words == NSURL(from: pasteboard)?.absoluteString
    }

    @MainActor
    private static func files(on pasteboard: NSPasteboard) -> [URL] {
        pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    /// The best picture on the clipboard. Screenshots are PNG; Photos and an iPhone's clipboard can hold JPEG or HEIC.
    @MainActor
    private static func pictureType(on pasteboard: NSPasteboard) -> NSPasteboard.PasteboardType? {
        let types = pasteboard.types ?? []
        let usual: [NSPasteboard.PasteboardType] = [.png, .init(UTType.jpeg.identifier), .init(UTType.heic.identifier), .tiff]
        return usual.first(where: types.contains) ?? types.first { type in
            guard let kind = UTType(type.rawValue) else { return false }
            return kind.conforms(to: .image) && !kind.conforms(to: .svg) && !kind.conforms(to: .icns)
        }
    }

    // MARK: Kinds

    /// JPEG has no transparency, and clear parts would turn black.
    private static func opaque(_ picture: CGImage) -> CGImage {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: picture.width, height: picture.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return picture }
        let whole = CGRect(x: 0, y: 0, width: picture.width, height: picture.height)
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(whole)
        context.draw(picture, in: whole)
        return context.makeImage() ?? picture
    }

    /// Word, OpenDocument and RTF. Web pages are read as plain text: opening one as a document could load what it links to.
    private static func richText(_ type: UTType) -> NSAttributedString.DocumentType? {
        if type.conforms(to: .rtf) { return .rtf }
        switch type.identifier {
        case "org.openxmlformats.wordprocessingml.document": return .officeOpenXML
        case "com.microsoft.word.doc": return .docFormat
        case "org.oasis-open.opendocument.text": return .openDocument
        default: return nil
        }
    }

    private static func document(_ text: String?, name: String) throws -> SharedItem {
        let text = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw AttachmentError("There is no text in \(name). If it is a scan, share a picture of the page.") }
        guard text.unicodeScalars.count <= maxTextCharacters else {
            throw AttachmentError("\(name) is too long to share. Ask an agent to read it from the working folder.")
        }
        return SharedItem(kind: .document, name: name, text: text)
    }

    private static func recording(_ url: URL, name: String) async throws -> SharedItem {
        let sound = try await Task.detached { try wav(url, name: name) }.value
        return SharedItem(kind: .recording, name: name, data: sound, text: await words(in: url))
    }

    /// The recording as 16 kHz mono 16-bit WAV, which every model that can hear takes.
    static func wav(_ url: URL, name: String) throws -> Data {
        guard let file = try? AVAudioFile(forReading: url), file.length > 0 else { throw AttachmentError("Heron can't open the recording \(name).") }
        let from = file.processingFormat
        guard Double(file.length) / from.sampleRate <= maxRecordingSeconds else {
            throw AttachmentError("\(name) is too long to share. A recording can be at most \(Int(maxRecordingSeconds / 60)) minutes.")
        }
        let failure = AttachmentError("Heron can't read the recording \(name).")
        guard let to = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: recordingRate, channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: from, to: to) else { throw failure }
        var samples = Data()
        let input = Input(file: file)
        while true {
            guard let out = AVAudioPCMBuffer(pcmFormat: to, frameCapacity: 16_384) else { throw failure }
            var problem: NSError?
            let status = converter.convert(to: out, error: &problem) { count, state in
                let piece = input.next(count)
                state.pointee = piece == nil ? .endOfStream : .haveData
                return piece
            }
            if let channel = out.int16ChannelData?[0], out.frameLength > 0 {
                samples.append(Data(bytes: channel, count: Int(out.frameLength) * 2))
            }
            if status == .error || problem != nil { throw failure }
            if status == .endOfStream || out.frameLength == 0 { break }
        }
        guard !samples.isEmpty else { throw failure }
        return header(bytes: samples.count) + samples
    }

    /// The recording as the converter asks for it, piece by piece.
    private final class Input: @unchecked Sendable {
        private let file: AVAudioFile
        private var isAtEnd = false
        init(file: AVAudioFile) { self.file = file }

        func next(_ count: AVAudioFrameCount) -> AVAudioPCMBuffer? {
            guard !isAtEnd, let piece = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: count),
                  (try? file.read(into: piece, frameCount: count)) != nil, piece.frameLength > 0 else {
                isAtEnd = true
                return nil
            }
            return piece
        }
    }

    private static func header(bytes: Int) -> Data {
        var data = Data("RIFF".utf8)
        func add<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        add(UInt32(36 + bytes))
        data.append(Data("WAVEfmt ".utf8))
        add(UInt32(16))
        add(UInt16(1)) // PCM
        add(UInt16(1)) // mono
        add(UInt32(recordingRate))
        add(UInt32(recordingRate) * 2)
        add(UInt16(2))
        add(UInt16(16))
        data.append(Data("data".utf8))
        add(UInt32(bytes))
        return data
    }

    /// The words in a recording, heard by this Mac and nobody else. nil when it can't: the recording goes without them.
    private static func words(in url: URL) async -> String? {
        let status = await withCheckedContinuation { (continuation: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        guard status == .authorized, let recognizer = SFSpeechRecognizer(), recognizer.supportsOnDeviceRecognition else { return nil }
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        request.addsPunctuation = true
        let once = Once()
        let text: String? = await withCheckedContinuation { continuation in
            recognizer.recognitionTask(with: request) { result, error in
                if let result, result.isFinal {
                    if once.first() { continuation.resume(returning: result.bestTranscription.formattedString) }
                } else if error != nil, once.first() {
                    continuation.resume(returning: nil)
                }
            }
        }
        // The recognizer must outlive its task.
        withExtendedLifetime(recognizer) {}
        return text.flatMap { $0.isEmpty ? nil : String($0.prefix(maxTextCharacters)) }
    }

    /// The recognizer may call back again after its last answer.
    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var isUsed = false
        func first() -> Bool {
            lock.withLock {
                defer { isUsed = true }
                return !isUsed
            }
        }
    }
}
