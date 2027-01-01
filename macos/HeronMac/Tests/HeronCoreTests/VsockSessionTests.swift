import Darwin
import XCTest
@testable import HeronCore

/// The host end of the guest agent, over a socket pair in place of a VM.
final class VsockSessionTests: XCTestCase {
    private func pair() -> (session: VsockSession, guest: Int32) {
        var ends: [Int32] = [-1, -1]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &ends), 0)
        let session = VsockSession()
        session.adopt(ends[0])
        return (session, ends[1])
    }

    private func say(_ text: String, on guest: Int32) {
        let bytes = Array(text.utf8)
        XCTAssertEqual(Darwin.write(guest, bytes, bytes.count), bytes.count)
    }

    func testAnswersToAnEarlierRequestAreSkipped() async throws {
        let (session, guest) = pair()
        defer { close(guest) }
        say(#"{"v":1,"id":"old","stream":"stdout","data":"late"}"# + "\n" + #"{"v":1,"id":"old","stream":"exit","code":0}"# + "\n", on: guest)
        say(#"{"v":1,"id":"new","stream":"stdout","data":"mine"}"# + "\n" + #"{"v":1,"id":"new","stream":"exit","code":3}"# + "\n", on: guest)
        let transcript = try await session.roundTrip(VMFrames.execLine(id: "new", command: "true", timeout: 1), id: "new", timeout: 5)
        let answer = try VMFrames.collect(transcript: transcript)
        XCTAssertEqual(answer.stdout, "mine")
        XCTAssertEqual(answer.code, 3)
    }

    func testATimeoutClosesTheConnection() async throws {
        let (session, guest) = pair()
        defer { close(guest) }
        do {
            _ = try await session.roundTrip(VMFrames.execLine(id: "a", command: "true", timeout: 1), id: "a", timeout: 0.2)
            XCTFail("answered without a guest")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("timed out"), error.localizedDescription)
        }
        // The guest reads the request, then the end, and connects again.
        let size = 4096
        var buffer = [UInt8](repeating: 0, count: size)
        XCTAssertGreaterThan(Darwin.read(guest, &buffer, size), 0)
        XCTAssertEqual(Darwin.read(guest, &buffer, size), 0)
        do {
            _ = try await session.roundTrip(VMFrames.execLine(id: "b", command: "true", timeout: 1), id: "b", timeout: 0.2)
            XCTFail("answered without a connection")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("not connected"), error.localizedDescription)
        }
    }

    func testAGuestThatStopsReadingDoesNotHoldTheHost() async throws {
        let (session, guest) = pair()
        defer { close(guest) }
        do {
            _ = try await session.roundTrip(Data(repeating: 0x20, count: 4_000_000), id: "a", timeout: 0.3)
            XCTFail("sent without a reader")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("timed out"), error.localizedDescription)
        }
    }
}
