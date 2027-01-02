import Foundation
import Observation

/// Something the owner wants done when they arrive somewhere or leave.
public struct PlaceJob: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID().uuidString
    /// Which paired computer does it, and which agent there.
    public var computer: String
    public var agent: String
    public var spot: Spot
    public var leaving: Bool
    /// Sent as the owner's own message.
    public var words: String
    /// An agent wrote it after reading something from outside. Stays through every edit, and goes with the words.
    public var outside: Bool
    /// When it last started.
    public var last: Date?
    /// The name of that start. The computer does nothing twice under one name.
    var run: String?
    /// Its computer may have taken that start: it was sent, and no answer came.
    public var unconfirmed: Bool?

    public init(computer: String, agent: String = "heron", spot: Spot, leaving: Bool, words: String, outside: Bool = false) {
        (self.computer, self.agent, self.spot, self.leaving, self.words, self.outside) = (computer, agent, spot, leaving, words, outside)
    }

    var isReady: Bool { !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !spot.name.isEmpty && (spot.latitude != 0 || spot.longitude != 0) }
    public var title: String { leaving ? "When you leave \(spot.name)" : "When you arrive at \(spot.name)" }
}

/// Notices when the phone enters or leaves the places. iOS does the watching, and keeps no list for us.
@MainActor
public protocol PlaceWatching: AnyObject {
    /// Asks iOS, if it still has to. False when the app may not notice places while it is closed.
    func allow() async -> Bool
    func watch(_ jobs: [PlaceJob])
}

/// The jobs at places, and those whose computer didn't answer. Kept on this phone only: in no backup, and
/// with nothing about where the phone was but when each job last started.
@MainActor
@Observable
public final class PlaceJobs {
    /// iOS watches at most 20 places for one app.
    public static let most = 20
    public static let radius = 150.0
    /// Walking along the edge of a place would start a job again and again.
    static let pause: TimeInterval = 10 * 60

    private struct Kept: Codable { var jobs: [PlaceJob] = []; var missed: [PlaceJob] = [] }
    /// The jobs that can still be read when another one in the file can't.
    private struct Whole: Decodable {
        struct One: Decodable {
            let job: PlaceJob?
            init(from decoder: Decoder) { job = try? PlaceJob(from: decoder) }
        }
        var jobs: [One]?; var missed: [One]?
    }
    private var kept: Kept
    /// The file is there and can't be read, as before the first unlock. Nothing is written over it, and iOS goes on watching what it watches.
    @ObservationIgnored private var unreadable = false
    @ObservationIgnored private let file: URL?
    /// Holds the owner's switches, and what was removed until the file says so too.
    @ObservationIgnored private let settings: UserDefaults?
    @ObservationIgnored public weak var watcher: (any PlaceWatching)?

    /// Without a file nothing outlives the app, which is what tests want.
    public init(file: URL? = nil, settings: UserDefaults? = nil) {
        (self.file, self.settings) = (file, settings)
        kept = Kept()
        read()
    }

    // MARK: What the owner took away

    private static let goneKey = "places-gone"
    static func switchKey(_ computer: String) -> String { "reach-on-\(computer)" }

    /// Ids of removed jobs, and computers all of whose jobs were forgotten.
    private var gone: Set<String> { Set(settings?.stringArray(forKey: Self.goneKey) ?? []) }

    private func note(gone new: [String]) {
        guard file != nil, !new.isEmpty else { return }
        settings?.set(gone.union(new).sorted(), forKey: Self.goneKey)
    }

    /// Whether the owner switched places off for this computer. A switch that was never touched says nothing.
    private func isOff(_ computer: String) -> Bool {
        settings?.stringArray(forKey: Self.switchKey(computer)).map { !$0.contains(ReachKind.places.rawValue) } ?? false
    }

