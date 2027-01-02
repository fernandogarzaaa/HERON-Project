import Foundation
import Observation
import HeronCore

/// Heron recipes: pick a bundled example or paste one, fill its placeholders, see what it does and the permissions it
/// needs, dry-run it, then import it. Import is only offered after a dry run of exactly these values, and the
/// automation it saves is off and has no permissions: the owner turns it on, and grants more, in Schedules.
@MainActor
@Observable
public final class RecipesStore {
    public let client: any CoreClientProtocol
    public private(set) var bundled: [RecipeSummary] = []
    public private(set) var source: RecipeSource?
    public var pastedText = ""
    /// The owner's value for each placeholder. Changing one drops the dry run, so Import needs a new one.
    public var values: [String: String] = [:] { didSet { if values != oldValue { dryRun = nil } } }
    public private(set) var preview: RecipePreview?
    public private(set) var dryRun: RecipeDryRun?
    public private(set) var importedID: Int?
    public private(set) var error: String?
    public private(set) var isWorking = false

    public init(client: any CoreClientProtocol) { self.client = client }

    public func load() async {
        do { bundled = try await client.recipes() } catch { if !calledOff(error) { self.error = describe(error) } }
    }

    public func choose(_ source: RecipeSource) async {
        self.source = source
        values = [:]
        preview = nil
        dryRun = nil
        importedID = nil
        error = nil
        await refreshPreview()
        for p in preview?.placeholders ?? [] where values[p.name] == nil { values[p.name] = "" }
    }

    public func usePasted() async {
        let text = pastedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { error = "Paste a recipe (JSON or TOML) first."; return }
        await choose(.text(text))
    }

    public var canDryRun: Bool { source != nil && (preview?.missing.isEmpty ?? false) && preview?.error == nil && !isWorking }
    /// Import waits for a dry run that finished without failing, for these values.
    public var canImport: Bool { dryRun.map { $0.status != "failed" } ?? false && importedID == nil && !isWorking }

    public func refreshPreview() async {
        guard let source else { return }
        await work {
            let answer = try await client.previewRecipe(source, values: trimmedValues)
            if self.source == source { preview = answer }
        }
    }

    public func runDry() async {
        guard let source else { return }
        await refreshPreview()
        guard canDryRun else { return }
        let tried = trimmedValues
        await work {
            let answer = try await client.dryRunRecipe(source, values: tried)
            // A dry run of values that were changed meanwhile says nothing about the ones on screen.
            if self.source == source, trimmedValues == tried { dryRun = answer }
        }
    }

    public func importRecipe() async {
        guard let source, let check = dryRun?.check, canImport else { return }
        await work { importedID = try await client.importRecipe(source, values: trimmedValues, check: check) }
    }

    private var trimmedValues: [String: String] { values.mapValues { $0.trimmingCharacters(in: .whitespacesAndNewlines) } }

    private func work(_ body: () async throws -> Void) async {
        isWorking = true
        defer { isWorking = false }
        do {
            try await body()
            error = nil
        } catch {
            self.error = describe(error)
        }
    }
}

/// The recipe sheet's words. Public so tests check them directly.
public enum RecipeCopy {
    public static let intro = "A recipe is an automation someone shared, with blanks for you to fill. Heron shows what it does and what it needs, runs it once without doing anything, and saves it off, with no permissions."
    public static let grants = "Imported recipes get no permissions. Steps marked “waits for you” ask before they run until you allow more for this schedule."
    public static func imported(_ name: String) -> String { "Saved “\(name)” in Schedules, turned off. Turn it on there when you're ready." }
}
