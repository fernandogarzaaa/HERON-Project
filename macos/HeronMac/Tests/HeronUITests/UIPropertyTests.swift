import XCTest
import HeronCore
@testable import HeronUI

/// Deterministic SplitMix64 PRNG matching Rust's `src/bug_props/gen.rs` so any
/// failing UI property test prints a reproducible seed.
private struct UIPropRng {
    private var state: UInt64
    init(seed: UInt64) { self.state = seed }

    mutating func next() -> UInt64 {
        state = state &+ 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func below(_ n: Int) -> Int {
        precondition(n > 0)
        return Int(next() % UInt64(n))
    }

    mutating func bool() -> Bool { (next() & 1) == 1 }

    mutating func pick<T>(_ items: [T]) -> T {
        items[below(items.count)]
    }
}

/// Property-based tests for HeronMac's UI logic: approval copy & safety invariants,
/// avatar state machine transitions, approval-button focus/defaultAction safety,
/// and theme token integrity.
final class UIPropertyTests: XCTestCase {

    // MARK: - 1. ApprovalCopy safety & clarity invariants

    func testApprovalCopySafetyAndClarityProperties() {
        let tools = [
            "write_file", "edit_file", "shell", "run_command",
            "create_artifact", "update_artifact", "send_email", "draft_email",
            "browser_sign_in", "browser_click", "computer_act",
            "read_file", "list_dir", "search_files", "find_files",
            "remember", "forget", "schedule_add", "schedule_remove",
            "task_add", "task_update", "web_search", "web_fetch",
            "mcp__notion__delete_page", "mcp__gmail__send_message",
            "mcp__stripe__purchase_item", "custom_tool", "delete_records",
        ]
        let risks = [
            "write", "sensitive-write", "sensitive", "DANGEROUS",
            "refused", "forbidden", "external", "egress",
            "exec", "state", "network", "outside", "low", "",
        ]
        let summaries = [
            "", "   ", "plan.md", "/tmp/a/b/c/secret.txt",
            "very_long_filename_that_exceeds_forty_characters_easily_here.txt",
            "line1\nline2", "Do something?", "Already clean summary",
        ]
        let details = [
            "", "App: Notion\nTool: delete_page\nMore",
            "Server: mcp.example.com\nTool: send_email",
            "arbitrary detail",
        ]
        let sites: [String?] = [nil, "", "example.com", "github.com"]
        let siteTexts: [String?] = [nil, "", "Only on this site"]

        let baseSeed: UInt64 = 0x5549_5052_4F50_0001
        var rng = UIPropRng(seed: baseSeed)

        for i in 0..<400 {
            let tool = rng.pick(tools)
            let risk = rng.pick(risks)
            let summary = rng.pick(summaries)
            let detail = rng.pick(details)
            let canAlways = rng.bool()
            let alwaysSite = rng.pick(sites)
            let alwaysSiteText = rng.pick(siteTexts)

            let req = ApprovalRequest(
                id: "req-\(i)",
                tool: tool,
                summary: summary,
                risk: risk,
                detail: detail,
                alwaysRule: canAlways ? "rule-\(i)" : nil,
                canAlways: canAlways,
                canSession: rng.bool(),
                tainted: rng.bool(),
                outsideSource: rng.bool() ? "web" : nil,
                reason: rng.bool() ? "Testing reason" : nil,
                sessionID: "sess-\(i % 5)",
                alwaysText: canAlways ? "Always allow this" : nil,
                alwaysSerious: rng.bool(),
                alwaysSite: alwaysSite,
                alwaysSiteText: alwaysSiteText
            )

            // Property 1a: title is never empty and never contains raw newlines
            let title = ApprovalCopy.title(req)
            XCTAssertFalse(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                           "seed=\(baseSeed) iter=\(i): empty title for tool=\(tool) risk=\(risk)")
            XCTAssertFalse(title.contains("\n"),
                           "seed=\(baseSeed) iter=\(i): title contains newline: \(title)")

            // Property 1b: high-risk primary button NEVER says generic "Allow"
            let primary = ApprovalCopy.primaryTitle(req)
            XCTAssertFalse(primary.isEmpty, "seed=\(baseSeed) iter=\(i): empty primaryTitle")
            if req.isHighRisk && tool != "draft_email" && tool != "browser_sign_in" {
                XCTAssertNotEqual(primary, "Allow",
                                  "seed=\(baseSeed) iter=\(i): high-risk tool=\(tool) risk=\(risk) must not use generic 'Allow'")
            }

            // Property 1c: impact list is always non-empty
            let impacts = ApprovalCopy.impact(req)
            XCTAssertFalse(impacts.isEmpty, "seed=\(baseSeed) iter=\(i): empty impact for tool=\(tool) risk=\(risk)")

            // Property 1d: siteChoice is nil unless canAlways AND both site & text are non-empty
            let expectSite = canAlways && !(alwaysSite ?? "").isEmpty && !(alwaysSiteText ?? "").isEmpty
            XCTAssertEqual(req.siteChoice != nil, expectSite,
                           "seed=\(baseSeed) iter=\(i): siteChoice invariant violated")
        }
    }

