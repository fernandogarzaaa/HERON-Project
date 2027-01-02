import Foundation
import HeronCore
import HeronVisit
import Observation

/// The Mac office and phone share one visit. Only the core can confirm a change.
@MainActor
@Observable
public final class VisitCompanionStore {
    public let client: any CoreClientProtocol
    public private(set) var record = VisitRecord()
    public var wardrobe = StageWardrobe()
    public private(set) var isSaving = false
    public private(set) var feedTick = 0
    public private(set) var lastTreat: VisitTreat?
    public var failure: String? {
        let messages = [writeFailure, readFailure].compactMap { $0 }
        return messages.isEmpty ? nil : messages.joined(separator: "\n")
    }

    private var writeFailure: String?
    private var readFailure: String?
    @ObservationIgnored private var loadID = UUID()
    @ObservationIgnored private var reload = false
    @ObservationIgnored private var liveChange = false
    @ObservationIgnored private var hasRecord = false
    @ObservationIgnored private(set) var lookRevision = 0
    @ObservationIgnored private var pendingLook: AgentLook?

    public init(client: any CoreClientProtocol) {
        self.client = client
    }

    /// The visit reply has no look. Keep the latest office answer unless Dress-Up saved a newer one.
    func mergeLook(_ look: AgentLook, readAt revision: Int) -> AgentLook {
        guard revision == lookRevision else { return wardrobe.look }
        if isSaving { pendingLook = look }
        else { wardrobe.look = look }
        return look
    }

    private func show(_ data: Data) throws {
        show(try JSONDecoder().decode(VisitHome.self, from: data).visit)
    }

    private func show(_ saved: VisitRecord) {
        let earlier = record
        record = VisitRecord.clean(saved)
        if liveChange, hasRecord, let treat = VisitSync.newTreat(since: earlier, in: record) {
            lastTreat = treat
            feedTick += 1
        }
        liveChange = false
        hasRecord = true
        wardrobe.finish = record.finish
        readFailure = nil
    }

    public func load(live: Bool = false) async {
        if live { liveChange = true }
        guard !isSaving else { reload = true; return }
        let id = UUID()
        loadID = id
        do {
            let answer = try await client.office(.visit)
            guard loadID == id else { return }
            try show(answer)
        } catch is CancellationError {
        } catch {
            if loadID == id, !calledOff(error) { readFailure = describe(error) }
        }
    }

    private func save(_ operation: () async throws -> Void) async {
        guard !isSaving else { return }
        loadID = UUID()
        isSaving = true
        writeFailure = nil
        do {
            try await operation()
        } catch {
            let message = describe(error)
            writeFailure = writeFailure.map { $0 + "\n" + message } ?? message
        }
        if let pendingLook {
            wardrobe.look = pendingLook
            self.pendingLook = nil
        }
        isSaving = false
        if reload {
            reload = false
            await load()
        }
    }

    private func keep(_ next: VisitRecord, change: VisitChange) async throws {
        let data = try JSONEncoder().encode(VisitRecord.clean(next))
        try show(await client.office(.keepVisit(data, change: change)))
    }

    public func travel(_ visit: VisitPlace) async {
        await save {
            var next = record
            next.visit = VisitCatalog.clean(visit)
            try await keep(next, change: .travel)
        }
    }

    private func replaceLook(_ look: AgentLook, from original: AgentLook) async throws {
        let receipt: AgentLook?
        do {
            let data = try await client.office(.replaceLook(agent: "heron", expected: original, next: look))
            receipt = try CreatorReceipt.read(data, agent: "heron", requested: look)
        } catch CoreError.lookChanged {
            receipt = nil
        } catch CoreError.failed("Say which look.") {
            throw CoreError.failed("Update Heron on this Mac to change this outfit.")
        }
        let current: AgentLook
        if let receipt, pendingLook == nil || pendingLook == receipt {
            current = receipt
        } else {
            guard let data = try? await client.office(.looks),
                  let rows = try? JSONDecoder().decode(AgentLooks.self, from: data),
                  let confirmed = rows.looks.first(where: { $0.id == "heron" }) else {
                throw CoreError.lookChanged
            }
            current = confirmed.look
        }
        lookRevision += 1
        pendingLook = nil
        wardrobe.look = current
        guard current == look else { throw CoreError.lookChanged }
    }

    private func replaceFinish(_ next: PBRFinish, from expected: PBRFinish) async throws {
        let data: Data
        do {
            data = try await client.office(.replaceFinish(expected: expected, next: next))
        } catch CoreError.finishChanged {
            data = try await client.office(.visit)
        } catch CoreError.failed("That visit is not one Heron can keep.") {
            throw CoreError.failed("Update Heron on this Mac to change this finish.")
        }
        let saved = try JSONDecoder().decode(VisitFinishReceipt.self, from: data).visit
        show(saved)
        guard saved.finish == next else { throw CoreError.finishChanged }
    }

    public func dress(_ next: StageWardrobe, from original: StageWardrobe? = nil) async {
        let before = original ?? wardrobe
        let wanted = StageWardrobe.clean(next)
        await save {
            if wanted.look != before.look, wanted.look != wardrobe.look {
                guard before.look == wardrobe.look else { throw CoreError.lookChanged }
                do {
                    try await replaceLook(wanted.look, from: before.look)
                } catch CoreError.lookChanged {
                    throw CoreError.lookChanged
                } catch {
                    writeFailure = describe(error)
                }
            }
            if wanted.finish != before.finish, wanted.finish != record.finish {
                guard before.finish == record.finish else { throw CoreError.finishChanged }
                try await replaceFinish(wanted.finish, from: before.finish)
            }
        }
    }

    public func feed(_ treat: VisitTreat) async {
        await save {
            let answer = try await client.office(.feed(treat: treat.rawValue, at: Date().timeIntervalSince1970))
            liveChange = false
            try show(answer)
            lastTreat = treat
            feedTick += 1
        }
    }
}

private struct VisitHome: Decodable {
    var visit: VisitRecord
}
