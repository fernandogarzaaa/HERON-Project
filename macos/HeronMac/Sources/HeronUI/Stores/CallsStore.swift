import Foundation
import Observation
import HeronCore

/// The Calls screen: agents in calls now, sending one, what came of past calls, and the meeting server.
@MainActor
@Observable
public final class CallsStore {
    public let client: any CoreClientProtocol
    public private(set) var list = CallList()
    public private(set) var hasLoaded = false
    public private(set) var loadError: String?

    // Sending an agent
    public var link = ""
    public var agent = NamedAgent.defaultID
    public var brief = ""
    public private(set) var joinError: String?
    public private(set) var isJoining = false

    /// What the owner is typing for an agent to say, by call.
    public var words: [String: String] = [:]
    /// What went wrong with the last thing asked of a call.
    public private(set) var problems: [String: String] = [:]
    public private(set) var busy: Set<String> = []
    /// What the last delete could not take away.
    public private(set) var deleteNote: String?
    /// What was said in past calls, once the owner asked to see it.
    public private(set) var transcripts: [String: [CallLine]] = [:]

    // The meeting server
    public var address = ""
    public var key = ""
    public var usesAnotherComputer = false
    public private(set) var setupCommand: String?
    public private(set) var serverNote: String?
    public private(set) var serverError: String?
    public private(set) var isChecking = false

    public init(client: any CoreClientProtocol) { self.client = client }

    public var live: [AgentCall] { list.calls.filter { !$0.isOver } }
    public var past: [AgentCall] { list.calls.filter(\.isOver) }

    public func load() async {
        do {
            let answer = try await client.callList()
            if answer.server.address != list.server.address { address = answer.server.address }
            if answer != list { list = answer }
            loadError = nil
        } catch {
            loadError = describe(error)
        }
        hasLoaded = true
    }

    /// Keeps the screen up to date while it is open: often during a call, now and then otherwise.
    public func follow() async {
        while !Task.isCancelled {
            await load()
            let pause = live.isEmpty ? 15 : 2.5
            do { try await Task.sleep(for: .seconds(pause)) } catch { return }
        }
    }

    public var canJoin: Bool { !link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isJoining }

    public func join() async {
        guard canJoin else { return }
        isJoining = true
        defer { isJoining = false }
        do {
            _ = try await client.joinCall(link: link.trimmingCharacters(in: .whitespacesAndNewlines), agent: agent,
                                          brief: brief.trimmingCharacters(in: .whitespacesAndNewlines))
            link = ""
            brief = ""
            joinError = nil
        } catch {
            joinError = describe(error)
        }
        await load()
    }

    public func say(in call: AgentCall) async {
        let text = (words[call.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        await ask(call) {
            _ = try await self.client.calls(.say(call.id, text))
            self.words[call.id] = ""
        }
    }

    public func leave(_ call: AgentCall) async { await ask(call) { _ = try await self.client.calls(.leave(call.id)) } }
    public func writeNotes(_ call: AgentCall) async { await ask(call) { _ = try await self.client.calls(.writeNotes(call.id)) } }
    public func addTask(_ index: Int, from call: AgentCall) async { await ask(call) { _ = try await self.client.calls(.addTask(call.id, index)) } }

    /// Deletes a finished call and what was said in it.
    public func delete(_ call: AgentCall) async {
        await ask(call) {
            let everywhere = try await self.client.deleteCall(id: call.id)
            self.transcripts[call.id] = nil
            self.deleteNote = everywhere ? nil : "Deleted here. Your meeting server may still have its own copy."
        }
    }

    public func showTranscript(of call: AgentCall) async {
        guard transcripts[call.id] == nil else { return }
        await ask(call) { self.transcripts[call.id] = try await self.client.call(id: call.id).lines ?? [] }
    }

    /// "Connected" only once the server has answered. A saved key alone says nothing about it.
    public var serverLine: String { serverNote ?? (list.server.hasKey ? "Set up at \(list.server.address). Press Connect to check that it answers." : "Not set up yet.") }

    public func showSetupCommand() async {
        do {
            setupCommand = try await client.meetingServerSetupCommand()
            serverError = nil
        } catch {
            serverError = describe(error)
        }
    }

    /// Saves the address and key when the owner typed them, then asks the server whether it is there.
    /// What the setup script left on this Mac is taken over by the core.
    public func connect() async {
        guard !isChecking else { return }
        isChecking = true
        defer { isChecking = false }
        do {
            if usesAnotherComputer {
                let typed = key.trimmingCharacters(in: .whitespacesAndNewlines)
                _ = try await client.calls(.server(address: address.trimmingCharacters(in: .whitespacesAndNewlines), key: typed.isEmpty ? nil : typed))
                key = ""
            }
            let answer = try await client.checkMeetingServer()
            serverNote = answer.ready ? "Connected to \(answer.server.address). It answers." : nil
            serverError = answer.ready ? nil : answer.note
        } catch {
            serverNote = nil
            serverError = describe(error)
        }
        await load()
    }

    /// One thing at a time for each call.
    private func ask(_ call: AgentCall, _ body: @MainActor () async throws -> Void) async {
        guard busy.insert(call.id).inserted else { return }
        defer { busy.remove(call.id) }
        do {
            try await body()
            problems[call.id] = nil
        } catch {
            problems[call.id] = describe(error)
        }
        await load()
    }
}
