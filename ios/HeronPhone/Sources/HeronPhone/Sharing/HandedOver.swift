#if os(iOS)
import UIKit
import UniformTypeIdentifiers

/// Reads what another app put in the share sheet.
enum HandedOver {
    struct All: Sendable {
        var links: [URL] = []
        var things: [SharedThing] = []
        var left: [String] = []
    }

    @MainActor
    static func read(_ items: [NSExtensionItem]) async -> All {
        var all = All()
        // One after the other: pictures take memory, and iOS gives the share sheet little.
        for provider in items.flatMap({ $0.attachments ?? [] }) where all.things.count <= SharedThing.most {
            do {
                let one = try await read(provider)
                switch one {
                case .link(let url):
                    if !all.links.contains(url), all.links.count < SharedThing.most { all.links.append(url) }
                case .things(let things): all.things += things
                }
            } catch {
                let why = PhoneModel.describe(error)
                if !all.left.contains(why) { all.left.append(why) }
            }
        }
        return all
    }

    private enum One: Sendable {
        case link(URL)
        case things([SharedThing])
    }

    @MainActor
    private static func read(_ provider: NSItemProvider) async throws -> One {
        let types = provider.registeredTypeIdentifiers.compactMap { UTType($0) }
        // Said before iOS copies the whole film.
        guard !types.contains(where: { $0.conforms(to: .movie) }) else { throw ShareReader.noFilm }
        // An address of a web page. A file has an address too, and is read as a file below.
        if types.contains(where: { $0.conforms(to: .url) && !$0.conforms(to: .fileURL) }), !types.contains(where: isFile) {
            let link = try await webPage(provider)
            guard let link else { throw ShareReader.Failed(words: "Heron can only open links to web pages.") }
            return .link(link)
        }
        if let type = types.first(where: isFile) {
            do {
                return .things(try await file(provider, type))
            } catch {
                // A screenshot that was just taken is a picture in memory and no file.
                guard type.conforms(to: .image), let image = await picture(provider), let data = image.pngData() else { throw error }
                return .things([try ShareReader.picture(data, name: provider.suggestedName ?? "Picture")])
            }
        }
        if types.contains(where: { $0.conforms(to: .text) }), let text = await words(provider) {
            // Some apps share a link as plain words.
            let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines))
            if let link = url.flatMap(Outgoing.link) { return .link(link) }
            return .things([try ShareReader.document(text, name: provider.suggestedName ?? "Text")])
        }
        throw ShareReader.Failed(words: "Heron can't take \(provider.suggestedName ?? "this") from here.")
    }

    /// Something with bytes of its own. Selected words are not: they come without a file.
    private static func isFile(_ type: UTType) -> Bool {
        type.conforms(to: .data) && !type.conforms(to: .url) && ![UTType.plainText, .utf8PlainText, .utf16PlainText, .utf16ExternalPlainText, .text, .html].contains(type)
    }

    private static func file(_ provider: NSItemProvider, _ type: UTType) async throws -> [SharedThing] {
        let name = provider.suggestedName
        return try await withCheckedThrowingContinuation { done in
            _ = provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { file, problem in
                // The file is gone when this returns.
                done.resume(with: Result {
                    guard let file else { throw problem ?? ShareReader.Failed(words: "Heron can't open this.") }
                    return try ShareReader.read(file, type: type, name: name ?? file.lastPathComponent)
                })
            }
        }
    }

    private static func webPage(_ provider: NSItemProvider) async throws -> URL? {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<URL?, Error>) in
            _ = provider.loadObject(ofClass: URL.self) { url, problem in
                if let problem { done.resume(throwing: problem) } else { done.resume(returning: url.flatMap(Outgoing.link)) }
            }
        }
    }

    private static func words(_ provider: NSItemProvider) async -> String? {
        await withCheckedContinuation { done in _ = provider.loadObject(ofClass: String.self) { text, _ in done.resume(returning: text) } }
    }

    private static func picture(_ provider: NSItemProvider) async -> UIImage? {
        await withCheckedContinuation { done in _ = provider.loadObject(ofClass: UIImage.self) { image, _ in done.resume(returning: image as? UIImage) } }
    }
}
#endif
