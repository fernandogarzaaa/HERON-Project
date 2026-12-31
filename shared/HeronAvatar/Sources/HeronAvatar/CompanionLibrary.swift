import SceneKit
import simd

@MainActor
enum CompanionLibrary {
    /// The sculptures as they were read. One that nobody wears or asked for lately can go.
    private static var templates = [URL: SCNNode]() { didSet { tidyLater() } }
    private static var used = [URL: ContinuousClock.Instant]()
    /// The copies in use. They share their points with the sculpture, so letting go of it first would only mean reading it twice.
    private static var worn = [URL: NSHashTable<SCNGeometry>]()
    /// How many characters are being made. Theirs must stay until they have them.
    private static var making = 0
    private static var tidying: Task<Void, Never>?
    static let keepsFor: Duration = .seconds(60)
    static var kept: Int { templates.count }
    private static var loading = [URL: Task<Void, Never>]()

    /// Lets go of what nobody wears and nobody has asked for in `time`.
    static func tidy(unusedFor time: Duration = keepsFor) {
        guard making == 0 else { return }
        let now = ContinuousClock.now
        for url in templates.keys where now - (used[url] ?? now) >= time && worn[url]?.allObjects.isEmpty != false {
            templates[url] = nil
            used[url] = nil
            worn[url] = nil
        }
    }

    private static func tidyLater() {
        guard tidying == nil, !templates.isEmpty else { return }
        tidying = Task {
            try? await Task.sleep(for: keepsFor)
            tidying = nil
            tidy()
            tidyLater()
        }
    }

    static func now(_ look: AgentLook, light: Bool) -> CharacterModel? {
        for url in resources(look) where templates[url] == nil {
            store(try? SCNScene(url: url, options: [.convertToYUp: true]), at: url)
        }
        return CharacterWorkshop.shared.model(look, light: light, style: style(look))
    }

    static func ready(_ look: AgentLook, light: Bool) -> CharacterModel? {
        guard resources(look).allSatisfy({ templates[$0] != nil }) else { return nil }
        return CharacterWorkshop.shared.ready(look, light: light, style: style(look))
    }

    static func made(_ look: AgentLook, light: Bool) async -> CharacterModel? {
        making += 1
        defer {
            making -= 1
            _ = resources(look)
        }
        for url in resources(look) where templates[url] == nil {
            guard !Task.isCancelled else { return nil }
            if let active = loading[url] {
                await active.value
                continue
            }
            let loaded: @MainActor @Sendable (sending SCNScene?) -> Void = { scene in
                store(scene, at: url)
                loading[url] = nil
            }
            let job = Task.detached(priority: .userInitiated) {
                let scene = try? SCNScene(url: url, options: [.convertToYUp: true])
                await loaded(scene)
            }
            loading[url] = job
            await job.value
        }
        guard !Task.isCancelled else { return nil }
        return await CharacterWorkshop.shared.made(look, light: light, style: style(look))
    }

    private static func resources(_ look: AgentLook) -> [URL] {
        guard let body = CompanionBody(look: look), let url = body.url else { return [] }
        let all = [url, body.hairURL(look)].compactMap { $0 } + CompanionAccessory.selected(by: look).compactMap { body.url(for: $0) }
        let now = ContinuousClock.now
        for url in all { used[url] = now }
        return all
    }

    private static func style(_ look: AgentLook) -> CompanionStyle? {
        guard let body = CompanionBody(look: look), let url = body.url, templates[url] != nil else { return nil }
        var top: Float = 0, radius: Float = 0
        let pieces = CompanionAccessory.selected(by: look).filter { piece in
            guard let asset = body.url(for: piece), let item = templates[asset] else { return false }
            let box = item.boundingBox, place = body.placement(piece)
            let high = place * SIMD4<Float>(Float(box.max.x), Float(box.max.y), Float(box.max.z), 1)
            let low = place * SIMD4<Float>(Float(box.min.x), Float(box.min.y), Float(box.min.z), 1)
            top = max(top, high.y)
            radius = max(radius, abs(high.x), abs(low.x))
            return true
        }
        if let hair = body.hairURL(look), let item = templates[hair] {
            let box = item.boundingBox
            top = max(top, Float(box.max.y))
            radius = max(radius, Float(max(box.max.x, -box.min.x)))
        }
        return CompanionStyle(body: body, accessories: pieces, hair: body.hair(look), sculptedGlasses: body.wearsSculptedGlasses(look), accessoryTop: top, accessoryRadius: radius)
    }

    private static func store(_ scene: SCNScene?, at url: URL) {
        guard let root = scene?.rootNode, templates[url] == nil,
              !root.childNodes(passingTest: { node, _ in node.geometry != nil }).isEmpty else { return }
        templates[url] = root
    }

    private static func wear(_ geometry: SCNGeometry?, of url: URL) {
        let copies = worn[url] ?? .weakObjects()
        copies.add(geometry)
        worn[url] = copies
    }

    static func skin(for body: CompanionBody, without hidden: String? = nil) -> CompanionSkin? {
        guard let url = body.url, let source = templates[url] else { return nil }
        let skin = CompanionSkin(template: source, pivots: body.binding.pivots, without: hidden)
        wear(skin?.mesh.geometry, of: url)
        return skin
    }

    static func accessory(_ piece: CompanionAccessory, for body: CompanionBody) -> SCNNode? {
        guard let url = body.url(for: piece), let clone = copy(url) else { return nil }
        let place = SCNNode()
        place.simdTransform = body.placement(piece)
        place.addChildNode(clone)
        return place
    }

    static func hair(_ look: AgentLook, for body: CompanionBody) -> SCNNode? { body.hairURL(look).flatMap(copy) }

    private static func copy(_ url: URL) -> SCNNode? {
        guard let source = templates[url] else { return nil }
        let clone = source.clone()
        for node in clone.childNodes(passingTest: { node, _ in node.geometry != nil }) {
            guard node.skinner == nil, let copy = node.geometry?.copy() as? SCNGeometry else { return nil }
            let materials = copy.materials.compactMap { $0.copy() as? SCNMaterial }
            guard !materials.isEmpty, materials.count == copy.materials.count else { return nil }
            copy.materials = materials
            node.geometry = copy
            wear(copy, of: url)
        }
        return clone
    }
}