    // MARK: - 2. AvatarStateMachine transition & determinism properties

    func testAvatarStateMachineTransitionProperties() {
        let baseSeed: UInt64 = 0x5549_5052_4F50_0002
        var rng = UIPropRng(seed: baseSeed)

        for trial in 0..<150 {
            let start = Date(timeIntervalSince1970: 1_700_000_000 + Double(trial * 100))
            var now = start
            var machine = AvatarStateMachine()
            var trace: [(CoreEvent, Date)] = []
            var openApprovalIDs: [String] = []
            var seq = 0

            let steps = 10 + rng.below(26)
            for _ in 0..<steps {
                seq += 1
                now = now.addingTimeInterval(Double(rng.below(4)))
                let runID = "run-\(rng.below(3))"
                let sessionID = "sess-\(rng.below(3))"
                let choice = rng.below(10)

                let event: CoreEvent
                switch choice {
                case 0:
                    event = CoreEvent(seq: seq, sessionID: sessionID, runID: runID, kind: .session(id: sessionID, runID: runID))
                case 1:
                    event = CoreEvent(seq: seq, sessionID: sessionID, runID: runID, kind: .text("hello"))
                case 2:
                    event = CoreEvent(seq: seq, sessionID: sessionID, runID: runID, kind: .toolStart(id: "t-\(seq)", name: "read_file", summary: "s", risk: "low"))
                case 3:
                    let aid = "app-\(seq)"
                    openApprovalIDs.append(aid)
                    let req = ApprovalRequest(id: aid, tool: "write_file", summary: "a.txt", risk: "write", detail: "", alwaysRule: nil, canAlways: false, canSession: false, tainted: false, outsideSource: nil, reason: nil, sessionID: sessionID)
                    event = CoreEvent(seq: seq, sessionID: sessionID, runID: runID, kind: .approval(req))
                case 4:
                    let aid = openApprovalIDs.isEmpty ? "app-missing" : rng.pick(openApprovalIDs)
                    openApprovalIDs.removeAll { $0 == aid }
                    event = CoreEvent(seq: seq, sessionID: sessionID, runID: runID, kind: .approvalResolved(id: aid, decision: "once"))
                case 5:
                    let aid = openApprovalIDs.isEmpty ? "app-missing" : rng.pick(openApprovalIDs)
                    openApprovalIDs.removeAll { $0 == aid }
                    event = CoreEvent(seq: seq, sessionID: sessionID, runID: runID, kind: .approvalParked(id: aid, parkedID: seq))
                case 6:
                    event = CoreEvent(seq: seq, sessionID: sessionID, runID: runID, kind: .done(text: "done", title: nil))
                case 7:
                    event = CoreEvent(seq: seq, sessionID: sessionID, runID: runID, kind: .cancelled)
                case 8:
                    event = CoreEvent(seq: seq, sessionID: sessionID, runID: runID, kind: .error("boom"))
                default:
                    event = CoreEvent(seq: seq, sessionID: sessionID, runID: runID, kind: .runEnd)
                }

                machine.handle(event, now: now)
                trace.append((event, now))

                // Invariant 2a: pending approvals dominate every non-error state
                if !machine.pendingApprovals.isEmpty && machine.state != .error {
                    XCTAssertEqual(machine.state, .awaitingApproval,
                                   "seed=\(baseSeed) trial=\(trial) seq=\(seq): pending approvals must keep state=.awaitingApproval")
                }

                // Invariant 2b: error state always has errorSince and resets at deadline
                if machine.state == .error {
                    XCTAssertNotNil(machine.errorSince, "seed=\(baseSeed) trial=\(trial): error state missing errorSince")
                    if let deadline = machine.errorDeadline {
                        var copy = machine
                        copy.tick(at: deadline)
                        XCTAssertNotEqual(copy.state, .error, "seed=\(baseSeed) trial=\(trial): tick at deadline did not clear error")
                        XCTAssertNil(copy.errorSince)
                    }
                }
            }

            // Invariant 2c: deterministic replay produces identical state
            var replay = AvatarStateMachine()
            for (ev, ts) in trace { replay.handle(ev, now: ts) }
            XCTAssertEqual(machine, replay, "seed=\(baseSeed) trial=\(trial): replay diverged")

            // Invariant 2d: rebuild with empty truth always converges to clean .idle
            machine.rebuild(running: [], approvals: [])
            XCTAssertEqual(machine.state, .idle)
            XCTAssertTrue(machine.activeRuns.isEmpty)
            XCTAssertTrue(machine.pendingApprovals.isEmpty)
            XCTAssertNil(machine.errorSince)
        }
    }

