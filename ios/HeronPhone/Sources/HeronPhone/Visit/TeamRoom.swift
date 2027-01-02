import Foundation
import HeronAvatar
import HeronVisit

/// The team's office on the phone: the one on the Mac, with the same desks, furniture and states.
@MainActor
enum TeamRoom {
    /// Who is there and what each one really does. `asking` are those with a question this phone already knows of.
    static func now(workers: [Worker], office: OfficeNow?, mainName: String, look: @MainActor (String) -> AgentLook, asking: Set<String>,
                    teams: [TeamChat], voices: [String: AgentVoiceState] = [:], awake: Bool) -> OfficeNow {
        let known = Dictionary((office?.agents ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // Before the computer has answered, the main agent is at its desk all the same.
        let here = workers.isEmpty ? [Worker(id: "heron", name: mainName, state: .idle, saved: true)] : workers
        let agents = here.map { worker in
            let more = known[worker.id]
            var agent = OfficeNow.Agent(id: worker.id, name: worker.name, look: worker.saved ? look(worker.id) : worker.look ?? look(worker.id),
                                        saved: worker.saved, state: OfficeNow.State(rawValue: worker.state.rawValue) ?? .idle,
                                        sessionID: worker.sessionId, tool: worker.tool, detail: worker.detail,
                                        team: more?.team ?? false, outside: more?.outside ?? false, title: more?.title)
            (agent.rank, agent.manner) = (more?.rank, more?.manner)
            if asking.contains(worker.id) { agent.state = .waiting }
            // What they did when the computer was last heard is not what they do now.
            if !awake { agent.state = .idle }
            return agent
        }
        return OfficeNow(agents: agents, board: office?.board ?? board(of: teams), talk: awake ? office?.talk : nil).hearing(voices)
    }

    private static func board(of teams: [TeamChat]) -> OfficeNow.Board? {
        guard let team = teams.first(where: \.busy) ?? teams.first(where: { !$0.tasks.isEmpty }) else { return nil }
        return .init(sessionID: team.sessionId, title: team.title ?? "", tasks: team.tasks.map { .init(title: $0.title, owner: $0.owner, state: $0.state) })
    }

    /// The owner's room in the style chosen for the trip. Before the computer has said how it is arranged, the first room.
    static func plan(_ saved: OfficePlan?, style: String) -> OfficePlan {
        OfficePlanner.shared.office(saved ?? OfficePlanner.shared.first, in: style)
    }

    // Kept per computer, so the furniture stands right before the computer answers.
    private static func key(_ computer: String) -> String { "office-room-\(computer)" }

    static func load(computer: String, settings: UserDefaults) -> OfficePlan? {
        settings.data(forKey: key(computer)).map(OfficePlanner.shared.read)
    }

    static func save(_ plan: Data, computer: String, settings: UserDefaults) { settings.set(plan, forKey: key(computer)) }

    static func forget(computer: String, settings: UserDefaults) { settings.removeObject(forKey: key(computer)) }
}

extension PhoneModel {
    /// Reads how the office is arranged. A computer too old to say leaves the room as it is known here.
    func loadOfficePlan() async {
        guard let link = line, let chosen, let data = try? await link.officeRoom(), isCurrent(link), !Task.isCancelled else { return }
        TeamRoom.save(data, computer: chosen, settings: settings)
        let next = OfficePlanner.shared.read(data)
        if next != officePlan { officePlan = next }
    }
}
