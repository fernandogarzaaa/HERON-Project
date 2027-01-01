import Foundation
import Observation
import HeronCore
import HeronVisit

/// The office page: who is there, what each one is doing, and the looks. It asks the core only while the page is open.
@MainActor
@Observable
public final class OfficeStore {
    public let client: any CoreClientProtocol
    public private(set) var now = OfficeNow()
    public private(set) var loadState: LoadState = .idle
    public let looks: LooksStore
    public let room: OfficeRoomStore
    public let visit: VisitCompanionStore
    public var pickedID: String?

    /// Why a way of talking was not saved, for the agent it belongs to.
    public private(set) var mannerFailure: (agent: String, text: String)?

    @ObservationIgnored private var isOpen = false
    @ObservationIgnored private var soon: Task<Void, Never>?
    @ObservationIgnored private var loadID = UUID()
    @ObservationIgnored private var saves = 0
    @ObservationIgnored private var lastTextIn: String?

    public init(client: any CoreClientProtocol, looks: LooksStore? = nil) {
        self.client = client
        self.looks = looks ?? LooksStore(client: client)
        room = OfficeRoomStore(client: client)
        visit = VisitCompanionStore(client: client)
    }

    /// An outdoor floor, which the page shows in place of the office. The Mobile Office is the office itself: see `plan`.
    var visibleVisit: VisitPlace? {
        guard !room.isEditing else { return nil }
        let place = visit.record.visit
        return place.kind == .outdoor ? place : nil
    }

    /// The room the page shows. A chosen Mobile Office room is the whole team's office in that style, with everyone at their desks.
    var plan: OfficePlan? {
        guard let plan = room.plan, !room.isEditing else { return room.plan }
        let place = visit.record.visit
        return place.kind == .office ? OfficePlanner.shared.office(plan, in: place.id) : plan
    }

    /// Who stands around the main agent on an outdoor floor. Whoever works or waits comes first when there are many.
    var guests: [VisitGuest] {
        let others = now.agents.filter { $0.id != "heron" }
        let busy = others.filter { ![.idle, .done].contains($0.state) }, free = others.filter { [.idle, .done].contains($0.state) }
        return (busy + free).prefix(VisitCrowd.most).map {
            VisitGuest(id: $0.id, wardrobe: StageWardrobe(look: $0.look), isBusy: [.working, .thinking].contains($0.state))
        }
    }

    /// Starts to change the room that is on the page. What was chosen for a trip becomes the office's own style then.
    func edit() {
        room.edit()
        let place = visit.record.visit
        if place.kind == .office, room.plan?.style != place.id { room.style(place.id) }
    }

    /// Stops changing it. A style chosen meanwhile is where the trip goes now, or the page would go back to the old one.
    func finishEditing() {
        let style = room.plan?.style, place = visit.record.visit
        room.finish()
        if place.kind == .office, let style, style != place.id { Task { await visit.travel(VisitPlace(kind: .office, id: style)) } }
    }

    public var picked: OfficeNow.Agent? { now.agents.first { $0.id == pickedID } }

    public func load() async {
        let id = UUID()
        loadID = id
        let lookRevision = visit.lookRevision
        if loadState == .idle { loadState = .loading }
        do {
            var next = try JSONDecoder().decode(OfficeNow.self, from: try await client.office(.now))
            guard loadID == id else { return }
            if saves == 0 {
                if let i = next.agents.firstIndex(where: { $0.id == "heron" }) {
                    next.agents[i].look = visit.mergeLook(next.agents[i].look, readAt: lookRevision)
                }
                if next != now { now = next }
            }
            let rows = OfficeStage.rows(for: now)
            if room.rows != rows { room.rows = rows }
            if loadState != .loaded { loadState = .loaded }
            if let pickedID, !next.agents.contains(where: { $0.id == pickedID }) { self.pickedID = nil }
        } catch is CancellationError {
        } catch {
            if loadID == id { loadState = .failed(describe(error)) }
        }
    }

    /// Runs while the page is open. Some states only pass with time (a finished run stops being news), so it also looks
    /// again now and then.
    public func watch() async {
        isOpen = true
        defer {
            isOpen = false
            soon?.cancel()
            soon = nil
            pickedID = nil
            looks.undo()
            room.finish()
        }
        while !Task.isCancelled {
            await load()
            await room.load()
            await visit.load()
            try? await Task.sleep(for: .seconds(20))
        }
    }

    /// Something happened: look again soon, about twice a second at most.
    public func handle(_ event: CoreEvent) {
        if case .visitChanged = event.kind { Task { await looks.load() } }
        guard isOpen else { return }
        // Who speaks reaches the page through `AgentsStore.voices`. The core's answer stays the same.
        switch event.kind {
        case .agentVoice, .teamSaid: return
        case .visitChanged, .resync:
            Task {
                await visit.load(live: true)
                await load()
            }
            return
        default: break
        }
        // A reply arrives in many pieces. Only the first one is news.
        if case .text = event.kind {
            if lastTextIn == event.sessionID { return }
            lastTextIn = event.sessionID
        } else {
            lastTextIn = nil
        }
        guard soon == nil else { return }
        soon = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self else { return }
            self.soon = nil
            await self.load()
        }
    }

    /// Dresses the chosen agent now, then saves. nil goes back to its first look.
    public func wear(_ look: AgentLook?) async {
        guard let id = pickedID, let index = now.agents.firstIndex(where: { $0.id == id }), now.agents[index].saved else { return }
        let shown = now.agents[index].look
        if let look { now.agents[index].look = look }
        saves += 1
        await looks.wear(look, agent: id, from: shown)
        saves -= 1
        if saves == 0 { await load() }
    }

    /// How the chosen agent makes small talk.
    public func setManner(_ manner: String) async {
        guard let id = pickedID, let index = now.agents.firstIndex(where: { $0.id == id }), now.agents[index].saved else { return }
        let old = now.agents[index].manner
        now.agents[index].manner = manner
        mannerFailure = nil
        do {
            _ = try await client.office(.manner(agent: id, manner))
        } catch {
            mannerFailure = (id, describe(error))
            if let i = now.agents.firstIndex(where: { $0.id == id }) { now.agents[i].manner = old }
        }
    }

    /// The office with a described look on its agent, before it is kept.
    public var shown: OfficeNow {
        guard let preview = looks.preview, let i = now.agents.firstIndex(where: { $0.id == preview.agent }) else { return now }
        var trying = now
        trying.agents[i].look = preview.look
        return trying
    }
}
