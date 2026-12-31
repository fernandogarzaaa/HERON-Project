import CryptoKit
import Foundation

/// Messages from the share sheet that wait until the computer answers. The app sends new ones by itself and shows the
/// owner the older ones, so that nothing starts long after it was forgotten.
public struct Outbox: Sendable {
    /// The most that wait for one computer.
    static let most = 20
    /// How long one may still go out by itself, in seconds.
    static let soon = 3 * 3_600.0
    /// How long one waits at all. The computer knows a message's name a little longer than this.
    static let longest = 7 * 86_400.0

    /// One that waits, without its pictures.
    public struct Kept: Equatable, Identifiable, Sendable {
        /// Its file.
        public let id: URL
        let since: Date
        let text: String
        let names: [String]
        /// The file is there and says nothing any more. It stays until the owner removes it.
        var isDamaged = false
    }

    private let folder: URL?

    /// Nil for the folder both the app and the share sheet reach.
    public init(folder: URL? = nil) { self.folder = folder ?? AppGroup.folder?.appending(path: "Outbox", directoryHint: .isDirectory) }

    /// The computer chose its id, so it is not used as a path.
    private func place(_ computer: String) -> URL? {
        folder?.appending(path: SHA256.hash(data: Data(computer.utf8)).map { String(format: "%02x", $0) }.joined(), directoryHint: .isDirectory)
    }

    public func keep(_ message: Outgoing, for computer: String, at now: Date = .now) throws {
        guard let place = place(computer) else { throw LinkError.refused("This phone could not keep it. Try again.") }
        try Self.prepare(place)
        guard try pending(in: place, at: now).count < Self.most else { throw LinkError.refused("\(Self.most) things are waiting already. Open the app where it can reach your computer first.") }
        // The time stands first in the name, so the names sort by it.
        try Self.write(try JSONEncoder().encode(message), to: place.appending(path: "\(Int(now.timeIntervalSince1970 * 1_000))-\(UUID().uuidString).json"))
    }

    private static func prepare(_ place: URL) throws {
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        // It is sent soon or not at all, so it has no place in a backup.
        var kept = place, values = URLResourceValues()
        values.isExcludedFromBackup = true
        try kept.setResourceValues(values)
    }

    static func write(_ data: Data, to file: URL) throws {
        try prepare(file.deletingLastPathComponent())
        var options: Data.WritingOptions = .atomic
        #if os(iOS)
        // Not readable while the phone is locked. It is only ever sent with the app on screen.
        options.insert(.completeFileProtection)
        #endif
        try data.write(to: file, options: options)
    }

    /// What was done on this computer's pages and waits to be saved there.
    func pageEdits(for computer: String) -> URL? { place(computer)?.appending(path: "pages") }

    /// The files that wait, the oldest first. They are read one at a time, because pictures are large.
    func waiting(for computer: String) -> [URL] {
        guard let place = place(computer) else { return [] }
        return (try? files(in: place)) ?? []
    }

    private func files(in place: URL) throws -> [URL] {
        let files = try FileManager.default.contentsOfDirectory(at: place, includingPropertiesForKeys: nil)
        return files.filter { !$0.hasDirectoryPath && $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    func pending(for computer: String) -> [URL] {
        guard let place = place(computer) else { return [] }
        return (try? pending(in: place, at: .now)) ?? []
    }

    private func pending(in place: URL, at now: Date) throws -> [URL] {
        var expired = false
        let pending = try files(in: place).filter { file in
            let elapsed = age(file, at: now)
            guard elapsed.isFinite else { return false }
            guard elapsed > Self.longest else { return true }
            if (try? FileManager.default.removeItem(at: file)) != nil { expired = true }
            return false
        }
        if expired {
            try? Data().write(to: place.appending(path: "expired"), options: .withoutOverwriting)
        }
        return pending
    }

    func takeExpiryNotice(for computer: String) -> Bool {
        guard let place = place(computer) else { return false }
        return (try? FileManager.default.removeItem(at: place.appending(path: "expired"))) != nil
    }

    private enum Opened {
        case message(Outgoing)
        /// It can't be opened while the phone is locked, and is still good.
        case closed
        case damaged
    }

    private func open(_ file: URL) -> Opened {
        guard let data = try? Data(contentsOf: file) else { return .closed }
        return (try? JSONDecoder().decode(Outgoing.self, from: data)).map(Opened.message) ?? .damaged
    }

    func read(_ file: URL) -> Outgoing? { if case .message(let message) = open(file) { message } else { nil } }

    /// What waits, for the owner to see.
    func list(for computer: String) -> [Kept] {
        pending(for: computer).compactMap { file -> Kept? in
            autoreleasepool { () -> Kept? in
                let since = Date(timeIntervalSinceNow: -age(file))
                return switch open(file) {
                case .message(let message): Kept(id: file, since: since, text: message.text, names: message.things.map(\.name))
                case .damaged: Kept(id: file, since: since, text: "", names: [], isDamaged: true)
                case .closed: nil
                }
            }
        }
    }

    func remove(_ file: URL) { try? FileManager.default.removeItem(at: file) }

    /// How long a file has waited, in seconds.
    func age(_ file: URL, at now: Date = .now) -> Double {
        guard let made = file.lastPathComponent.split(separator: "-").first.flatMap({ Int64($0) }) else { return .nan }
        return ((now.timeIntervalSince1970 * 1_000).rounded(.towardZero) - Double(made)) / 1_000
    }

    /// A computer that is paired again has a new id.
    func move(from old: String, to new: String) {
        guard let from = place(old), let to = place(new),
              !waiting(for: old).isEmpty || FileManager.default.fileExists(atPath: from.appending(path: "pages").path) else { return }
        remove(to)
        try? FileManager.default.moveItem(at: from, to: to)
    }

    func forget(_ computer: String) { if let place = place(computer) { remove(place) } }
}
