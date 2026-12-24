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
        guard waiting(for: computer).count < Self.most else { throw LinkError.refused("\(Self.most) things are waiting already. Open the app where it can reach your computer first.") }
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        // It is sent soon or not at all, so it has no place in a backup.
        var kept = place, values = URLResourceValues()
        values.isExcludedFromBackup = true
        try kept.setResourceValues(values)
        var options: Data.WritingOptions = .atomic
        #if os(iOS)
        // Not readable while the phone is locked. It is only ever sent with the app on screen.
        options.insert(.completeFileProtection)
        #endif
        // The time stands first in the name, so the names sort by it.
        try JSONEncoder().encode(message).write(to: place.appending(path: "\(Int(now.timeIntervalSince1970 * 1_000))-\(UUID().uuidString).json"), options: options)
    }

    /// The files that wait, the oldest first. They are read one at a time, because pictures are large.
    func waiting(for computer: String) -> [URL] {
        guard let place = place(computer), let files = try? FileManager.default.contentsOfDirectory(at: place, includingPropertiesForKeys: nil) else { return [] }
        return files.filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    func read(_ file: URL) -> Outgoing? {
        // It can't be opened while the phone is locked, and is still good.
        guard let data = try? Data(contentsOf: file) else { return nil }
        let message = try? JSONDecoder().decode(Outgoing.self, from: data)
        if message == nil { remove(file) }
        return message
    }

    /// What waits, for the owner to see.
    func list(for computer: String) -> [Kept] {
        waiting(for: computer).compactMap { file in
            autoreleasepool {
                read(file).map { Kept(id: file, since: Date(timeIntervalSinceNow: -age(file)), text: $0.text, names: $0.things.map(\.name)) }
            }
        }
    }

    func remove(_ file: URL) { try? FileManager.default.removeItem(at: file) }

    /// How long a file has waited, in seconds.
    func age(_ file: URL, at now: Date = .now) -> Double {
        let made = file.lastPathComponent.split(separator: "-").first.flatMap { Double($0) } ?? 0
        return now.timeIntervalSince1970 - made / 1_000
    }

    /// A computer that is paired again has a new id.
    func move(from old: String, to new: String) {
        guard let from = place(old), let to = place(new), !waiting(for: old).isEmpty else { return }
        remove(to)
        try? FileManager.default.moveItem(at: from, to: to)
    }

    func forget(_ computer: String) { if let place = place(computer) { remove(place) } }
}
