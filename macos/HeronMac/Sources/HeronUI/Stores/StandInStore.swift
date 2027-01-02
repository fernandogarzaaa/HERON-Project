import Foundation
import Observation
import HeronCore

/// "How well I know you", a page of Memory: how often Heron guesses the owner's answers.
@MainActor
@Observable
public final class StandInStore {
    public let client: any CoreClientProtocol
    public private(set) var report = StandInReport()
    public private(set) var hasLoaded = false
    public private(set) var error: String?
    /// Heron works through the questions now.
    public private(set) var isGuessing = false
    public private(set) var saving = false
    /// The page is open instead of the list of memories.
    public var isOpen = false
    /// Shows the right guesses too.
    public var showsAll = false
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var stopAsked = false

    public init(client: any CoreClientProtocol) { self.client = client }

    public var wrong: [StandInReport.Guess] { report.guesses.filter { !$0.isRight } }
    public var shown: [StandInReport.Guess] { showsAll ? report.guesses : wrong }

    public func load() async { _ = await ask(.show) }

    /// Turns guessing on and works through what is there.
    public func start() async {
        guard await save(.settings(on: true, daily: nil)) else { return }
        await guess()
    }

    public func turnOff() async {
        stop()
        _ = await save(.settings(on: false, daily: nil))
    }

    public func setDaily(_ daily: Int) async { _ = await save(.settings(on: nil, daily: daily)) }
    public func forget() async { _ = await save(.forget) }

    /// One call after the other, until nothing is left, Heron says why it stops, or the owner stops it.
    public func guess() async {
        guard !isGuessing else { return }
        isGuessing = true
        stopAsked = false
        defer { isGuessing = false }
        while report.on, report.toGuess > 0, !stopAsked, !Task.isCancelled {
            let before = report.toGuess
            guard await ask(.guess), report.note == nil, report.toGuess < before else { return }
        }
    }

    /// The call that is on its way still comes back. No other follows it.
    public func stop() { stopAsked = true }

    private func save(_ request: StandInRequest) async -> Bool {
        guard !saving else { return false }
        saving = true
        defer { saving = false }
        return await ask(request)
    }

    /// The newest request decides what is shown.
    private func ask(_ request: StandInRequest) async -> Bool {
        generation += 1
        let mine = generation
        do {
            let new = try await client.standInReport(request)
            guard mine == generation else { return true }
            report = new
            error = nil
        } catch {
            guard mine == generation else { return false }
            self.error = describe(error)
        }
        hasLoaded = true
        return error == nil
    }
}
