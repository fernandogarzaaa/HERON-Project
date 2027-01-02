import XCTest
@testable import HeronCore

/// The recorded API responses in `tests/fixtures/api/` (written by Ut from a live core), found from this file's path:
/// Tests/HeronCoreTests/<file> → HeronCoreTests → Tests → HeronMac → macos → repository root.
enum Fixtures {
    static let directory: URL = {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { url.deleteLastPathComponent() }
        return url.appendingPathComponent("tests/fixtures/api", isDirectory: true)
    }()

    static func data(_ name: String) throws -> Data { try Data(contentsOf: directory.appendingPathComponent(name)) }
    static func text(_ name: String) throws -> String { String(decoding: try data(name), as: UTF8.self) }
    static func names() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { !$0.hasPrefix(".") }.sorted()
    }
}

final class ModelDecodingTests: XCTestCase {
    // MARK: Every recorded file

    /// Each fixture file has a decoder here, and decoding it must not throw. A new fixture with no decoder fails
    /// this test, so a recording can't be added and then go unchecked.
    func testEveryFixtureFileDecodes() throws {
        let decoders: [String: (Data) throws -> Void] = [
            "state.json": { _ = try CoreWire.state($0) },
            "sessions.json": { _ = try CoreWire.sessions($0) },
            "session.json": { _ = try CoreWire.session($0) },
            "approvals.json": { _ = try CoreWire.parkedApprovals($0) },
            "audit.json": { _ = try CoreWire.audit($0) },
            "agents.json": { _ = try CoreWire.agents($0) },
            "grants.json": { _ = try CoreWire.grants($0) },
            "nevers.json": { _ = try CoreWire.nevers($0) },
            "ask-rules.json": { _ = try CoreWire.askRules($0) },
            "persona.json": { _ = try CoreWire.persona($0) },
            "providers.json": { _ = try CoreWire.providers($0, settings: nil) },
            "risk-notice.json": { _ = try CoreWire.riskNotice($0) },
            "settings.json": { _ = try CoreWire.settings($0) },
            "today.json": { _ = try CoreWire.today($0) },
            "events-approval.jsonl": { _ = try CoreWire.events(jsonLines: String(decoding: $0, as: UTF8.self)) },
            "events-error.jsonl": { _ = try CoreWire.events(jsonLines: String(decoding: $0, as: UTF8.self)) },
            "events-logged-out.jsonl": { _ = try CoreWire.events(jsonLines: String(decoding: $0, as: UTF8.self)) },
        ]
        let names = try Fixtures.names()
        XCTAssertFalse(names.isEmpty, "no fixtures found at \(Fixtures.directory.path)")
        for name in names {
            // The intelligence routes' recordings live in their own folder; every file in it needs a decoder too.
            if name == "intelligence" { try checkIntelligenceFixtures(); continue }
            guard let decode = decoders[name] else { XCTFail("tests/fixtures/api/\(name) has no decoder in ModelDecodingTests"); continue }
            XCTAssertNoThrow(try decode(try Fixtures.data(name)), name)
        }
        XCTAssertTrue(names.contains("intelligence"), "intelligence is expected in tests/fixtures/api/ but missing")
        for name in decoders.keys where !names.contains(name) { XCTFail("\(name) is expected in tests/fixtures/api/ but missing") }
    }

    /// Typed decoders where the app decodes a type; where the app reads untyped JSON, the fields its views read.
    private func checkIntelligenceFixtures() throws {
        struct Projects: Decodable { let projects: [IntelligenceProject] }
        struct Context: Decodable { let entries: [ProjectContextEntry] }
        struct Executions: Decodable { let executions: [IntelligenceExecution] }
        let json = { (data: Data) throws -> IntelligenceJSON in try JSONDecoder().decode(IntelligenceJSON.self, from: data) }
        let decoders: [String: (Data) throws -> Void] = [
            "projects.json": { XCTAssertFalse(try JSONDecoder().decode(Projects.self, from: $0).projects.isEmpty) },
            "project.json": { _ = try JSONDecoder().decode(IntelligenceProject.self, from: $0) },
            "context.json": { XCTAssertFalse(try JSONDecoder().decode(Context.self, from: $0).entries.isEmpty) },
            "executions.json": { XCTAssertFalse(try JSONDecoder().decode(Executions.self, from: $0).executions.isEmpty) },
            "execution-detail.json": { _ = try JSONDecoder().decode(IntelligenceExecutionDetail.self, from: $0) },
            "execution-interrupted.json": { _ = try JSONDecoder().decode(IntelligenceExecutionDetail.self, from: $0) },
            "memory-explanation.json": {
                let e = try json($0)
                XCTAssertNotNil(e["memory"]["content"].text, "explanation has memory.content")
                XCTAssertNotNil(e["basis"].text, "explanation has a basis")
                guard case .array = e["evidence_refs"] else { return XCTFail("explanation has an evidence_refs list") }
            },
            "triggers.json": { XCTAssertFalse(try json($0)["triggers"].values.isEmpty, "triggers list is present") },
            "plan-request.json": { XCTAssertFalse(try json($0)["workflow"]["steps"].values.isEmpty, "plan request has steps") },
        ]
        let folder = Fixtures.directory.appendingPathComponent("intelligence", isDirectory: true)
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { !$0.hasPrefix(".") }.sorted()
        for name in names {
            guard let decode = decoders[name] else { XCTFail("tests/fixtures/api/intelligence/\(name) has no decoder in ModelDecodingTests"); continue }
            XCTAssertNoThrow(try decode(try Data(contentsOf: folder.appendingPathComponent(name))), "intelligence/\(name)")
        }
        for name in decoders.keys where !names.contains(name) { XCTFail("intelligence/\(name) is expected in tests/fixtures/api/intelligence/ but missing") }
    }

    // MARK: Values, so a lenient decoder can't pass by returning defaults