    /// Takes out what the owner removed while the file could not be written.
    private func dropGone() {
        let gone = gone
        func stays(_ job: PlaceJob) -> Bool { !gone.contains(job.id) && !gone.contains("computer:\(job.computer)") && !isOff(job.computer) }
        let left = Kept(jobs: kept.jobs.filter(stays), missed: kept.missed.filter(stays))
        guard !gone.isEmpty || left.jobs.count != kept.jobs.count || left.missed.count != kept.missed.count else { return }
        kept = left
        store()
    }

    private func read() {
        guard let file, FileManager.default.fileExists(atPath: file.path) else { return }
        guard let data = try? Data(contentsOf: file) else {
            unreadable = true
            return
        }
        unreadable = false
        defer { if !unreadable { dropGone() } }
        if let all = try? JSONDecoder().decode(Kept.self, from: data) { return kept = all }
        // Damaged, or from a newer Heron. What it held stays beside it, as nothing else has it.
        let some = try? JSONDecoder().decode(Whole.self, from: data)
        kept = Kept(jobs: some?.jobs?.compactMap(\.job) ?? [], missed: some?.missed?.compactMap(\.job) ?? [])
        try? FileManager.default.removeItem(at: Self.aside(file))
        do { try FileManager.default.moveItem(at: file, to: Self.aside(file)) } catch { return unreadable = true }
        store()
    }

    static func aside(_ file: URL) -> URL { file.appendingPathExtension("old") }

    /// iOS may have started the app before the first unlock, and the app is still running.
    func reread() {
        guard unreadable else { return }
        read()
        sync()
    }

    public var all: [PlaceJob] { kept.jobs }
    public func jobs(for computer: String) -> [PlaceJob] { kept.jobs.filter { $0.computer == computer } }
    /// Jobs that should have started, the oldest first. `last` says when.
    public func missed(for computer: String) -> [PlaceJob] { kept.missed.filter { $0.computer == computer } }

    /// What became of a job the owner saved.
    public enum Saved: Sendable {
        case yes
        /// Kept, and iOS doesn't let the app watch places. It works as soon as iOS does.
        case notYet
        /// Not a whole job, or one too many.
        case no
        /// The phone could not write it down, so what was there before still counts.
        case notKept
    }

    /// Add a job, or change one, and have iOS asked if it still has to be. The job is kept first, so a slow answer loses nothing.
    public func save(_ job: PlaceJob) async -> Saved {
        let known = kept.jobs.firstIndex { $0.id == job.id }
        guard job.isReady, known != nil || kept.jobs.count < Self.most else { return .no }
        let before = kept
        if let known { kept.jobs[known] = job } else { kept.jobs.append(job) }
        guard store() else {
            kept = before
            sync()
            return .notKept
        }
        guard await watcher?.allow() ?? false else { return .notYet }
        sync()
        return .yes
    }

    public func remove(_ id: String) {
        note(gone: [id])
        kept.jobs.removeAll { $0.id == id }
        kept.missed.removeAll { $0.id == id }
        store()
    }

    func forget(computer: String) {
        note(gone: ["computer:\(computer)"])
        kept.jobs.removeAll { $0.computer == computer }
        kept.missed.removeAll { $0.computer == computer }
        if let file { try? FileManager.default.removeItem(at: Self.aside(file)) }
        store()
    }

    func move(from old: String, to new: String) {
        for i in kept.jobs.indices where kept.jobs[i].computer == old { kept.jobs[i].computer = new }
        for i in kept.missed.indices where kept.missed[i].computer == old { kept.missed[i].computer = new }
        store()
    }

    /// Jobs of a computer that is no longer paired can't start, and can't be seen or removed either.
    func keep(only computers: Set<String>) {
        guard (kept.jobs + kept.missed).contains(where: { !computers.contains($0.computer) }) else { return }
        kept.jobs.removeAll { !computers.contains($0.computer) }
        kept.missed.removeAll { !computers.contains($0.computer) }
        store()
    }

