import AppKit
import AVFoundation
import HeronCore
import XCTest
@testable import HeronUI

/// Talking with an agent as its reply is written, and sharing pictures, recordings and documents with it.
@MainActor
final class TalkAndShareTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_794_900_000)
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("heron-share-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func client() async throws -> PreviewCoreClient {
        let preview = PreviewCoreClient(endpoint: CoreEndpoint(port: 1, token: "t", backgroundOwner: true, version: "test"), now: now)
        try await preview.acceptRiskNotice(version: 3)
        return preview
    }

    private func waitUntil(_ what: String, file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool) async {
        for _ in 0..<2_500 {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
        XCTFail("Timed out waiting for \(what)", file: file, line: line)
    }

    // MARK: Replies as they are written

    func test_aReplyIsCutIntoWholeSentences() {
        var stream = ReplyStream()
        stream.add("Two meet")
        XCTAssertNil(stream.next())
        stream.add("ings today. The first")
        XCTAssertEqual(stream.next(), "Two meetings today. ")
        XCTAssertNil(stream.next())
        stream.add(" is at 9.30 with Ada.")
        XCTAssertNil(stream.next(), "the sentence may go on")
        XCTAssertEqual(stream.next(flush: true), "The first is at 9.30 with Ada.")
        XCTAssertNil(stream.next(flush: true))
    }

    func test_codeIsNotSaidEvenWhenItComesInPieces() {
        var stream = ReplyStream()
        stream.add("Here it is:\n```swift\nlet a = 1\n")
        XCTAssertEqual(stream.next()?.trimmingCharacters(in: .whitespacesAndNewlines), "Here it is:")
        stream.add("let b = 2. \n")
        XCTAssertNil(stream.next())
        stream.add("```\nThat is all.")
        XCTAssertEqual(stream.next(flush: true)?.trimmingCharacters(in: .whitespacesAndNewlines), "That is all.")
    }

    func test_whatIsForTheEyeIsNotSaid() {
        XCTAssertEqual(SpokenText.plain("Run this:\n```\nls -la\n```\nThen look."), "Run this:\n\nThen look.")
        XCTAssertEqual(SpokenText.plain("Sizes:\n| a | b |\n|---|---|\n| 1 | 2 |"), "Sizes:")
        XCTAssertEqual(SpokenText.plain("See https://www.example.com/a/b?c=1 for more."), "See example.com for more.")
    }

    func test_aSpokenReplyStartsBeforeItIsFinishedAndStopSilencesTheRest() async throws {
        let preview = try await client()
        let audio = AudioOut(client: preview, engine: FakePlaybackEngine(), system: FakeSystemVoice())
        let model = AppModel(client: preview, preferences: DisplayPreferences(defaults: TestDefaults.make()),
                             audio: audio, capture: FakeTalkCapture(), now: { self.now })
        let route = { (kind: CoreEvent.Kind) in model.route(CoreEvent(seq: 0, sessionID: "talk", runID: "r1", kind: kind)) }
        // The words can arrive before the app knows that the run answers something said.
        route(.text("I'll look. "))
        XCTAssertTrue(preview.speakRequests.isEmpty)
        model.replyIsSpoken(runID: "r1")
        await waitUntil("the first sentence") { preview.speakRequests.map(\.text) == ["I'll look."] }
        route(.text("You have two meetings. The"))
        await waitUntil("the second sentence") { preview.speakRequests.map(\.text) == ["I'll look.", "You have two meetings."] }
        audio.stop()
        route(.text(" first is at nine. "))
        route(.done(text: "You have two meetings. The first is at nine.", title: nil))
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(preview.speakRequests.count, 2, "stop is for the whole reply")
    }

    func test_theCoreHearsWhoIsTalking() async throws {
        let preview = try await client()
        let mango = try await preview.addAgent(name: "Mango")
        let audio = AudioOut(client: preview, engine: FakePlaybackEngine(), system: FakeSystemVoice())
        let model = AppModel(client: preview, preferences: DisplayPreferences(defaults: TestDefaults.make()),
                             audio: audio, capture: FakeTalkCapture(), now: { self.now })
        model.chat.select(mango)
        await model.voice.toggle()
        await audio.speak("Hello.", agent: "mango")
        await model.voice.toggle()
        await waitUntil("the reports") { preview.voiceReports.count == 4 }
        XCTAssertEqual(preview.voiceReports, ["mango listening", "mango speaking", "mango listening", "mango idle"])
        // And shows what the core says about others.
        model.route(CoreEvent(seq: 1, kind: .agentVoice(agentID: "mango", state: .speaking)))
        XCTAssertEqual(model.agents.voices, ["mango": .speaking])
        model.route(CoreEvent(seq: 2, kind: .agentVoice(agentID: "mango", state: .idle)))
        XCTAssertTrue(model.agents.voices.isEmpty)
    }

    // MARK: Sharing

    func test_whatIsAttachedGoesWithTheMessageOnce() async throws {
        let preview = try await client()
        let chat = ChatStore(client: preview, now: { self.now })
        chat.readAttachment = { SharedItem(kind: .picture, name: $0.lastPathComponent, data: Data([1])) }
        XCTAssertFalse(chat.canSend)
        await chat.attach([URL(fileURLWithPath: "/tmp/desk.png")])
        XCTAssertTrue(chat.canSend, "a picture needs no words")
        await chat.send()
        XCTAssertEqual(preview.lastAttachments.map(\.name), ["desk.png"])
        XCTAssertTrue(chat.attachments.isEmpty)
        XCTAssertEqual(chat.messages.first?.text, "Look at this.\n\n[Shared: desk.png]")
    }

    func test_tooManyOrUnreadableFilesAreRefusedInWords() async throws {
        let chat = ChatStore(client: try await client(), now: { self.now })
        chat.readAttachment = { SharedItem(kind: .document, name: $0.lastPathComponent, text: "x") }
        await chat.attach((0..<7).map { URL(fileURLWithPath: "/tmp/\($0)") })
        XCTAssertTrue(chat.attachments.isEmpty)
        XCTAssertEqual(chat.attachmentError, "Share at most 6 things at a time.")
        chat.readAttachment = { _ in throw AttachmentError("Heron can't open it.") }
        await chat.attach([URL(fileURLWithPath: "/tmp/a")])
        XCTAssertEqual(chat.attachmentError, "Heron can't open it.")
        XCTAssertEqual(chat.readingAttachments, 0)
    }

    func test_aLargePictureIsMadeSmallerAndBecomesAJPEG() throws {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 3_000, pixelsHigh: 1_500, bitsPerSample: 8, samplesPerPixel: 4,
                                                    hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let item = try AttachmentReader.image(try XCTUnwrap(bitmap.representation(using: .png, properties: [:])), name: "big.png")
        let data = try XCTUnwrap(item.data)
        XCTAssertEqual(Array(data.prefix(3)), [0xFF, 0xD8, 0xFF])
        let read = try XCTUnwrap(NSBitmapImageRep(data: data))
        XCTAssertEqual([read.pixelsWide, read.pixelsHigh], [2_048, 1_024])
        XCTAssertThrowsError(try AttachmentReader.image(Data("no".utf8), name: "x.png"))
    }

    func test_documentsBecomeTheirTextAndOtherFilesAreRefused() async throws {
        let note = folder.appendingPathComponent("plan.md")
        try Data("# Plan\n".utf8).write(to: note)
        let read = try await AttachmentReader.read(note)
        XCTAssertEqual([read.name, read.text], ["plan.md", "# Plan"])
        let rich = folder.appendingPathComponent("plan.rtf")
        let words = NSAttributedString(string: "Buy a lamp.")
        try words.data(from: NSRange(location: 0, length: words.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]).write(to: rich)
        let fromRich = try await AttachmentReader.read(rich)
        XCTAssertEqual(fromRich.text, "Buy a lamp.")
        let binary = folder.appendingPathComponent("a.bin")
        try Data([0, 1, 2, 0xFF]).write(to: binary)
        for refused in [binary, folder!] {
            do {
                _ = try await AttachmentReader.read(refused)
                XCTFail("\(refused.lastPathComponent) was taken")
            } catch is AttachmentError {}
        }
    }

    func test_aRecordingIsSentAsPlainWAV() throws {
        let url = folder.appendingPathComponent("memo.caf")
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        do {
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000))
            buffer.frameLength = 48_000
            try file.write(from: buffer)
        }
        let wav = try AttachmentReader.wav(url, name: "memo.caf")
        XCTAssertEqual(String(data: wav.prefix(4), encoding: .ascii), "RIFF")
        XCTAssertEqual(Double(wav.count - 44) / 32_000, 1, accuracy: 0.05, "one second at 16 kHz, 16 bits")
        XCTAssertThrowsError(try AttachmentReader.wav(folder.appendingPathComponent("none.wav"), name: "none.wav"))
    }
}
