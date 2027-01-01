import XCTest
import os
import HeronCore
@testable import HeronUI

private final class SpeechPreferenceReply: URLProtocol, @unchecked Sendable {
    struct State {
        var reported: Bool? = true
        var next: XCTestExpectation?
        var waiting: SpeechPreferenceReply?
    }

    static let state = OSAllocatedUnfairLock(initialState: State())
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard request.url?.path == "/api/settings" else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        let held = Self.state.withLock { state in
            guard let started = state.next else { return false }
            state.next = nil
            state.waiting = self
            started.fulfill()
            return true
        }
        if !held { finish() }
    }

    func finish() {
        guard let url = request.url else { return }
        let field = Self.state.withLock { $0.reported }.map { #","read_replies_aloud":\#($0)"# } ?? ""
        let settings = #"{"workspace":"Desk","mode":"ask","rule_notices":[],"allow_unattended_subscription":false\#(field)}"#
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(settings.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor
final class VoicePreferencesTests: XCTestCase {
    override func tearDown() {
        TestDefaults.removeAll()
        super.tearDown()
    }

    func testPhoneEditReachesTheTourAndSpeechWithoutOpeningVoice() async throws {
        let client = PreviewCoreClient()
        try await client.setOnboarded()
        try await client.setReadRepliesAloud(true)
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        defer { model.stopEvents() }
        await model.bootstrap()
        XCTAssertTrue(model.settings.readRepliesAloud)
        try await client.setReadRepliesAloud(false)
        await model.settings.load()
        XCTAssertFalse(model.settings.readRepliesAloud)
        let tour = FeatureTour(model: model)
        XCTAssertEqual(tour.page(.voice).readings.first?.value, "Off")
        try await client.setReadRepliesAloud(true)
        await model.settings.reloadSettings()
        XCTAssertTrue(model.settings.readRepliesAloud)
        XCTAssertEqual(tour.page(.voice).readings.first?.value, "On")
    }

    private func store() -> SettingsStore {
        SpeechPreferenceReply.state.withLock { $0 = .init() }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SpeechPreferenceReply.self]
        let session = URLSession(configuration: config)
        addTeardownBlock {
            session.invalidateAndCancel()
            SpeechPreferenceReply.state.withLock { $0 = .init() }
        }
        let endpoint = CoreEndpoint(port: 9, token: "fixture", backgroundOwner: true, version: "test")
        return SettingsStore(client: CoreClient(endpoint: endpoint, session: session))
    }

    private func hold(_ action: @escaping @MainActor () async -> Void) async throws -> (SpeechPreferenceReply, Task<Void, Never>) {
        let started = expectation(description: "Voice setting request")
        SpeechPreferenceReply.state.withLock { $0.next = started }
        let task = Task { await action() }
        let result = await XCTWaiter.fulfillment(of: [started], timeout: 3)
        XCTAssertEqual(result, .completed)
        let request = try XCTUnwrap(SpeechPreferenceReply.state.withLock { $0.waiting })
        return (request, task)
    }

    func testAnOlderVoiceReadCannotRestoreASettingClearedOnThePhone() async throws {
        let store = store()
        await store.loadVoice()
        XCTAssertTrue(store.readRepliesAloud)
        let (earlier, load) = try await hold { await store.loadVoice() }
        SpeechPreferenceReply.state.withLock { $0.reported = false }
        await store.reloadConnections()
        XCTAssertFalse(store.readRepliesAloud)
        SpeechPreferenceReply.state.withLock { $0.reported = true }
        earlier.finish()
        await load.value
        XCTAssertFalse(store.readRepliesAloud)
        XCTAssertEqual(store.settings?.readRepliesAloud, false)
    }

    func testAReadStartedBeforeSavingCannotRestoreSpeechAfterTheSave() async throws {
        let store = store()
        let (earlier, load) = try await hold { _ = await store.reloadConnections() }
        await store.setReadRepliesAloud(false)
        earlier.finish()
        await load.value
        XCTAssertFalse(store.readRepliesAloud)
        XCTAssertEqual(store.settings?.readRepliesAloud, false)
    }

    func testRefreshingWhileSavingCannotReplaceThePendingChoice() async throws {
        let store = store()
        await store.loadVoice()
        let (write, save) = try await hold { await store.setReadRepliesAloud(false) }
        await store.loadVoice()
        XCTAssertFalse(store.readRepliesAloud)
        write.finish()
        await save.value
        XCTAssertFalse(store.readRepliesAloud)
        XCTAssertNil(store.voiceError)
    }

    func testAnOmittedFieldDoesNotInventAChange() async {
        let store = store()
        await store.loadVoice()
        XCTAssertTrue(store.readRepliesAloud)
        SpeechPreferenceReply.state.withLock { $0.reported = nil }
        await store.reloadConnections()
        await store.loadVoice()
        XCTAssertEqual(store.settings?.unreported.contains(.readRepliesAloud), true)
        XCTAssertTrue(store.readRepliesAloud)
    }
}