    func testStateReadsTheUnrestrictedModeObjectAndFallsBackToTheBoolean() throws {
        let shaped = try CoreWire.state(Data(#"{"name":"Heron","version":"1","model":"m","mode":"ask","workspace":"/w","paused":false,"waiting":0,"unread":0,"memories":0,"onboarded":true,"risk_notice_accepted":true,"sandbox":"seatbelt","has_key":true,"unrestricted":true,"unrestricted_mode":{"active":true,"expires_at":1800003600,"remaining_secs":3600,"expired":false}}"#.utf8))
        XCTAssertTrue(shaped.unrestricted)
        XCTAssertEqual(shaped.unrestrictedUntil, Date(timeIntervalSince1970: 1_800_003_600))

        let remainingOnly = try CoreWire.state(Data(#"{"name":"Heron","version":"1","model":"m","mode":"ask","workspace":"/w","paused":false,"waiting":0,"unread":0,"memories":0,"onboarded":true,"risk_notice_accepted":true,"sandbox":"seatbelt","has_key":true,"unrestricted_mode":{"active":true,"expires_at":null,"remaining_secs":120,"expired":false}}"#.utf8))
        XCTAssertTrue(remainingOnly.unrestricted)
        XCTAssertNotNil(remainingOnly.unrestrictedUntil)

        let expired = try CoreWire.state(Data(#"{"name":"Heron","version":"1","model":"m","mode":"ask","workspace":"/w","paused":false,"waiting":0,"unread":0,"memories":0,"onboarded":true,"risk_notice_accepted":true,"sandbox":"seatbelt","has_key":true,"unrestricted":false,"unrestricted_mode":{"active":false,"expires_at":1,"remaining_secs":0,"expired":true}}"#.utf8))
        XCTAssertFalse(expired.unrestricted)

        let legacy = try CoreWire.state(Data(#"{"name":"Heron","version":"1","model":"m","mode":"ask","workspace":"/w","paused":false,"waiting":0,"unread":0,"memories":0,"onboarded":true,"risk_notice_accepted":true,"sandbox":"seatbelt","has_key":true,"unrestricted":true,"unrestricted_until":1800003600}"#.utf8))
        XCTAssertTrue(legacy.unrestricted)
        XCTAssertEqual(legacy.unrestrictedUntil, Date(timeIntervalSince1970: 1_800_003_600))

        let old = try CoreWire.state(Data(#"{"name":"Heron","version":"1","model":"m","mode":"ask","workspace":"/w","paused":false,"waiting":0,"unread":0,"memories":0,"onboarded":true,"risk_notice_accepted":true,"sandbox":"seatbelt","has_key":true,"unrestricted":true}"#.utf8))
        XCTAssertTrue(old.unrestricted)
        XCTAssertNil(old.unrestrictedUntil)
    }

    func testState() throws {
        let s = try CoreWire.state(try Fixtures.data("state.json"))
        XCTAssertEqual(s.name, "Heron")
        XCTAssertEqual(s.version, "0.3.1")
        XCTAssertEqual(s.model, "anthropic/claude-sonnet-5.5")
        XCTAssertEqual(s.mode, .ask)
        XCTAssertEqual(s.sandbox, "seatbelt")
        XCTAssertTrue(s.sandboxOn)
        XCTAssertEqual(s.waiting, 1)
        XCTAssertEqual(s.unread, 0)
        XCTAssertEqual(s.memories, 1)
        XCTAssertFalse(s.onboarded)
        XCTAssertTrue(s.riskNoticeAccepted)
        XCTAssertTrue(s.hasKey)
        XCTAssertFalse(s.paused)
        XCTAssertEqual(s.workspace, "/tmp/heron-fixture/ws")
    }

    func testUnrestrictedModeFromBothEndpointsAndOlderCores() throws {
        for name in ["state.json", "settings.json"] {
            var fixture = try XCTUnwrap(JSONSerialization.jsonObject(with: Fixtures.data(name)) as? [String: Any])
            func read() throws -> (Bool, UnrestrictedMode?) {
                let data = try JSONSerialization.data(withJSONObject: fixture)
                if name == "state.json" {
                    let state = try CoreWire.state(data)
                    return (state.unrestricted, state.unrestrictedMode)
                }
                let settings = try CoreWire.settings(data)
                return (settings.unrestricted, settings.unrestrictedMode)
            }

            let (initiallyActive, idle) = try read()
            XCTAssertFalse(initiallyActive)
            XCTAssertEqual(idle?.active, false)
            XCTAssertEqual(idle?.expired, false)
            XCTAssertNil(idle?.expiresAt)

            fixture["unrestricted_mode"] = nil
            fixture["unrestricted"] = true
            let (legacy, missing) = try read()
            XCTAssertTrue(legacy)
            XCTAssertNil(missing)

            fixture["unrestricted"] = nil
            fixture["unrestricted_mode"] = ["active": true, "expires_at": 1_900_000_000, "remaining_secs": 7, "expired": false] as [String: Any]
            let (active, timed) = try read()
            XCTAssertTrue(active)
            XCTAssertEqual(timed?.activeUntil, Date(timeIntervalSince1970: 1_900_000_000))
            XCTAssertEqual(timed?.remainingSecs, 7)

            fixture["unrestricted_mode"] = ["active": false, "expires_at": 1_900_000_000, "remaining_secs": 0, "expired": true] as [String: Any]
            let (stillOn, ended) = try read()
            XCTAssertFalse(stillOn)
            XCTAssertEqual(ended?.expired, true)
            XCTAssertEqual(ended?.expiresAt, 1_900_000_000)
            XCTAssertNil(ended?.activeUntil)
        }
    }

    func testStateModelLabelIsDecodedFromTheRecording() throws {
        let s = try CoreWire.state(try Fixtures.data("state.json"))
        XCTAssertEqual(s.modelLabel, "anthropic/claude-sonnet-5.5", "the recorded core serves model_label")
        XCTAssertEqual(s.modelDisplayName, s.modelLabel)
    }

    func testStateWithoutAModelLabelFallsBackToTheModel() throws {
        // A core from before model_label: the same recording with the key removed.
        let lines = String(decoding: try Fixtures.data("state.json"), as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false)
        let json = lines.filter { !$0.contains("\"model_label\"") }.joined(separator: "\n")
        let s = try CoreWire.state(Data(json.utf8))
        XCTAssertNil(s.modelLabel, "an older core doesn't serve it")
        XCTAssertEqual(s.modelDisplayName, "anthropic/claude-sonnet-5.5")
    }

    func testStateModelLabelIsUsedWhenItDiffersFromTheModel() throws {
        let json = String(decoding: try Fixtures.data("state.json"), as: UTF8.self)
            .replacingOccurrences(of: "\"model_label\": \"anthropic/claude-sonnet-5.5\"", with: "\"model_label\": \"Claude Code\"")
        let s = try CoreWire.state(Data(json.utf8))
        XCTAssertEqual(s.modelLabel, "Claude Code")
        XCTAssertEqual(s.modelDisplayName, "Claude Code")
        XCTAssertEqual(s.model, "anthropic/claude-sonnet-5.5", "the model name is still there")
    }

    func testAnEmptyModelLabelFallsBackToTheModel() {
        var s = CoreState(name: "H", version: "1", model: "gpt-4o", modelLabel: "  ", mode: .ask, workspace: "/w", paused: false,
                          waiting: 0, unread: 0, memories: 0, onboarded: true, riskNoticeAccepted: true, sandbox: "seatbelt", hasKey: true)
        XCTAssertEqual(s.modelDisplayName, "gpt-4o")
        s.modelLabel = "Codex"
        XCTAssertEqual(s.modelDisplayName, "Codex")
    }

    /// The literals of heron-multi-account.md §9: the contract between the core and this app.
    func testOAuthProvidersDecodeTheContractLiterals() throws {
        let google = #"{"provider": "google", "client_configured": true, "read_only": true, "connected": true, "max_accounts": 5, "upgrade_pending": false, "accounts": [{"id": "68c0b45ff8d4a21e5bb2430d4507a770", "label": "you@gmail.com", "connected": true, "needs_sign_in": false}]}"#
        let microsoft = #"{"provider": "microsoft", "client_configured": false, "read_only": true, "connected": false, "max_accounts": 5, "upgrade_pending": true, "accounts": [{"id": "b71c0000000000000000000000000001", "label": null, "connected": false, "needs_sign_in": true}]}"#
        let yahoo = #"{"provider": "yahoo", "client_configured": false, "read_only": true, "connected": false, "max_accounts": 5, "upgrade_pending": false, "accounts": []}"#
        let providers = try CoreWire.oauthProviders(Data(#"{"providers": [\#(google), \#(microsoft), \#(yahoo)]}"#.utf8))
        XCTAssertEqual(providers, [
            OAuthProviderStatus(provider: .google, clientConfigured: true, readOnly: true, connected: true, maxAccounts: 5, upgradePending: false,
                                accounts: [OAuthAccount(id: "68c0b45ff8d4a21e5bb2430d4507a770", label: "you@gmail.com", connected: true, needsSignIn: false)]),
            OAuthProviderStatus(provider: .microsoft, clientConfigured: false, readOnly: true, connected: false, maxAccounts: 5, upgradePending: true,
                                accounts: [OAuthAccount(id: "b71c0000000000000000000000000001", label: nil, connected: false, needsSignIn: true)]),
        ], "an unknown provider is skipped")

        let added = #"{"status": "added", "provider": "google", "account_id": "68c0b45ff8d4a21e5bb2430d4507a770", "label": "you@gmail.com", "message": null, "first_sync": "running", "first_sync_message": null}"#
        XCTAssertEqual(try CoreWire.signInStatus(Data(added.utf8)),
                       SignInStatus(status: .added, provider: .google, accountID: "68c0b45ff8d4a21e5bb2430d4507a770", label: "you@gmail.com",
                                    message: nil, firstSync: .running, firstSyncMessage: nil), "account_id is read as accountID")
        let failedFirstSync = #"{"status": "renewed", "provider": "google", "account_id": "68c0b45ff8d4a21e5bb2430d4507a770", "label": null, "message": null, "first_sync": "failed", "first_sync_message": "Google answered HTTP 403."}"#
        let renewed = try CoreWire.signInStatus(Data(failedFirstSync.utf8))
        XCTAssertEqual(renewed.status, .renewed)
        XCTAssertEqual(renewed.firstSync, .failed)
        XCTAssertEqual(renewed.firstSyncMessage, "Google answered HTTP 403.")
        XCTAssertNil(renewed.label)
        let failed = #"{"status": "failed", "provider": "google", "account_id": null, "label": null, "message": "You signed in as a different account. Choose you@gmail.com in the account chooser.", "first_sync": null, "first_sync_message": null}"#
        let refused = try CoreWire.signInStatus(Data(failed.utf8))
        XCTAssertEqual(refused.status, .failed)
        XCTAssertEqual(refused.message, "You signed in as a different account. Choose you@gmail.com in the account chooser.")
        XCTAssertNil(refused.accountID)
        XCTAssertNil(refused.firstSync, "first_sync is null unless the sign-in was added or renewed")
        XCTAssertEqual(try CoreWire.signInStatus(Data(#"{"status": "waiting", "provider": "google", "account_id": null, "label": null, "message": null, "first_sync": null, "first_sync_message": null}"#.utf8)).status, .waiting)
        XCTAssertEqual(try CoreWire.signInStatus(Data(#"{"status": "expired"}"#.utf8)), SignInStatus(status: .expired), "an expired handle carries nothing else")
        XCTAssertThrowsError(try CoreWire.signInStatus(Data(#"{"status": "mystery"}"#.utf8)), "an unknown status fails loudly")

        let removed = try CoreWire.disconnectResult(Data(#"{"provider": "google", "account_id": "68c0b45ff8d4a21e5bb2430d4507a770", "removed_items": 41, "removed_memories": 3}"#.utf8))
        XCTAssertEqual(removed, DisconnectResult(removedItems: 41, removedMemories: 3))
    }

    func testOAuthProvidersFailLoudlyWhenAFieldIsMissing() {
        // `max_accounts` and `accounts` are required: a core that stops sending them is an error, not five accounts at most.
        let noCap = #"{"providers": [{"provider": "google", "client_configured": true, "read_only": true, "connected": false, "upgrade_pending": false, "accounts": []}]}"#
        XCTAssertThrowsError(try CoreWire.oauthProviders(Data(noCap.utf8)))
        let noNeedsSignIn = #"{"providers": [{"provider": "google", "client_configured": true, "read_only": true, "connected": true, "max_accounts": 5, "upgrade_pending": false, "accounts": [{"id": "a", "label": null, "connected": true}]}]}"#
        XCTAssertThrowsError(try CoreWire.oauthProviders(Data(noNeedsSignIn.utf8)))
    }

    func testOAuthStartOnlyAcceptsAnHTTPSAddress() throws {
        let start = try CoreWire.oauthStart(Data(#"{"provider":"google","authorization_url":"https://accounts.google.com/o/oauth2/v2/auth?x=1","attempt":"abc123","expires_in_seconds":600}"#.utf8))
        XCTAssertEqual(start.url.host, "accounts.google.com")
        XCTAssertEqual(start.attempt, "abc123", "the handle to poll comes with the page")
        for bad in ["file:///etc/passwd", "javascript:alert(1)", "http://accounts.example.com/x", "not a url"] {
            XCTAssertThrowsError(try CoreWire.oauthStart(Data(#"{"authorization_url":"\#(bad)","attempt":"abc123"}"#.utf8)), bad)
        }
    }

    func testTheMacCalendarSourceIsARowWhenTheCoreServesIt() throws {
        let json = #"{"calendar_local":{"connected":true,"indexed":12,"learned":0},"documents":{"connected":false,"folders":[],"indexed":0,"learned":0}}"#
        let rows = CoreWire.connections(Data(json.utf8))
        XCTAssertEqual(rows.map(\.id), ["documents", "calendar_local"])
        XCTAssertEqual(rows.last?.detail, "12 events indexed")
        XCTAssertEqual(rows.last?.connected, true)
    }

    func testCountsAreWrittenInTheRightNumber() {
        XCTAssertEqual(countPhrase(1, "item"), "1 item")
        XCTAssertEqual(countPhrase(0, "item"), "0 items")
        XCTAssertEqual(countPhrase(2, "message"), "2 messages")
        XCTAssertEqual(countPhrase(1, "entry", "entries"), "1 entry")
        XCTAssertEqual(countPhrase(2, "entry", "entries"), "2 entries")
        let one = #"{"computer":{"connected":true,"indexed":1},"calendar_local":{"connected":true,"indexed":1},"mail_local":{"connected":true,"indexed":1},"documents":{"connected":true,"folders":["/a"],"indexed":1},"calendar":{"connected":true,"indexed":1,"ics_connected":true,"ics_indexed":1}}"#
        let rows = Dictionary(uniqueKeysWithValues: CoreWire.connections(Data(one.utf8)).map { ($0.id, $0.detail) })
        XCTAssertEqual(rows["computer"], "1 system profile saved")
        XCTAssertEqual(rows["calendar"], "1 item indexed")
        XCTAssertEqual(rows["calendar_local"], "1 event indexed")
        XCTAssertEqual(rows["mail_local"], "1 message indexed")
        XCTAssertEqual(rows["documents"], "1 folder, 1 file indexed")
        let many = one.replacingOccurrences(of: "\"indexed\":1", with: "\"indexed\":3").replacingOccurrences(of: "\"ics_indexed\":1", with: "\"ics_indexed\":3")
        let plural = Dictionary(uniqueKeysWithValues: CoreWire.connections(Data(many.utf8)).map { ($0.id, $0.detail) })
        XCTAssertEqual(plural["computer"], "3 system profiles saved")
        XCTAssertEqual(plural["mail_local"], "3 messages indexed")
        XCTAssertEqual(plural["calendar_local"], "3 events indexed")
        XCTAssertEqual(plural["documents"], "1 folder, 3 files indexed")
    }

    func testTheMacMailSourceIsARowWhenTheCoreServesIt() throws {
        let rows = CoreWire.connections(Data(#"{"mail_local":{"connected":true,"indexed":42,"learned":0}}"#.utf8))
        XCTAssertEqual(rows.map(\.id), ["mail_local"])
        XCTAssertEqual([rows[0].name, rows[0].detail], ["Mac Mail", "42 messages indexed"])
    }

    func testMailAndCalendarRowsReadTheirOwnStateNotTheSignedInAccounts() throws {
        // Google is signed in (the combined flags are true) but no password mailbox and no calendar link exist.
        let json = #"{"email":{"connected":true,"address":null,"indexed":40,"imap_connected":false,"imap_host":null,"imap_indexed":0},"calendar":{"connected":true,"hosts":[],"indexed":9,"ics_connected":false,"ics_indexed":0}}"#
        let rows = CoreWire.connections(Data(json.utf8))
        XCTAssertEqual(rows.map(\.id), ["calendar", "email"])
        XCTAssertEqual(rows.map(\.connected), [false, false])
        XCTAssertEqual(rows[1].name, "iCloud Mail")
    }

    func testAnIcloudMailboxAndAGoogleAccountAreBothThere() throws {
        let icloud = #"{"email":{"connected":true,"address":"sam@icloud.com","indexed":5,"imap_connected":true,"imap_host":"imap.mail.me.com","imap_indexed":5}}"#
        let mail = try XCTUnwrap(CoreWire.connections(Data(icloud.utf8)).first)
        XCTAssertEqual([mail.name, mail.detail, "\(mail.connected)"], ["iCloud Mail", "sam@icloud.com", "true"])
        let other = #"{"email":{"connected":true,"address":"sam@work.example","indexed":5,"imap_connected":true,"imap_host":"mail.work.example","imap_indexed":5}}"#
        XCTAssertEqual(CoreWire.connections(Data(other.utf8)).first?.name, "Mailbox (mail.work.example)")
    }

    func testSandboxNoneIsOff() throws {
        let json = String(decoding: try Fixtures.data("state.json"), as: UTF8.self).replacingOccurrences(of: "\"seatbelt\"", with: "\"none\"")
        XCTAssertFalse(try CoreWire.state(Data(json.utf8)).sandboxOn)
    }

    func testAnUnknownModeFailsLoudly() throws {
        let json = String(decoding: try Fixtures.data("state.json"), as: UTF8.self).replacingOccurrences(of: "\"ask\"", with: "\"reckless\"")
        XCTAssertThrowsError(try CoreWire.state(Data(json.utf8)))
    }

    func testAMissingRequiredFieldFailsLoudly() throws {
        let json = String(decoding: try Fixtures.data("state.json"), as: UTF8.self).replacingOccurrences(of: "\"sandbox\"", with: "\"sandboxx\"")
        XCTAssertThrowsError(try CoreWire.state(Data(json.utf8)))
    }

    func testSessionsAndTheFoldedTranscript() throws {
        let list = try CoreWire.sessions(try Fixtures.data("sessions.json"))
        XCTAssertEqual(list.count, 1)
        XCTAssertEqual(list[0].id, "d7b37882d0ad")
        XCTAssertEqual(list[0].title, "Save a plan as plan.md")
        XCTAssertEqual(list[0].messages, 4)
        XCTAssertEqual(list[0].updatedAt, Date(timeIntervalSince1970: 1_795_043_277))

        // The recording has four raw messages (user, assistant with a call, the tool result, assistant text);
        // the chat shows two: the question, and one reply carrying its step.
        let detail = try CoreWire.session(try Fixtures.data("session.json"))
        XCTAssertEqual(detail.id, "d7b37882d0ad")
        XCTAssertFalse(detail.busy)
        XCTAssertFalse(detail.interrupted)
        XCTAssertEqual(detail.messages.map(\.role), ["user", "assistant"])
        XCTAssertEqual(detail.messages[0].content, "Save a plan as plan.md")
        XCTAssertEqual(detail.messages[1].content, "Done. Here is the result:\n\n```\nwrote 75 bytes to plan.md\n```")
        let step = try XCTUnwrap(detail.messages[1].toolCalls.first)
        XCTAssertEqual(detail.messages[1].toolCalls.count, 1)
        XCTAssertEqual(step.name, "write_file")
        XCTAssertEqual(step.summary, "write file · plan.md")
        XCTAssertEqual(step.ok, true, "the tool message that answers the call marks it done")
    }

    func testAFailedToolResultMarksTheStepFailed() throws {
        let json = """
        {"id":"s","title":"t","busy":false,"interrupted":false,"messages":[
          {"role":"user","content":"x"},
          {"role":"assistant","tool_calls":[{"id":"c1","type":"function","function":{"name":"read_file","arguments":"{\\"path\\":\\"a.txt\\"}"}}]},
          {"role":"tool","tool_call_id":"c1","content":"Error: no such file"}]}
        """
        let detail = try CoreWire.session(Data(json.utf8))
        XCTAssertEqual(detail.messages[1].toolCalls.first?.ok, false)
        XCTAssertEqual(detail.messages[1].content, "")
    }

    func testLiveApprovalsDecodeLikeTheirEvents() throws {
        // The shape `GET /api/approvals/live` returns: the `approval` event plus `session_id` and `run_id`.
        let body = #"""
        [{"type":"approval","id":"9f2c","tool":"write_file","summary":"Write live.txt","risk":"write","detail":"live.txt",
          "always_rule":"write_file:live.txt","can_always":true,"can_session":false,"tainted":true,"session_id":"s1","run_id":"r1"}]
        """#
        let list = try CoreWire.liveApprovals(Data(body.utf8))
        XCTAssertEqual(list.count, 1)
        XCTAssertEqual(list[0].id, "9f2c")
        XCTAssertEqual(list[0].sessionID, "s1")
        XCTAssertEqual(list[0].alwaysRule, "write_file:live.txt")
        XCTAssertTrue(list[0].canAlways)
        XCTAssertFalse(list[0].canSession)
        XCTAssertTrue(list[0].tainted)
        XCTAssertEqual(try CoreWire.liveApprovals(Data("[]".utf8)), [])
        XCTAssertThrowsError(try CoreWire.liveApprovals(Data(#"[{"type":"text","text":"x","session_id":"s1"}]"#.utf8)),
                             "only approval events belong in the list")
    }

    func testParkedApprovals() throws {
        let list = try CoreWire.parkedApprovals(try Fixtures.data("approvals.json"))
        XCTAssertEqual(list.count, 1)
        let a = list[0]
        XCTAssertEqual(a.id, 1)
        XCTAssertEqual(a.tool, "write_file")
        XCTAssertEqual(a.summary, "Write later.txt")
        XCTAssertEqual(a.detail, "later.txt")
        XCTAssertEqual(a.risk, "write")
        XCTAssertEqual(a.sessionID, "d7b37882d0ad")
        XCTAssertEqual(a.chat, "Save a plan as plan.md")
        XCTAssertEqual(a.origin, "user")
        XCTAssertEqual(a.status, "new")
        XCTAssertFalse(a.tainted)
        XCTAssertFalse(a.isHighRisk)
        XCTAssertEqual(a.timestamp, Date(timeIntervalSince1970: 1_795_043_277))
    }

    func testAudit() throws {
        let log = try CoreWire.audit(try Fixtures.data("audit.json"))
        XCTAssertTrue(log.intact)
        XCTAssertEqual(log.entries.count, 1)
        XCTAssertEqual(log.entries[0].tool, "write_file")
        XCTAssertEqual(log.entries[0].decision, "approved")
        XCTAssertEqual(log.entries[0].provider, "demo")
        XCTAssertEqual(log.entries[0].result, "wrote 75 bytes to plan.md")
        XCTAssertTrue(log.entries[0].isChange)
        XCTAssertFalse(log.entries[0].isRefused)
        XCTAssertEqual(log.entries[0].agentID, "heron")
        XCTAssertEqual(log.entries[0].agentName, "Heron")
        let older = """
        {"intact":true,"entries":[{"ts":1,"session_id":"s","tool":"read_file","args":"a","decision":"allowed","result":"ok","provider":"demo","cli_version":""}]}
        """
        let legacy = try CoreWire.audit(Data(older.utf8))
        XCTAssertEqual(legacy.entries[0].agentName, "Heron", "a core from before the agent field is Heron")
        XCTAssertFalse(legacy.entries[0].tainted, "a core from before the outside-content mark reads clean")
        XCTAssertFalse(log.entries[0].tainted)
    }

    func testAuditCarriesTheOutsideContentMark() throws {
        let json = """
        {"intact":true,"entries":[{"ts":2,"session_id":"s","tool":"write_file","args":"a","decision":"approved","result":"ok","provider":"demo","cli_version":"","tainted":true},{"ts":1,"session_id":"s","tool":"read_file","args":"a","decision":"allowed","result":"ok","provider":"demo","cli_version":"","tainted":false}]}
        """
        let log = try CoreWire.audit(Data(json.utf8))
        XCTAssertEqual(log.entries.map(\.tainted), [true, false])
    }

    func testEgress() throws {
        let json = """
        {"entries":[{"id":7,"ts":1,"host":"api.github.com","surface":"desktop","agent":"heron","session_id":"s","bytes":512,"decision":"allowed","approval_id":""},{"id":6,"ts":0,"host":"evil.example","surface":"daemon","agent":"mango","session_id":"t","bytes":0,"decision":"denied","approval_id":"a1"}]}
        """
        let rows = try CoreWire.egress(Data(json.utf8))
        XCTAssertEqual(rows.map(\.id), [7, 6])
        XCTAssertEqual(rows[0].host, "api.github.com")
        XCTAssertEqual(rows[0].sessionID, "s")
        XCTAssertEqual(rows[0].bytes, 512)
        XCTAssertFalse(rows[0].isDenied)
        XCTAssertTrue(rows[1].isDenied)
        XCTAssertEqual(rows[1].surface, "daemon")
    }

    func testAuditNamesTheAgentWhenTheCoreSendsOne() throws {
        let json = """
        {"intact":true,"entries":[{"ts":1,"session_id":"s","tool":"write_file","args":"a","decision":"approved","result":"ok","provider":"demo","cli_version":"","agent_id":"mango","agent_name":"Mango"}]}
        """
        let log = try CoreWire.audit(Data(json.utf8))
        XCTAssertEqual(log.entries[0].agentID, "mango")
        XCTAssertEqual(log.entries[0].agentName, "Mango")
    }

    func testAgentsFixtureDecodesHeronAndANamedAgent() throws {
        let agents = try CoreWire.agents(try Fixtures.data("agents.json"))
        XCTAssertEqual(agents.map(\.id), ["heron", "mango"])
        XCTAssertTrue(agents[0].isDefault)
        XCTAssertEqual(agents[0].modeCeiling, .ask)
        XCTAssertEqual(agents[0].voice, .kokoroDefault, "Heron is served without a voice and uses Kokoro")
        XCTAssertEqual(agents[1].name, "Mango")
        XCTAssertEqual(agents[1].instructions, "Garden notes.")
        XCTAssertEqual(agents[1].modeCeiling, .readonly)
        XCTAssertEqual(agents[1].voice, AgentVoice(engine: "kokoro", voiceID: "af_heart"))
        XCTAssertNil(agents[0].senses)
        XCTAssertEqual(agents[1].senses, AgentSenses(see: .yes, hear: .no))
    }

    func testVoiceAndTeamEventsAndDrafts() throws {
        let kind = { (json: String) in try XCTUnwrap(CoreWire.envelope(Data(json.utf8)).event).kind }
        XCTAssertEqual(try kind(#"{"seq":1,"type":"agent_voice","agent_id":"mango","state":"speaking"}"#), .agentVoice(agentID: "mango", state: .speaking))
        XCTAssertNil(try CoreWire.envelope(Data(#"{"seq":1,"type":"agent_voice","agent_id":"mango","state":"humming"}"#.utf8)).event, "a state from a newer core is skipped")
        XCTAssertEqual(try kind(#"{"seq":2,"session_id":"s","run_id":"r","type":"team_said","bot":"Ada","speaker":"account:a1","text":"Done."}"#),
                       .teamSaid(bot: "Ada", speaker: "account:a1", text: "Done."))
        XCTAssertEqual(try kind(#"{"seq":3,"session_id":"s","type":"verdict","verdict":"outside","reason":"no_evidence","agent_id":"mango"}"#),
                       .verdict(isOwner: false, reason: "no_evidence", agentID: "mango"))
        XCTAssertEqual(try CoreWire.utteranceAnswer(Data(#"{"draft":"ship it"}"#.utf8)), .draft("ship it"))
    }

    func testSharedItemsGoWithASpokenTurn() throws {
        var turn = SpokenUtterance(text: "what is this", source: .talk, startMs: 1, endMs: 2)
        XCTAssertNil(CoreWire.utteranceBody(turn, sessionID: nil, agent: nil)["attachments"])
        turn.attachments = [SharedItem(kind: .picture, name: "desk.jpg", data: Data([1, 2, 3])), SharedItem(kind: .document, name: "plan.pdf", text: "Buy a lamp.")]
        let sent = try XCTUnwrap(CoreWire.utteranceBody(turn, sessionID: nil, agent: nil)["attachments"] as? [[String: String]])
        XCTAssertEqual(sent, [["name": "desk.jpg", "data": "AQID"], ["name": "plan.pdf", "text": "Buy a lamp."]])
    }

    func testAgentIdAndCeilingClamp() {
        XCTAssertEqual(NamedAgent.id(from: "Mango"), "mango")
        XCTAssertEqual(NamedAgent.id(from: "Garden Notes"), "garden-notes")
        XCTAssertEqual(NamedAgent.id(from: "  Heron! "), "heron")
        XCTAssertTrue(NamedAgent.isReservedName("Heron"))
        XCTAssertFalse(NamedAgent.isReservedName("Mango"))
        XCTAssertEqual(PermissionMode.yolo.clamped(to: .ask), .ask)
        XCTAssertEqual(PermissionMode.readonly.clamped(to: .yolo), .readonly)
        XCTAssertEqual(PermissionMode.ask.ceilingChoices, [.readonly, .ask])
        XCTAssertEqual(PermissionMode.readonly.ceilingChoices, [.readonly])
    }

    func testAskRules() throws {
        let rules = try CoreWire.askRules(try Fixtures.data("ask-rules.json"))
        XCTAssertEqual(rules, [AskRule(rule: "shell:*git push*", tool: "shell", inFile: true)])
        XCTAssertEqual(try CoreWire.askRules(Data("[]".utf8)), [])
    }

    func testNeversCarryTheRuleItsToolAndWhereItLives() throws {
        let nevers = try CoreWire.nevers(try Fixtures.data("nevers.json"))
        XCTAssertEqual(nevers, [NeverRule(rule: "web_fetch:*", tool: "web_fetch", inFile: true)])
        // `in_file` false (kept by Heron only) must decode as false, not default to true.
        let kvOnly = try CoreWire.nevers(Data(#"[{"rule":"shell:*sudo*","tool":"shell","in_file":false}]"#.utf8))
        XCTAssertEqual(kvOnly, [NeverRule(rule: "shell:*sudo*", tool: "shell", inFile: false)])
        XCTAssertEqual(try CoreWire.nevers(Data("[]".utf8)), [])
    }

    func testGrantsPersonaAndToday() throws {
        let grants = try CoreWire.grants(try Fixtures.data("grants.json"))
        XCTAssertEqual(grants.map(\.rule), ["shell:git *"])
        XCTAssertEqual(grants.map(\.kind), ["tool"])
        XCTAssertTrue(grants[0].text.contains("commands that start with git"))

        let persona = try CoreWire.persona(try Fixtures.data("persona.json"))
        XCTAssertEqual(persona.name, "Heron")
        XCTAssertTrue(persona.isDefault)
        XCTAssertEqual(persona.maxCharacters, 4000)
        XCTAssertTrue(persona.text.hasPrefix("# Who you are"))

        let today = try CoreWire.today(try Fixtures.data("today.json"))
        XCTAssertEqual(today.waiting, 1)
        XCTAssertEqual(today.events, [])
        XCTAssertEqual(today.dueTasks, [])
        XCTAssertFalse(today.paused)
    }

    func testRiskNoticeIsKeptExactlyAsServed() throws {
        let notice = try CoreWire.riskNotice(try Fixtures.data("risk-notice.json"))
        XCTAssertEqual(notice.version, 1)
        XCTAssertEqual(notice.acceptedVersion, 1)
        XCTAssertTrue(notice.text.hasPrefix("Version: 1\n\n# Accepted risks"))
        XCTAssertTrue(notice.text.contains("## C35-8: Phone turns inherit the desktop permission mode"))
    }

    func testProvidersFollowTheFixtureNulls() throws {
        let list = try CoreWire.providers(try Fixtures.data("providers.json"), settings: try Fixtures.data("settings.json"))
        XCTAssertGreaterThanOrEqual(list.count, 10)
        let claude = try XCTUnwrap(list.first { $0.id == "claude-cli" })
        XCTAssertEqual(claude.displayName, "Claude Code (subscription)")
        XCTAssertTrue(claude.installed)
        XCTAssertEqual(claude.version, "2.1.327")
        XCTAssertFalse(claude.loggedIn, "logged_in is false in the recording")
        XCTAssertFalse(claude.inRange, "in_range is null: there is no tested range yet")
        XCTAssertNil(claude.testedRange)
        XCTAssertEqual(claude.loginCommand, "claude auth login", "from /api/settings")
        XCTAssertEqual(claude.authKind, "Claude Pro/Max subscription")

        let missing = try XCTUnwrap(list.first { $0.id == "cursor-cli" })
        XCTAssertFalse(missing.installed)

        let opencode = try XCTUnwrap(list.first { $0.id == "opencode-cli" })
        XCTAssertTrue(opencode.loggedIn, "logged_in null means it can't be checked, which is treated as signed in")
        XCTAssertEqual(list.filter(\.isActive).count, 0, "the recorded core uses the http provider")
    }

    func testTestedRangeReadsTheCoreRangeString() {
        XCTAssertEqual(CoreWire.testedRange(">=2.0.0 <3.0.0"), "2.0.0 to below 3.0.0")
    }

    func testSettings() throws {
        let s = try CoreWire.settings(try Fixtures.data("settings.json"))
        XCTAssertEqual(s.workspace, "/tmp/heron-fixture/ws")
        XCTAssertEqual(s.mode, .ask)
        XCTAssertEqual(s.ruleNotices, [])
        XCTAssertFalse(s.allowSubscriptionUnattended)
        XCTAssertEqual(s.connections, [])
        XCTAssertFalse(s.awareness)
        XCTAssertFalse(s.phoneConnected)
        XCTAssertEqual(s.cliModel, "", "the fixture's cli_model")
        XCTAssertEqual([s.provider, s.baseURL, s.model, s.keySource], ["http", "demo", "anthropic/claude-sonnet-5.5", "none"])
        XCTAssertEqual(s.modelContextLimit, 0)
        XCTAssertEqual(s.handoffThreshold, 0.82, accuracy: 0.001)
        XCTAssertEqual(s.organismMaxIterations, 8)
    }

    func testSettingsReadTheAPIKeyEndpointButNeverAKey() throws {
        let json = #"{"workspace":"/w","mode":"ask","rule_notices":[],"allow_unattended_subscription":false,"provider":"http","base_url":"https://api.anthropic.com/v1","model":"claude-sonnet-5-5","key_source":"saved","switch_accounts":true,"model_trouble":"is out of credit"}"#
        let s = try CoreWire.settings(Data(json.utf8))
        XCTAssertEqual(s.switchAccounts, true)
        XCTAssertEqual(s.modelTrouble, "is out of credit")
        XCTAssertEqual([s.provider, s.baseURL, s.model, s.keySource], ["http", "https://api.anthropic.com/v1", "claude-sonnet-5-5", "saved"])
        // An older core without these: nothing is in use and no key is reported.
        let older = #"{"workspace":"/w","mode":"ask","rule_notices":[],"allow_unattended_subscription":false}"#
        let o = try CoreWire.settings(Data(older.utf8))
        XCTAssertEqual([o.provider, o.baseURL, o.keySource], ["", "", "none"])
        XCTAssertNil(o.switchAccounts)
    }

    func testSettingsReadTheCLIModel() throws {
        let json = #"{"workspace":"/w","mode":"ask","rule_notices":[],"allow_unattended_subscription":false,"cli_model":"opencode/beam-free"}"#
        XCTAssertEqual(try CoreWire.settings(Data(json.utf8)).cliModel, "opencode/beam-free")
        // An older core that doesn't send it: empty, so the CLI chooses.
        let older = #"{"workspace":"/w","mode":"ask","rule_notices":[],"allow_unattended_subscription":false}"#
        XCTAssertEqual(try CoreWire.settings(Data(older.utf8)).cliModel, "")
    }

    // MARK: Event recordings

    func testApprovalRecording() throws {
        let events = try CoreWire.events(jsonLines: try Fixtures.text("events-approval.jsonl"))
        XCTAssertEqual(events.map(\.seq), Array(1...18))
        XCTAssertTrue(events.allSatisfy { $0.sessionID == "session-1" && $0.runID == "run-1" })

        guard case .session(let sid, let rid) = events[0].kind else { return XCTFail("first event is the session") }
        XCTAssertEqual(sid, "session-1")
        XCTAssertEqual(rid, "run-1")

        guard case .approval(let request) = events[2].kind else { return XCTFail("third event is the approval") }
        XCTAssertEqual(request.id, "approval-1")
        XCTAssertEqual(request.tool, "write_file")
        XCTAssertEqual(request.risk, "write")
        XCTAssertEqual(request.summary, "plan.md")
        XCTAssertEqual(request.alwaysRule, "write_file:*")
        XCTAssertTrue(request.alwaysText?.hasPrefix("Heron stops asking before") == true)
        XCTAssertFalse(request.alwaysSerious)
        XCTAssertTrue(request.canAlways)
        XCTAssertTrue(request.canSession)
        XCTAssertFalse(request.tainted)
        XCTAssertEqual(request.sessionID, "session-1")
        XCTAssertTrue(request.detail.hasPrefix("Create plan.md (75 bytes)\n"))
        XCTAssertEqual(request.asker, "Heron")
        XCTAssertFalse(request.quiet)

        XCTAssertEqual(events[3].kind, .approvalResolved(id: "approval-1", decision: "once"))
        XCTAssertEqual(events[4].kind, .toolStart(id: "tool-1", name: "write_file", summary: "plan.md", risk: "write"))
        XCTAssertEqual(events[5].kind, .toolEnd(id: "tool-1", name: "write_file", ok: true, preview: "wrote 75 bytes to plan.md"))
        XCTAssertEqual(events[1].kind, .usage(prompt: 0, completion: 0))
        let streamed = events[6...14].compactMap { (e: CoreEvent) -> String? in if case .text(let t) = e.kind { return t } else { return nil } }.joined()
        XCTAssertEqual(streamed, "Done. Here is the result:\n\n```\nwrote 75 bytes to plan.md\n```")
        XCTAssertEqual(events[16].kind, .done(text: streamed, title: "Save a plan as plan.md"))
        XCTAssertEqual(events[17].kind, .runEnd)
    }

    func testErrorRecording() throws {
        let events = try CoreWire.events(jsonLines: try Fixtures.text("events-error.jsonl"))
        XCTAssertEqual(events.count, 3)
        XCTAssertEqual(events[1].kind, .error(message: "the model is unavailable (scripted failure)", code: nil, provider: nil, version: nil))
        XCTAssertEqual(events[2].kind, .runEnd)
    }

    // MARK: Routes with no recording yet (inline JSON copied from the core's serde structs; unverified against a live core)

    func testErrorEventCarriesCodeProviderAndVersion() throws {
        let json = #"{"seq":4,"session_id":"s","run_id":"r","type":"error","message":"m","code":"cli_version_untested","provider":"claude-cli","version":"2.3.0"}"#
        let e = try XCTUnwrap(CoreWire.envelope(Data(json.utf8)).event)
        XCTAssertEqual(e.kind, .error(message: "m", code: "cli_version_untested", provider: "claude-cli", version: "2.3.0"))
    }

    /// The core's own signed-out events (`the_logged_out_fixture_is_what_the_core_sends` checks this file in
    /// Rust): a runnable `login` only where the CLI has one, and the prose as `hint`.
    func testLoggedOutRecordingKeepsTheCommandApartFromTheHint() throws {
        let errors = try CoreWire.events(jsonLines: try Fixtures.text("events-logged-out.jsonl")).filter {
            if case .error = $0.kind { true } else { false }
        }
        XCTAssertEqual(errors.count, 2)
        guard case .error(_, let code, let provider, _, let login, let hint) = errors[0].kind else { return XCTFail() }
        XCTAssertEqual(code, "cli_logged_out")
        XCTAssertEqual(provider, "OpenCode (router)")
        XCTAssertEqual(login, "opencode auth login")
        XCTAssertEqual(hint, "opencode auth login (or configure opencode.json)")
        guard case .error(_, _, let cline, _, let noLogin, let clineHint) = errors[1].kind else { return XCTFail() }
        XCTAssertEqual(cline, "Cline (router, free models)")
        XCTAssertNil(noLogin)
        XCTAssertEqual(clineHint, "cline auth <provider>")
    }

    /// The shape `events::error_json` sends for a signed-out CLI (its Rust test checks the same fields).
    func testSignedOutErrorEventCarriesTheLoginCommand() throws {
        let json = #"{"seq":5,"session_id":"s","run_id":"r","type":"error","message":"m","code":"cli_logged_out","provider":"OpenCode (router)","login":"opencode auth login"}"#
        let e = try XCTUnwrap(CoreWire.envelope(Data(json.utf8)).event)
        XCTAssertEqual(e.kind, .error(message: "m", code: "cli_logged_out", provider: "OpenCode (router)", version: nil, login: "opencode auth login"))
    }

    /// Agent Link: the sessions list says who started each conversation, and a spoken turn opens with its verdict.
    func test_sessionOriginAndVerdictDecode() throws {
        let list = try CoreWire.sessions(Data(#"[{"id":"a","title":"t","updatedAt":1795003200,"messages":2,"pinned":false,"archived":false,"origin":"talk"},{"id":"b","title":"u","updatedAt":1795003100,"messages":1,"origin":"desk"},{"id":"c","title":"v","updatedAt":1795003000,"messages":1}]"#.utf8))
        XCTAssertEqual(list.map(\.origin), ["talk", "desk", "user"], "an older core does not say, and typed is the default")
        XCTAssertEqual(list.map(\.isHeardAtTheDesk), [true, true, false])
        let e = try XCTUnwrap(CoreWire.envelope(Data(#"{"seq":9,"session_id":"a","run_id":"r","type":"verdict","verdict":"outside","reason":"voice_below_threshold"}"#.utf8)).event)
        XCTAssertEqual(e.kind, .verdict(isOwner: false, reason: "voice_below_threshold"))
    }

    func testParkedLearnedModelNoticeAndCancelledEvents() throws {
        func kind(_ json: String) throws -> CoreEvent.Kind { try XCTUnwrap(CoreWire.envelope(Data(json.utf8)).event).kind }
        XCTAssertEqual(try kind(#"{"seq":1,"type":"approval_parked","id":"a","parked_id":7}"#), .approvalParked(id: "a", parkedID: 7))
        XCTAssertEqual(try kind(#"{"seq":2,"type":"learned","items":["x","y"]}"#), .learned(["x", "y"]))
        XCTAssertEqual(try kind(#"{"seq":3,"type":"model","name":"fast","why":"short"}"#), .model(name: "fast", why: "short"))
        XCTAssertEqual(try kind(#"{"seq":4,"type":"notice","text":"careful"}"#), .notice("careful"))
        XCTAssertEqual(try kind(#"{"seq":4,"type":"notice","text":"Heron paid","about":"allowed"}"#), .allowed(text: "Heron paid", kept: true))
        XCTAssertEqual(try kind(#"{"seq":4,"type":"notice","text":"not saved","about":"not_kept"}"#), .allowed(text: "not saved", kept: false))
        XCTAssertEqual(try kind(#"{"seq":5,"type":"cancelled"}"#), .cancelled)
    }

    func test_notificationEventCarriesTitleAndBody() throws {
        let json = #"{"seq":12,"session_id":"","run_id":"","type":"notification","title":"Morning brief","body":"Three meetings today."}"#
        let e = try XCTUnwrap(CoreWire.envelope(Data(json.utf8)).event)
        XCTAssertEqual(e.seq, 12)
        XCTAssertEqual(e.kind, .notification(title: "Morning brief", body: "Three meetings today."))
    }

    func test_notificationEventWithoutABodyHasAnEmptyBody() throws {
        let kind = try XCTUnwrap(CoreWire.envelope(Data(#"{"seq":3,"type":"notification","title":"Done"}"#.utf8)).event).kind
        XCTAssertEqual(kind, .notification(title: "Done", body: ""))
    }

    func test_notificationEventCarriesItsKindAndPriority() throws {
        let json = #"{"seq":4,"type":"notification","title":"Mail","body":"Dana","kind":"urgent","priority":"high"}"#
        let kind = try XCTUnwrap(CoreWire.envelope(Data(json.utf8)).event).kind
        XCTAssertEqual(kind, .notification(title: "Mail", body: "Dana", kind: "urgent", priority: "high"))
        // An older core says neither: it is a plain notification.
        let older = try XCTUnwrap(CoreWire.envelope(Data(#"{"seq":5,"type":"notification","title":"Mail","body":"Dana"}"#.utf8)).event).kind
        XCTAssertEqual(older, .notification(title: "Mail", body: "Dana", kind: "other", priority: "normal"))
    }

    func test_presenceAndSpeakEventsDecode() throws {
        let presence = try XCTUnwrap(CoreWire.envelope(Data(#"{"seq":6,"type":"presence","faces":1,"owner":false}"#.utf8)).event)
        XCTAssertEqual(presence.kind, .presence(faces: 1, owner: false))
        let speak = try XCTUnwrap(CoreWire.envelope(Data(#"{"seq":7,"type":"speak","kind":"brief","key":"brief:2026-12-14","text":"Good morning."}"#.utf8)).event)
        XCTAssertEqual(speak.kind, .speak(kind: "brief", key: "brief:2026-12-14", text: "Good morning."))
        let meeting = try XCTUnwrap(CoreWire.envelope(Data(#"{"seq":8,"type":"speak","kind":"meeting","key":"m","text":"Your meeting starts in 3 minutes. It is Review.","line":"Your meeting starts in 3 minutes."}"#.utf8)).event)
        XCTAssertEqual(meeting.kind, .speak(kind: "meeting", key: "m", text: "Your meeting starts in 3 minutes. It is Review.", line: "Your meeting starts in 3 minutes."))
        XCTAssertEqual(speak.seq, 7)
    }

    func test_settingsCarryTheAgentLinkSwitchAndTheUrgentSenders() throws {
        let base = #""workspace":"/w","mode":"ask","rule_notices":[],"allow_unattended_subscription":false"#
        let on = try CoreWire.settings(Data(("{" + base + #","agent_link":true,"urgent_senders":["dana@example.com","lee@example.org"]}"#).utf8))
        XCTAssertTrue(on.agentLink)
        XCTAssertEqual(on.urgentSenders, ["dana@example.com", "lee@example.org"])
        let older = try CoreWire.settings(Data(("{" + base + "}").utf8))
        XCTAssertFalse(older.agentLink)
        XCTAssertTrue(older.urgentSenders.isEmpty)
        let recorded = try CoreWire.settings(try Fixtures.data("settings.json"))
        XCTAssertFalse(recorded.agentLink, "the recorded core has Agent Link off")
        XCTAssertEqual(recorded.urgentSenders, [])
    }

    func test_theCoresMuteAnswerGivesTheEndOfTheMute() throws {
        XCTAssertEqual(try CoreWire.muteAnswer(Data(#"{"muted_until_ms":1795006800000}"#.utf8)), 1_795_006_800_000)
        XCTAssertNil(try CoreWire.muteAnswer(Data(#"{"muted_until_ms":null}"#.utf8)), "a cleared mute has no end")
        let body = CoreWire.presenceBody(faces: 2, faceScore: nil, enrollmentVersion: nil)
        XCTAssertEqual(body["faces"] as? Int, 2)
        XCTAssertTrue(body["face_score"] is NSNull)
    }

    func testResyncEnvelopeHasNoSequence() throws {
        let envelope = try CoreWire.envelope(Data(#"{"type":"resync","oldest":6}"#.utf8))
        XCTAssertTrue(envelope.isResync)
        XCTAssertNil(envelope.seq)
        XCTAssertEqual(envelope.event?.kind, .resync(oldest: 6))
    }

    func testUnknownEventTypeKeepsItsSequenceAndYieldsNoEvent() throws {
        let envelope = try CoreWire.envelope(Data(#"{"seq":9,"session_id":"s","run_id":"r","type":"from_the_future"}"#.utf8))
        XCTAssertEqual(envelope.seq, 9)
        XCTAssertNil(envelope.event)
    }

    func testAnEventNeedsAType() {
        XCTAssertThrowsError(try CoreWire.envelope(Data(#"{"seq":1}"#.utf8)))
        XCTAssertThrowsError(try CoreWire.envelope(Data("not json".utf8)))
    }

    func testApprovalEventWithTaintCarriesIt() throws {
        let json = #"{"seq":3,"session_id":"s","run_id":"r","type":"approval","id":"a1","tool":"send_email","summary":"Send","risk":"external","detail":"d","always_rule":null,"can_always":false,"can_session":false,"tainted":true}"#
        guard case .approval(let r) = try XCTUnwrap(CoreWire.envelope(Data(json.utf8)).event).kind else { return XCTFail() }
        XCTAssertTrue(r.tainted)
        XCTAssertTrue(r.isHighRisk)
        XCTAssertNil(r.alwaysRule)
        XCTAssertFalse(r.canAlways)
    }

    func testApprovalsCarryTheChoiceOfOneSite() throws {
        let json = #"{"seq":3,"session_id":"s","run_id":"r","type":"approval","id":"a1","tool":"browser_click","summary":"Pay","risk":"sensitive-write","detail":"d","can_always":true,"always_site":"shop.example","always_site_text":"On shop.example only."}"#
        guard case .approval(let r) = try XCTUnwrap(CoreWire.envelope(Data(json.utf8)).event).kind else { return XCTFail() }
        XCTAssertEqual(r.alwaysSite, "shop.example")
        XCTAssertEqual(r.alwaysSiteText, "On shop.example only.")
        XCTAssertEqual(r.siteChoice, AlwaysSiteChoice(site: "shop.example", text: "On shop.example only."))

        let older = #"{"seq":4,"session_id":"s","run_id":"r","type":"approval","id":"a2","tool":"browser_click","summary":"Pay","risk":"sensitive-write","detail":"d","can_always":true,"always_site":null}"#
        guard case .approval(let o) = try XCTUnwrap(CoreWire.envelope(Data(older.utf8)).event).kind else { return XCTFail() }
        XCTAssertNil(o.alwaysSite)
        XCTAssertNil(o.alwaysSiteText)
        XCTAssertNil(o.siteChoice)

        let parked = #"[{"id":1,"ts":1795000000,"session_id":"s","tool":"browser_click","summary":"Pay","detail":"d","risk":"sensitive-write","tainted":false,"origin":"Job","status":"new","card":"c1","always_text":"Anywhere.","always_site":"shop.example","always_site_text":"On shop.example only."},{"id":2,"ts":1795000000,"session_id":"s","tool":"browser_click","summary":"Pay","detail":"d","risk":"sensitive-write","tainted":false,"origin":"Job","status":"new","card":"c2","always_text":"Anywhere."}]"#
        let list = try CoreWire.parkedApprovals(Data(parked.utf8))
        XCTAssertEqual(list[0].siteChoice, AlwaysSiteChoice(site: "shop.example", text: "On shop.example only."))
        XCTAssertNil(list[1].alwaysSite)
        XCTAssertNil(list[1].alwaysSiteText)
        XCTAssertNil(list[1].siteChoice)
    }

    func testGrantsSayWhenTheyWereGivenAndUsed() throws {
        let json = #"[{"kind":"tool","rule":"a","text":"A","given":"2027-01-03T12:00:00Z","last_used":"2027-01-05T12:00:00Z"},{"kind":"tool","rule":"b","text":"B","given":null,"last_used":null},{"kind":"tool","rule":"c"}]"#
        let grants = try CoreWire.grants(Data(json.utf8))
        XCTAssertEqual(grants[0].given, Date(timeIntervalSince1970: 1_798_977_600))
        XCTAssertEqual(grants[0].lastUsed, Date(timeIntervalSince1970: 1_799_150_400))
        XCTAssertNil(grants[1].given)
        XCTAssertNil(grants[1].lastUsed)
        XCTAssertNil(grants[2].given)
        XCTAssertNil(grants[2].lastUsed)
    }

    func testMemoriesTasksInboxAndSuggestions() throws {
        let memories = try CoreWire.memories(Data(#"[{"id":3,"kind":"fact","content":"Likes tea","tags":"","importance":0.7,"created_at":1795000000,"updated_at":1795000001,"uses":2,"source":"user","confirmed":true}]"#.utf8))
        XCTAssertEqual(memories, [Memory(id: 3, kind: "fact", content: "Likes tea", source: "user", confirmed: true, uses: 2, createdAt: Date(timeIntervalSince1970: 1_795_000_000))])

        let tasks = try CoreWire.tasks(Data(#"[{"id":1,"title":"File taxes","notes":"","status":"open","priority":2,"due":"2026-11-30","created_at":1,"owner":"user"}]"#.utf8))
        XCTAssertEqual(tasks, [TaskItem(id: 1, title: "File taxes", notes: "", status: "open", due: "2026-11-30", owner: "user", progress: nil, completedAt: nil)])
        // The time of an earlier finish stays with a task that was opened again, and says nothing then.
        let times = try CoreWire.tasks(Data(#"[{"id":1,"title":"a","notes":"","status":"done","owner":"user","done_at":1800000000},{"id":2,"title":"b","notes":"","status":"open","owner":"user","done_at":1800000000}]"#.utf8)).map(\.completedAt)
        XCTAssertEqual(times, [Date(timeIntervalSince1970: 1_800_000_000), nil])

        let inbox = try CoreWire.inbox(Data(#"[{"id":5,"ts":1795000000,"title":"Done","body":"Receipts sorted","read":false}]"#.utf8))
        XCTAssertEqual(inbox.first?.title, "Done")
        XCTAssertEqual(inbox.first?.read, false)

        let suggestions = try CoreWire.suggestions(Data(#"[{"id":2,"ts":1795000000,"title":"Tidy","why":"Downloads is full","prompt":"Tidy Downloads","status":"new","result":null,"session_id":null}]"#.utf8))
        XCTAssertEqual(suggestions.first?.prompt, "Tidy Downloads")
        XCTAssertEqual(suggestions.first?.status, "new")
        XCTAssertNil(suggestions.first?.cardClass)
    }

    func testSuggestionCardDecodesWithoutAPrompt() throws {
        let cards = try CoreWire.suggestions(Data(#"[{"id":9,"ts":1795000100,"kind":"prep_meeting","class":"direct","title":"Prepare","why":"Starts soon","status":"new","evidence":[],"params":{},"expires_at":1795003600,"answered_at":null,"reason":null,"session_id":null}]"#.utf8))
        XCTAssertEqual(cards.first?.cardClass, "direct")
        XCTAssertEqual(cards.first?.prompt, "")
    }

    func testSchedules() throws {
        let json = #"""
        [{"id":4,"name":"Morning brief","cron":"@daily 07:30","prompt":"Brief me","enabled":true,"next_run":1795100000,"last_run":1795000000,"last_result":"ok","allow":"","quiet":false,"last_tokens":120,"trigger":"Every day at 07:30","outline":null,"uses_model":null},
         {"id":5,"name":"Once","cron":"","prompt":"p","enabled":false,"next_run":null,"last_run":null,"last_result":null,"allow":"write_file:*\nedit_file:*\nshell:*","quiet":true,"last_tokens":0,"trigger":null,"outline":null,"uses_model":null}]
        """#
        let list = try CoreWire.schedules(Data(json.utf8))
        XCTAssertEqual(list[0].trigger, "Every day at 07:30")
        XCTAssertEqual(list[0].permissionsNote, "May only read and look things up")
        XCTAssertEqual(list[0].tokens, 120)
        XCTAssertEqual(list[0].nextRun, Date(timeIntervalSince1970: 1_795_100_000))
        XCTAssertTrue(list[0].enabled)
        XCTAssertEqual(list[1].trigger, "Once")
        XCTAssertEqual(list[1].permissionsNote, "May edit files and run commands")
        XCTAssertNil(list[1].nextRun)
        XCTAssertFalse(list[1].enabled)
    }

    func testTodayEventLinesAreServedAsText() throws {
        let json = #"{"events":["Standup — tomorrow 10:00","[Google Calendar] Dentist — 2026-11-20T09:30:00Z","Team — offsite — next week"],"due_tasks":[{"id":1,"title":"Tax","due":"2026-11-19","overdue":false}],"open_tasks":2,"heron_tasks":1,"waiting":0,"unconfirmed":0,"new_mail":3,"unread":1,"paused":false}"#
        let today = try CoreWire.today(Data(json.utf8))
        XCTAssertEqual(today.events.map(\.title), ["Standup", "Dentist", "Team — offsite"])
        XCTAssertEqual(today.events[0].whenText, "tomorrow 10:00")
        XCTAssertNil(today.events[0].start, "free text is shown as served, not turned into a made-up date")
        XCTAssertEqual(today.events[1].start, Date(timeIntervalSince1970: 1_795_167_000))
        XCTAssertEqual(today.dueTasks, [DueTask(id: 1, title: "Tax", due: "2026-11-19", overdue: false)])
        XCTAssertEqual(today.newMail, 3)
    }

    func testUsageUsesTheModelRows() throws {
        let json = #"{"budget":{"level":"Normal","today":{"used":5,"limit":0,"left":null},"month":{"used":1234,"limit":0,"left":null},"daily_average":1,"projected_month":2,"limit_reached_on":null},"level_label":"Normal","days":[["2026-11-18",5]],"models":[["anthropic/claude-sonnet-5.5",1000,234,7]],"main_model":"m","fast_model":"","routing":false,"background_today":0,"background_limit":0,"session":{},"demo":false}"#
        let usage = try CoreWire.usage(Data(json.utf8))
        XCTAssertEqual(usage.monthTokens, 1234)
        XCTAssertEqual(usage.days, [UsageDay(day: "This month", model: "anthropic/claude-sonnet-5.5", promptTokens: 1000, completionTokens: 234)])
        XCTAssertNil(usage.axiom, "a core from before the token saver")
        let saver = #","axiom":{"enabled":true,"saved_today":900,"saved_month":-40,"month":{"tools":-60,"results":20,"history":0}}}"#
        let with = try CoreWire.usage(Data((json.dropLast() + saver).utf8))
        XCTAssertEqual(with.axiom, TokenSaver(enabled: true, savedToday: 900, savedMonth: -40))
    }

    func testSettingsJoinTheConnectionsAwarenessAndPhoneRoutes() throws {
        let sources = #"{"onboarded":true,"calendar":{"connected":true,"hosts":["x"],"indexed":4,"learned":0},"email":{"connected":true,"address":"me@example.com","indexed":9,"learned":0},"documents":{"connected":false,"folders":[],"indexed":0,"learned":0},"computer":{"connected":false,"indexed":0,"learned":0}}"#
        let s = try CoreWire.settings(try Fixtures.data("settings.json"), sources: Data(sources.utf8),
                                      awareness: Data(#"{"enabled":true}"#.utf8), telegram: Data(#"{"configured":true,"paired":true,"code":null}"#.utf8))
        XCTAssertTrue(s.awareness)
        XCTAssertTrue(s.phoneConnected)
        XCTAssertEqual(s.connections.map(\.id), ["calendar", "email", "documents", "computer"])
        XCTAssertEqual(s.connections[0].detail, "4 items indexed")
        XCTAssertEqual(s.connections[1].detail, "me@example.com")
        XCTAssertEqual(s.connections[2].detail, "Not connected")
        XCTAssertFalse(s.connections[2].connected)
    }

    func testEndpointLine() throws {
        let e = try CoreWire.endpoint(line: #"{"port":51234,"token":"abc","background_owner":false,"version":"0.3.1"}"#)
        XCTAssertEqual(e, CoreEndpoint(port: 51234, token: "abc", backgroundOwner: false, version: "0.3.1"))
        XCTAssertThrowsError(try CoreWire.endpoint(line: "Listening on http://127.0.0.1:1"))
    }
}

extension ModelDecodingTests {
    func testRunDiffDecodes() throws {
        let json = #"{"run_id":"turn:1","files":[{"path":"/w/a.md","status":"changed","lines":["@@ -1,1 +1,1 @@","-old","+new"],"added":1,"removed":1,"truncated":false,"note":null},{"path":"/w/b.png","status":"created","lines":[],"added":0,"removed":0,"truncated":false,"note":"Not text, so it is not shown line by line (0 → 3 bytes)."}]}"#
        let files = try CoreWire.runDiff(Data(json.utf8))
        XCTAssertEqual(files.count, 2)
        XCTAssertEqual(files[0].lines, ["@@ -1,1 +1,1 @@", "-old", "+new"])
        XCTAssertEqual(files[0].added, 1)
        XCTAssertNil(files[0].note)
        XCTAssertEqual(files[1].status, "created")
        XCTAssertNotNil(files[1].note)
    }
}

final class BrowserHandoffWireTests: XCTestCase {
    func test_browserWaitingEventAndEndpoint() throws {
        let start = #"{"seq":12,"session_id":"s1","run_id":"","type":"browser_waiting","waiting":{"session_id":"s1","reason":"captcha","site":"shop.example","since":1800000000}}"#
        let e = try XCTUnwrap(CoreWire.envelope(Data(start.utf8)).event)
        XCTAssertEqual(e.kind, .browserWaiting(BrowserWaiting(sessionID: "s1", reason: .captcha, site: "shop.example", since: 1_800_000_000)))
        let end = #"{"seq":13,"session_id":"","run_id":"","type":"browser_waiting","waiting":null}"#
        XCTAssertEqual(try XCTUnwrap(CoreWire.envelope(Data(end.utf8)).event).kind, .browserWaiting(nil))
        let newer = #"{"waiting":{"session_id":"s2","reason":"something_new","site":"","since":1}}"#
        XCTAssertEqual(try CoreWire.browserWaiting(Data(newer.utf8))?.reason, .signIn, "an unknown reason still gets a card")
        XCTAssertNil(try CoreWire.browserWaiting(Data(#"{"owner":false,"waiting":null}"#.utf8)))
    }

    func test_savedLoginsDecodeAndEncode() throws {
        let json = #"{"logins":[{"id":"work-github","label":"Work GitHub","site":{"origin":"https://github.com"},"vault":{"kind":"keychain","service":"github.com"}},{"id":"bank","label":"Bank","site":{"origin":"https://bank.example"},"vault":{"kind":"1password","item":"Bank","vault":"Private"}},{"id":"later","label":"Later","site":{"origin":"https://x.example"},"vault":{"kind":"hardware-token"}}]}"#
        let logins = try CoreWire.savedLogins(Data(json.utf8))
        XCTAssertEqual(logins, [
            SavedLogin(id: "work-github", label: "Work GitHub", site: "https://github.com", vault: .keychain(service: "github.com", account: nil)),
            SavedLogin(id: "bank", label: "Bank", site: "https://bank.example", vault: .onePassword(item: "Bank", vault: "Private")),
        ], "a vault kind this app doesn't know is left out")
        let body = CoreWire.savedLoginBody(logins[1])
        XCTAssertEqual(body["id"] as? String, "bank")
        XCTAssertEqual((body["site"] as? [String: String])?["origin"], "https://bank.example")
        XCTAssertEqual((body["vault"] as? [String: String]) ?? [:], ["kind": "1password", "item": "Bank", "vault": "Private"])
    }
}
