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
    @ObservationIgnored public weak var watcher: (any PlaceWatching)?

    /// Without a file nothing outlives the app, which is what tests want.
    public init(file: URL? = nil) {
        self.file = file
        kept = Kept()
        read()
    }

    private func read() {
        guard let file, FileManager.default.fileExists(atPath: file.path) else { return }
        guard let data = try? Data(contentsOf: file) else {
            unreadable = true
            return
        }
        unreadable = false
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
    }

    /// Add a job, or change one, and have iOS asked if it still has to be. The job is kept first, so a slow answer loses nothing.
    public func save(_ job: PlaceJob) async -> Saved {
        let known = kept.jobs.firstIndex { $0.id == job.id }
        guard job.isReady, known != nil || kept.jobs.count < Self.most else { return .no }
        if let known { kept.jobs[known] = job } else { kept.jobs.append(job) }
        store()
        guard await watcher?.allow() ?? false else { return .notYet }
        sync()
        return .yes
    }

    public func remove(_ id: String) {
        kept.jobs.removeAll { $0.id == id }
        kept.missed.removeAll { $0.id == id }
        store()
    }

    func forget(computer: String) {
        kept.jobs.removeAll { $0.computer == computer }
        kept.missed.removeAll { $0.computer == computer }
        if let file { try? FileManager.default.removeItem(at: Self.aside(file)) }
        store()
    }

    /// The phone crossed the edge of a place. The job to start, unless it just did.
    func crossed(_ id: String, leaving: Bool, now: Date = .now) -> PlaceJob? {
        reread()
        guard let i = kept.jobs.firstIndex(where: { $0.id == id }), kept.jobs[i].leaving == leaving else { return nil }
        if let last = kept.jobs[i].last, now.timeIntervalSince(last) < Self.pause, now >= last { return nil }
        kept.jobs[i].last = now
        store()
        return kept.jobs[i]
    }

    /// Its computer didn't take it. Only the last time counts.
    func miss(_ job: PlaceJob) {
        // Removed while it was on its way: then it is not wanted.
        guard kept.jobs.contains(where: { $0.id == job.id }) else { return }
        kept.missed.removeAll { $0.id == job.id }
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

    private func store() {
        sync()
        guard var file, !unreadable else { return }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            var options: Data.WritingOptions = .atomic
            #if os(iOS)
            // A place may be reached while the phone is locked.
            options.insert(.completeFileProtectionUntilFirstUserAuthentication)
            #endif
            try JSONEncoder().encode(kept).write(to: file, options: options)
            var no = URLResourceValues()
            no.isExcludedFromBackup = true
            try file.setResourceValues(no)
        } catch { return }
    }
}

/// Starts a job at its computer, by itself or when the owner taps.
enum PlaceStart {
    /// False when the computer didn't take it, or the owner hasn't agreed to who would read it.
    @MainActor
    static func start(_ job: PlaceJob, vault: any ComputerVault, settings: UserDefaults, connect: (Computer) -> any HeronLink) async -> Bool {
        guard let computer = try? vault.load().first(where: { $0.id == job.computer }) else { return false }
        let link = connect(computer)
        let taken = await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                do {
                    let readers = try await link.hello().ai ?? [PhoneModel.unnamedAI]
                    guard PhoneModel.agreed(to: readers, computer: job.computer, settings: settings) else { return false }
                    try await link.start(job)
                    return true
                } catch { return false }
            }
            // iOS gives the app about half a minute.
            group.addTask { try? await Task.sleep(for: .seconds(24)); return false }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
        await link.rest()
        return taken
    }
}
