import Foundation
import Observation
import HeronCore

/// The folders Heron answers from, shown in the "Your files" sheet.
@MainActor
@Observable
public final class MyFilesStore {
    public let client: any CoreClientProtocol
    public private(set) var state: FileFolders?
    public private(set) var error: String?
    public private(set) var isWorking = false
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private var actionFailed = false
    public var pollInterval: Duration = .seconds(1)

    public init(client: any CoreClientProtocol) { self.client = client }

    /// Loads the folders, and keeps up while Heron reads them. It ends when the reading does, or with the task that called it.
    public func watch() async {
        while !Task.isCancelled {
            guard await run(.list, shows: false), state?.reading != nil else { return }
            let current = revision
            try? await Task.sleep(for: pollInterval)
            guard revision == current else { return }
        }
    }

    public func add(_ path: String) async { _ = await run(.add(path: path)) }
    public func remove(_ folder: FileFolder) async { _ = await run(.remove(path: folder.path)) }
    public func refresh() async { _ = await run(.refresh) }

    private func run(_ request: FilesRequest, shows: Bool = true) async -> Bool {
        guard !isWorking, !Task.isCancelled else { return false }
        revision += 1
        let current = revision
        if shows { isWorking = true }
        defer { if shows { isWorking = false } }
        do {
            let updated = try await client.fileFolders(request)
            guard current == revision, !Task.isCancelled else { return false }
            state = updated
            if shows { actionFailed = false }
            if !actionFailed { error = nil }
            return true
        } catch is CancellationError {
        } catch {
            guard current == revision, !Task.isCancelled else { return false }
            if shows { actionFailed = true }
            if shows || !actionFailed { self.error = describe(error) }
        }
        return false
    }

    // MARK: Words

    public static func count(of folder: FileFolder) -> String {
        guard folder.found else { return "Heron can't open this folder right now. It may be on a disk that isn't connected." }
        let skipped = folder.leftOut > 0 ? ", \(folder.leftOut) left out" : ""
        let indexed = countPhrase(folder.files, "file")
        if folder.incomplete == true {
            return "Incomplete scan. \(indexed) indexed\(skipped). Check folder access and choose “Look for changes”."
        }
        return "\(indexed) ready\(skipped)"
    }

    public static func reading(_ progress: ReadingProgress) -> String {
        if progress.total == 0 {
            return progress.done == 0 ? "Looking through your folders." : "Checked \(countPhrase(progress.done, "file")) so far."
        }
        return "Reading \(progress.done) of \(progress.total) files. You can ask about the ones already read."
    }

    /// Where the owner's words go. It has to be plain wherever a folder is picked.
    public static func privacy(_ state: FileFolders) -> String {
        "The index stays on this Mac. " + (state.modelIsLocal
            ? "Heron's AI model runs on this Mac too, so the passages it uses stay here. An agent with a model of its own sends them to that one."
            : "When you ask about your files, the passages Heron uses go to your AI model (\(state.model)). An agent with a model of its own sends them to that one.")
    }
}
