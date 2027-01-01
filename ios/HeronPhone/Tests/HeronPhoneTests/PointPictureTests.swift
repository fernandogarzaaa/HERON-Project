import XCTest
@testable import HeronPhone

@MainActor
final class PointPictureTests: XCTestCase {
    /// Pictures that take as long to open as the test wants.
    @MainActor private final class Slow {
        private var waiting: [String: CheckedContinuation<Data?, Never>] = [:]
        func open(_ name: String) async -> Data? { await withCheckedContinuation { waiting[name] = $0 } }
        func finish(_ name: String, _ data: Data?) async {
            for _ in 0..<500 where waiting[name] == nil { try? await Task.sleep(for: .milliseconds(5)) }
            waiting.removeValue(forKey: name)?.resume(returning: data)
        }
    }

    private let slow = Slow(), picture = PointPicture()
    private func choose(_ name: String) -> Task<Void, Never> {
        Task { [slow, picture] in
            await picture.take(failed: "It could not be opened.", { await slow.open(name) }, read: { [SharedThing(name: String(decoding: $0, as: UTF8.self))] })
        }
    }

    func testNothingIsReadyWhileAnotherPictureIsOpened() async {
        let first = choose("a")
        await slow.finish("a", Data("a".utf8))
        await first.value
        XCTAssertEqual(picture.things.map(\.name), ["a"])
        XCTAssertFalse(picture.reading)
        let second = choose("b")
        for _ in 0..<500 where !picture.reading { try? await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(picture.reading, "the picture before it is not sent now")
        await slow.finish("b", nil)
        await second.value
        XCTAssertEqual(picture.things.map(\.name), ["a"])
        XCTAssertEqual(picture.problem, "It could not be opened. You still see the picture from before.")
        XCTAssertFalse(picture.reading)
    }

    func testAnEarlierPictureThatIsSlowNeverTakesThePlaceOfALaterOne() async {
        let b = choose("b")
        for _ in 0..<500 where !picture.reading { try? await Task.sleep(for: .milliseconds(5)) }
        let c = choose("c")
        await slow.finish("c", Data("c".utf8))
        await c.value
        XCTAssertEqual(picture.things.map(\.name), ["c"])
        await slow.finish("b", Data("b".utf8))
        await b.value
        XCTAssertEqual(picture.things.map(\.name), ["c"])
        XCTAssertNil(picture.problem, "nothing is said of a picture that is not wanted any more")

        let d = choose("d")
        for _ in 0..<500 where !picture.reading { try? await Task.sleep(for: .milliseconds(5)) }
        picture.clear()
        await slow.finish("d", Data("d".utf8))
        await d.value
        XCTAssertTrue(picture.things.isEmpty, "the owner went back to the camera")
    }

    func testASoundEndsAtThirtySecondsExactly() {
        var sound = Data(count: VoiceSamples.most - 4)
        let samples = [Int16](repeating: 0x0102, count: 2_048)
        XCTAssertNotNil(samples.withUnsafeBufferPointer { VoiceSamples.add($0, to: &sound) })
        XCTAssertEqual(sound.count, 1_440_000)
        XCTAssertEqual(Array(sound.suffix(4)), [2, 1, 2, 1])
        XCTAssertNil(samples.withUnsafeBufferPointer { VoiceSamples.add($0, to: &sound) })
        XCTAssertEqual(sound.count, 1_440_000)
    }
}