    // MARK: - 3. Approval UI source-level safety invariant (never defaultAction or focused)

    func testApprovalButtonsNeverDefaultActionOrFocused() throws {
        let viewsDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/HeronUI/Views")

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
                // Safe dismiss/cancel buttons are explicitly allowed to be defaultAction
                if line.contains("role: .cancel") || line.contains(#"Button("Cancel""#) || line.contains(#"Button("Done""#) || line.contains(#"Button("Close""#) {
                    continue
                }
                let start = max(0, idx - 6)
                let ctx = lines[start...idx].joined(separator: "\n").lowercased()
                let isApprovalButton = ctx.contains("button(") && (
                    ctx.contains("approve") || ctx.contains("allow") || ctx.contains("grant") || ctx.contains("authorize")
                )
                XCTAssertFalse(
                    isApprovalButton,
                    "Safety invariant violated at \(url.lastPathComponent):\(idx + 1): approval button must never be .defaultAction or .focused"
                )
            }
        }
        XCTAssertGreaterThan(scanned, 10, "Expected to scan HeronUI/Views Swift files")
    }

    // MARK: - 4. Theme token structural invariants

    func testThemeTokensStructuralProperties() {
        let expectedCount = GeneratedTokens.neutralRoles.count
        XCTAssertGreaterThan(expectedCount, 0)
        for (theme, modes) in GeneratedTokens.neutrals {
            XCTAssertFalse(modes.isEmpty, "Theme \(theme) has no modes")
            for (mode, palette) in modes {
                XCTAssertEqual(palette.count, expectedCount, "Theme \(theme)/\(mode) neutral role count mismatch")
                for color in palette {
                    XCTAssertLessThanOrEqual(color, 0xFF_FFFF, "Theme \(theme)/\(mode) color out of 24-bit RGB range")
                }
            }
        }
        for (accent, values) in GeneratedTokens.accents {
            XCTAssertFalse(values.isEmpty, "Accent \(accent) is empty")
            for (key, color) in values {
                XCTAssertLessThanOrEqual(color, 0xFF_FFFF, "Accent \(accent).\(key) color out of 24-bit RGB range")
            }
        }
    }
}
