import XCTest
@testable import HeronPhone

/// Deterministic SplitMix64 PRNG matching Rust's `src/bug_props/gen.rs`.
private struct PhonePropRng {
    private var state: UInt64
    init(seed: UInt64) { self.state = seed }

    mutating func next() -> UInt64 {
        state = state &+ 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func below(_ n: Int) -> Int { Int(next() % UInt64(n)) }
    mutating func bool() -> Bool { (next() & 1) == 1 }
    mutating func pick<T>(_ items: [T]) -> T { items[below(items.count)] }
}

/// Property-based tests for HeronPhone's wire models, fail-closed approval decoding,
/// and iPhone approval UI safety invariants.
final class PhoneUIPropertyTests: XCTestCase {

    func testHelloDecoderResilienceAndFailClosedApproving() throws {
        let baseSeed: UInt64 = 0x5048_4F4E_4500_0001
        var rng = PhonePropRng(seed: baseSeed)
        let unknownApproving = ["maybe", "always", "auto", "ON", "YES", "1", "", "waiting_v2", "trusted"]
        let validApproving: [(String, Approving)] = [("off", .off), ("waiting", .waiting), ("on", .on)]

        for i in 0..<200 {
            let useUnknown = rng.bool()
            let approvingRaw: String
            let expected: Approving
            if useUnknown {
                approvingRaw = rng.pick(unknownApproving)
                expected = .off // MUST fail closed on any unrecognized value
            } else {
                let pair = rng.pick(validApproving)
                approvingRaw = pair.0
                expected = pair.1
            }

            let json: [String: Any] = [
                "computer": "Mac-\(i)",
                "hosts": ["127.0.0.1", "mac-\(i).local"],
                "ready": rng.bool(),
                "approving": approvingRaw,
                "unknown_future_field_\(i)": "ignored-safely",
                "nested_future": ["a": i, "b": true],
            ]
            let data = try JSONSerialization.data(withJSONObject: json)
            let decoded = try JSONDecoder().decode(Hello.self, from: data)
            XCTAssertEqual(decoded.computer, "Mac-\(i)", "seed=\(baseSeed) iter=\(i)")
            XCTAssertEqual(decoded.approving, expected, "seed=\(baseSeed) iter=\(i): raw='\(approvingRaw)' must decode safely")
        }
    }

    func testRelayCodableRoundTripProperties() throws {
        let baseSeed: UInt64 = 0x5048_4F4E_4500_0002
        var rng = PhonePropRng(seed: baseSeed)
        let hosts = ["relay.example.com", "https://relay.heron.app", "http://127.0.0.1:8080", "relay-2.internal"]
        let alphabet = Array("abcdefghijklmnopqrstuvwxyz0123456789-_")

        for i in 0..<200 {
            let roomLen = 4 + rng.below(24)
            let keyLen = 8 + rng.below(32)
            let room = String((0..<roomLen).map { _ in rng.pick(alphabet) })
            let key = String((0..<keyLen).map { _ in rng.pick(alphabet) })
            let relay = Relay(url: rng.pick(hosts), room: room, key: key)

            let encoded = try JSONEncoder().encode(relay)
            let decoded = try JSONDecoder().decode(Relay.self, from: encoded)
            XCTAssertEqual(decoded, relay, "seed=\(baseSeed) iter=\(i): Relay Codable round-trip mismatch")
        }
    }

    func testPhoneApprovalViewsNeverDefaultActionOrFocused() throws {
        let viewsDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/HeronPhone/Views")

        let fm = FileManager.default
        let enumerator = try XCTUnwrap(fm.enumerator(at: viewsDir, includingPropertiesForKeys: nil))
        var scanned = 0

        for case let url as URL in enumerator where url.pathExtension == "swift" {
            scanned += 1
            let content = try String(contentsOf: url, encoding: .utf8)
            let lines = content.components(separatedBy: .newlines)
            for (idx, line) in lines.enumerated() {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("//") { continue }
                let hasDefaultOrFocus = line.contains(".keyboardShortcut(.defaultAction)") || line.contains(".focused(")
                guard hasDefaultOrFocus else { continue }
                if line.contains("role: .cancel") || line.contains(#"Button("Cancel""#) || line.contains(#"Button("Done""#) {
                    continue
                }
                let start = max(0, idx - 6)
                let ctx = lines[start...idx].joined(separator: "\n").lowercased()
                let isApprovalButton = ctx.contains("button(") && (
                    ctx.contains("approve") || ctx.contains("allow") || ctx.contains("grant") || ctx.contains("authorize")
                )
                XCTAssertFalse(
                    isApprovalButton,
                    "iPhone safety invariant violated at \(url.lastPathComponent):\(idx + 1): approval button must never be .defaultAction or .focused"
                )
            }
        }
        XCTAssertGreaterThan(scanned, 5, "Expected to scan HeronPhone/Views Swift files")
    }
}