    /// The phone crossed the edge of a place. The job to start, unless it just did.
    func crossed(_ id: String, leaving: Bool, now: Date = .now) -> PlaceJob? {
        reread()
        guard let i = kept.jobs.firstIndex(where: { $0.id == id }), kept.jobs[i].leaving == leaving, !isOff(kept.jobs[i].computer) else { return nil }
        if let last = kept.jobs[i].last, now.timeIntervalSince(last) < Self.pause, now >= last { return nil }
        (kept.jobs[i].last, kept.jobs[i].run, kept.jobs[i].unconfirmed) = (now, UUID().uuidString, nil)
        store()
        return kept.jobs[i]
    }

    /// Its computer didn't take it, or didn't say so. Only the last time counts.
    func miss(_ job: PlaceJob, unconfirmed: Bool = false) {
        // Removed while it was on its way: then it is not wanted.
        guard kept.jobs.contains(where: { $0.id == job.id }) else { return }
        kept.missed.removeAll { $0.id == job.id }
        var job = job
        job.unconfirmed = unconfirmed ? true : nil
        kept.missed.append(job)
        store()
    }

    public func settle(_ id: String) {
        kept.missed.removeAll { $0.id == id }
        store()
    }

    /// Have iOS watch exactly these places.
    func sync() {
        if !unreadable { watcher?.watch(kept.jobs) }
    }

    /// False when it could not be written down.
    @discardableResult
    private func store() -> Bool {
        sync()
        guard !unreadable else { return false }
        guard var file else { return true }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            var options: Data.WritingOptions = .atomic
            #if os(iOS)
            // A place may be reached while the phone is locked.
            options.insert(.completeFileProtectionUntilFirstUserAuthentication)
            #endif
            try JSONEncoder().encode(kept).write(to: file, options: options)
        } catch { return false }
        if gone.contains(where: { $0.hasPrefix("computer:") }) { try? FileManager.default.removeItem(at: Self.aside(file)) }
        settings?.removeObject(forKey: Self.goneKey)
        var no = URLResourceValues()
        no.isExcludedFromBackup = true
        try? file.setResourceValues(no)
        return true
    }
}

/// Starts a job at its computer, by itself or when the owner taps.
enum PlaceStart {
    enum Taken { case yes, no, unconfirmed }

    private actor Sent {
        private(set) var it = false
        func now() { it = true }
    }

    /// Whether a start that failed like this may have arrived all the same.
    static func mayHaveArrived(_ error: Error) -> Bool {
        switch error as? LinkError {
        case .refused?, .notPaired?, .busy?, .changed?, .relayFull?, .anotherComputer?: false
        case .unreachable?, nil: true
        }
    }

    /// `no` when the computer didn't take it, or the owner hasn't agreed to who would read it.
    @MainActor
    static func start(_ job: PlaceJob, vault: any ComputerVault, settings: UserDefaults, patience: Duration = .seconds(24), connect: (Computer) -> any HeronLink) async -> Taken {
        guard let computer = try? vault.load().first(where: { $0.id == job.computer }) else { return .no }
        let link = connect(computer), sent = Sent()
        let taken = await withTaskGroup(of: Taken?.self) { group in
            group.addTask {
                do {
                    let readers = try await link.hello().ai ?? [PhoneModel.unnamedAI]
                    guard PhoneModel.agreed(to: readers, computer: job.computer, settings: settings), !Task.isCancelled else { return .no }
                    await sent.now()
                    try await link.start(job)
                    return .yes
                } catch { return await sent.it && mayHaveArrived(error) ? .unconfirmed : .no }
            }
            // iOS gives the app about half a minute.
            group.addTask { try? await Task.sleep(for: patience); return nil }
            let first = await group.next() ?? nil
            group.cancelAll()
            if let first { return first }
            return await sent.it ? .unconfirmed : .no
        }
        await link.rest()
        return taken
    }
}
