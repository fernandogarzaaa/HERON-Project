import XCTest
import os
@testable import HeronCore
@testable import HeronUI

@MainActor
final class EvolutionOrderingTests: XCTestCase {
    func testProposalDecisionRefreshesTheVisibleStudioAndPreservesTheDraft() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ProposalReplies.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let client = CoreClient(endpoint: CoreEndpoint(port: 9, token: "test", backgroundOwner: true, version: "test"), session: session)
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        model.selection = .evolution
        ProposalReplies.decided.withLock { $0 = false }
        await model.load(.evolution)
        XCTAssertEqual(model.evolution.pendingProposalCount, 2)
        model.evolution.organismGoal = "Keep my draft"
        ProposalReplies.decided.withLock { $0 = true }
        model.route(try XCTUnwrap(CoreWire.events(jsonLines: #"{"type":"memory_changed","seq":7,"session_id":"","run_id":""}"#).first))
        for _ in 0..<500 {
            if model.evolution.pendingProposalCount == 0 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(model.evolution.memoryProposals.map(\.status), ["approved"])
        XCTAssertEqual(model.evolution.skillProposals.map(\.status), ["rejected"])
        XCTAssertEqual(model.evolution.organismGoal, "Keep my draft")
        XCTAssertEqual(model.memory.loadState, .idle)
    }

    func testProposalDecisionRefreshesOnlyTheOpenMemorySearch() async throws {
        let client = PreviewCoreClient()
        let model = AppModel(client: client, preferences: DisplayPreferences(defaults: TestDefaults.make()), userFirstName: "Sam")
        let id = try await client.addMemory(content: "The studio opens early", kind: "fact", source: "outside", confirmed: false)
        model.selection = .memory
        model.memory.query = "The studio opens"
        model.memory.filter = .toCheck
        await model.load(.memory)
        XCTAssertEqual(model.memory.visible.map(\.id), [id])
        try await client.deleteMemory(id: id)
        model.route(try XCTUnwrap(CoreWire.events(jsonLines: #"{"type":"memory_changed","seq":8,"session_id":"","run_id":""}"#).first))
        for _ in 0..<500 {
            if model.memory.visible.isEmpty { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(model.memory.visible.isEmpty)
        XCTAssertEqual(model.memory.query, "The studio opens")
        XCTAssertEqual(model.memory.filter, .toCheck)
        XCTAssertEqual(model.evolution.loadState, .idle)
    }

    func testDecisionNoticeDuringARefusedActionStillUpdatesTheProposal() async throws {
        let source = StudioReplies()
        let store = EvolutionStore(fetch: { try await source.reply($0) })
        await store.load()
        let proposal = try XCTUnwrap(store.skillProposals.first)
        source.beforeRefusal = { await store.load() }
        await store.rejectSkill(proposal)
        XCTAssertEqual(store.skillProposals.map(\.status), ["rejected"])
        XCTAssertEqual(store.pendingProposalCount, 0)
        XCTAssertNotNil(store.actionError)
        XCTAssertTrue(store.studioNote.isEmpty)
        XCTAssertEqual(source.decisions, 1)
    }

    func testOlderRefreshCannotReplaceANewerDecision() async throws {
        let source = StudioReplies()
        let store = EvolutionStore(fetch: { try await source.reply($0) })
        await store.load()
        let proposal = try XCTUnwrap(store.skillProposals.first)
        source.beforeDelivery = { await store.rejectSkill(proposal) }
        await store.refresh()
        XCTAssertEqual(store.skillProposals.map(\.status), ["rejected"])
        XCTAssertEqual(store.pendingProposalCount, 0)
        XCTAssertEqual(store.studioNote, "Rejected.")
    }

    func testRefreshAndActionFailuresStaySeparate() async throws {
        let store = EvolutionStore(fetch: { request in
            switch request {
            case .history: return Data(#"{"history":[]}"#.utf8)
            case .timeline: throw CoreError.failed("Timeline unavailable")
            case .idlePass: throw CoreError.failed("Idle pass refused")
            default: return Data("{}".utf8)
            }
        })
        await store.load()
        XCTAssertEqual(store.studioLoadError, "Timeline unavailable")
        XCTAssertNil(store.actionError)
        await store.runIdlePass()
        XCTAssertEqual(store.actionError, "Idle pass refused")
        XCTAssertEqual(store.studioLoadError, "Timeline unavailable")
        XCTAssertEqual(store.studioNote, "")
        XCTAssertNil(store.inFlight)
    }

    func testFailedRefreshAfterDecisionDoesNotOfferThatDecisionAgain() async throws {
        let source = StudioReplies(failAfterDecision: true)
        let store = EvolutionStore(fetch: { try await source.reply($0) })
        await store.load()
        let proposal = try XCTUnwrap(store.skillProposals.first)
        await store.rejectSkill(proposal)
        XCTAssertEqual(store.studioNote, "Rejected.")
        XCTAssertEqual(store.studioLoadError, "Proposals unavailable")
        XCTAssertNil(store.actionError)
        XCTAssertEqual(store.pendingProposalCount, 0)
        XCTAssertTrue(store.skillProposals.isEmpty)
        await store.rejectSkill(proposal)
        XCTAssertEqual(source.decisions, 1)
    }

    func testGoalAloneCannotStartAnEmptyRun() async {
        let store = EvolutionStore(fetch: { request in
            if case .createOrganismRun = request { XCTFail("A goal by itself has no steps to check.") }
            return Data("{}".utf8)
        })
        store.organismGoal = "Review a sample"
        await store.startOrganismRun()
        XCTAssertNotNil(store.actionError)
        XCTAssertTrue(store.studioNote.isEmpty)
        XCTAssertNil(store.inFlight)
    }
}

private final class ProposalReplies: URLProtocol, @unchecked Sendable {
    static let decided = OSAllocatedUnfairLock(initialState: false)

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, request.httpMethod == "GET" else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let data: String
        if url.path == "/api/evolution/proposals" {
            let decided = Self.decided.withLock { $0 }
            let memory = decided ? "approved" : "pending"
            let skill = decided ? "rejected" : "pending"
            data = #"{"memory":[{"id":"m","status":"\#(memory)"}],"skills":[{"id":"s","status":"\#(skill)"}]}"#
        } else {
            data = #"{"history":[]}"#
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(data.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor
private final class StudioReplies {
    var beforeDelivery: (@MainActor () async -> Void)?
    var beforeRefusal: (@MainActor () async -> Void)?
    private let failAfterDecision: Bool
    private(set) var decisions = 0

    init(failAfterDecision: Bool = false) {
        self.failAfterDecision = failAfterDecision
    }

    func reply(_ request: EvolutionRequest) async throws -> Data {
        switch request {
        case .history: return Data(#"{"history":[]}"#.utf8)
        case .proposals:
            if failAfterDecision && decisions != 0 { throw CoreError.failed("Proposals unavailable") }
            let status = decisions == 0 ? "pending" : "rejected"
            let action = beforeDelivery
            beforeDelivery = nil
            await action?()
            return Data(#"{"skills":[{"id":"s","status":"\#(status)","name":"review","diff":"+Review"}]}"#.utf8)
        case .rejectProposal:
            decisions += 1
            if let beforeRefusal {
                await beforeRefusal()
                throw CoreError.failed("Another client already rejected this proposal.")
            }
            return Data(#"{"kind":"skill","proposal":{"id":"s","status":"rejected"}}"#.utf8)
        default: return Data("{}".utf8)
        }
    }
}
