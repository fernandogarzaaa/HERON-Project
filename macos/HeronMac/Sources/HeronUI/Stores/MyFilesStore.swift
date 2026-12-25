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
    public var pollInterval: Duration = .seconds(1)

    public init(client: any CoreClientProtocol) { self.client = client }

    /// Loads the folders, and keeps up while Heron reads them. It ends when the reading does, or with the task that called it.
    public func watch() async {
        while !Task.isCancelled {
            await run(.list, shows: false)
            guard state?.reading != nil else { return }
            try? await Task.sleep(for: pollInterval)
        }
    }

    public func add(_ path: String) async { await run(.add(path: path)) }
    public func remove(_ folder: FileFolder) async { await run(.remove(path: folder.path)) }
    public func refresh() async { await run(.refresh) }

    private func run(_ request: FilesRequest, shows: Bool = true) async {
        if shows { isWorking = true }
        defer { if shows { isWorking = false } }
        do {
            state = try await client.fileFolders(request)
            error = nil
        } catch is CancellationError {
        } catch {
            self.error = describe(error)
        }
    }

    // MARK: Words

    public static func count(of folder: FileFolder) -> String {
        guard folder.found else { return "Heron can't open this folder right now. It may be on a disk that isn't connected." }
        let ready = "\(countPhrase(folder.files, "file")) ready"
        return folder.leftOut > 0 ? "\(ready), \(folder.leftOut) left out" : ready
    }

    public static func reading(_ progress: ReadingProgress) -> String {
        progress.total == 0 ? "Looking through your folders." : "Reading \(progress.done) of \(progress.total) files. You can ask about the ones already read."
    }

    /// Where the owner's words go. It has to be plain wherever a folder is picked.
    public static func privacy(_ state: FileFolders) -> String {
        "The index stays on this Mac. " + (state.modelIsLocal
            ? "Heron's AI model runs on this Mac too, so the passages it uses stay here. An agent with a model of its own sends them to that one."
            : "When you ask about your files, the passages Heron uses go to your AI model (\(state.model)). An agent with a model of its own sends them to that one.")
    }
}
