import Foundation
import JavaScriptCore
import simd

/// The shapes of one character, as `Characters/characters.js` gives them. The browser draws the same ones.
///
/// The script is Heron's own and runs with nothing but numbers: it can read no file and reach no network.
struct CharacterModel: Sendable {
    struct Bone: Sendable {
        let name: String
        let parent: String?
        /// Where it is in its parent when the character stands still.
        let rest: SIMD3<Float>
    }

    /// One shape with one surface, on one bone.
    struct Part: Sendable {
        let bone: String
        let material: String
        var places: [SIMD3<Float>] = []
        var facing: [SIMD3<Float>] = []
        var spots: [SIMD2<Float>] = []
        /// In linear light. A fourth number, 1, makes it the size SceneKit reads.
        var paint: [SIMD4<Float>] = []
        var corners: [UInt32] = []
    }

    let bones: [Bone]
    let parts: [Part]
    /// How the build stretches the whole character.
    let stretch: SIMD3<Float>
    /// The height of the eyes and of the highest point, and how far the head reaches to the side, before the stretch.
    let eye: Float, top: Float, wide: Float
    /// Where the neck starts and stops bending, and where the chest rises.
    let low: Float, high: Float, chest: Float
    /// What the script needs to move this character, as JSON.
    let plan: String
    var style: CompanionStyle?
}

/// Builds characters away from the main thread, and keeps the latest ones.
final class CharacterWorkshop: @unchecked Sendable {
    static let shared = CharacterWorkshop()

    /// Guards `kept` and `order`, and is held only to look at them: the main thread must never wait for a build.
    private let lock = NSLock()
    private var kept: [String: CharacterModel] = [:]
    private var order: [String] = []
    /// One build at a time. Only this queue touches `script`.
    private let bench = DispatchQueue(label: "heron.characters", qos: .userInitiated)
    private var script: CharacterScript?

    /// Builds it if need be, and waits for that: up to half a second. For a still picture that has to be there at once.
    func model(_ look: AgentLook, light: Bool, style: CompanionStyle? = nil) -> CharacterModel? {
        ready(look, light: light, style: style) ?? bench.sync { build(look, light: light, style: style) }
    }

    /// The same without holding up the caller's thread.
    func made(_ look: AgentLook, light: Bool, style: CompanionStyle? = nil) async -> CharacterModel? {
        if let known = ready(look, light: light, style: style) { return known }
        return await withCheckedContinuation { done in
            bench.async { done.resume(returning: self.build(look, light: light, style: style)) }
        }
    }

    /// The model if it has been built, without a wait.
    func ready(_ look: AgentLook, light: Bool, style: CompanionStyle? = nil) -> CharacterModel? {
        let key = Self.key(look, light: light, style: style)
        return lock.withLock { kept[key] }
    }

    /// On `bench` only.
    private func build(_ look: AgentLook, light: Bool, style: CompanionStyle? = nil) -> CharacterModel? {
        // Somebody may have asked for the same one just before.
        if let known = ready(look, light: light, style: style) { return known }
        if script == nil { script = CharacterScript() }
        guard let made = script?.build(look, light: light, style: style) else { return nil }
        let key = Self.key(look, light: light, style: style)
        lock.withLock {
            kept[key] = made
            order.append(key)
            if order.count > 24 { kept[order.removeFirst()] = nil }
        }
        return made
    }

    /// What is on the desk is not part of the body.
    private static func key(_ look: AgentLook, light: Bool, style: CompanionStyle? = nil) -> String {
        var look = look
        look.desk = ""
        return "\(look)|\(light)|\(style?.key ?? "")"
    }
}

/// The script in a JavaScript engine of its own. Use each one from one thread at a time.
final class CharacterScript {
    private let context: JSContext
    private let library: JSValue

    init?() {
        guard let context = JSContext(), context.evaluateScript(CharacterFiles.script) != nil,
              let library = context.objectForKeyedSubscript("HeronCharacters"), library.isObject else { return nil }
        self.context = context
        self.library = library
    }

    /// What moves a character: see `CharacterMotion`.
    func actor(plan: String) -> JSValue? {
        guard let model = context.objectForKeyedSubscript("JSON").invokeMethod("parse", withArguments: [plan]),
              let actor = library.invokeMethod("actor", withArguments: [model]), actor.isObject else { return nil }
        return actor
    }

    func build(_ look: AgentLook, light: Bool, style: CompanionStyle? = nil) -> CharacterModel? {
        let choices = ["body": look.body, "color": look.color, "outfit": look.outfit, "skin": look.skin, "hair": look.hair, "hat": look.hat,
                       "glasses": look.glasses, "face": look.face, "wear": look.wear, "mark": look.mark, "build": look.build]
        var options: [String: Any] = ["light": light]
        if let style { options["fit"] = style.fit }
        guard let made = library.invokeMethod("build", withArguments: [choices, options]), made.isObject else {
            context.exception = nil
            return nil
        }
        var bones: [CharacterModel.Bone] = []
        for bone in items(made["bones"]) {
            let rest = (bone["rest"].toArray() as? [NSNumber] ?? []).map(\.floatValue)
            guard rest.count == 3 else { return nil }
            let parent = bone["parent"]
            bones.append(.init(name: bone["name"].toString(), parent: parent.isString ? parent.toString() : nil, rest: v3(rest[0], rest[1], rest[2])))
        }
        // One shape for each bone and surface: SceneKit draws one large shape faster than many small ones.
        var parts: [String: CharacterModel.Part] = [:], order: [String] = []
        func part(_ from: JSValue) -> String {
            let bone: String = from["bone"].toString(), material: String = from["material"].toString(), key = bone + " " + material
            if parts[key] == nil {
                parts[key] = .init(bone: bone, material: material)
                order.append(key)
            }
            return key
        }
        for mesh in items(made["meshes"]) {
            let key = part(mesh)
            add(mesh, to: &parts[key]!)
        }
        var leaves: [String: CharacterModel.Part] = [:]
        for tufts in items(made["tufts"]) {
            let name: String = tufts["shape"].toString()
            if leaves[name] == nil {
                var leaf = CharacterModel.Part(bone: "", material: "")
                add(made["leaves"][name], to: &leaf)
                if light { Self.trim(&leaf) }
                leaves[name] = leaf
            }
            let key = part(tufts)
            spread(leaves[name]!, places: floats(tufts["matrices"]), paints: floats(tufts["colors"]), over: &parts[key]!)
        }
        let rig = made["rig"], stretch = (made["stretch"].toArray() as? [NSNumber] ?? [1, 1, 1]).map(\.floatValue)
        let plan = library.context.evaluateScript("(m) => JSON.stringify({ bones: m.bones, rig: m.rig })").call(withArguments: [made]).toString() ?? "{}"
        return CharacterModel(bones: bones, parts: order.compactMap { parts[$0] }, stretch: v3(stretch[0], stretch[1], stretch[2]),
                              eye: number(made["eye"]), top: number(made["top"]), wide: number(made["wide"]),
                              low: number(rig["low"]), high: number(rig["high"]), chest: number(rig["chest"]), plan: plan, style: style)
    }

    // MARK: Reading what the script made

    private func number(_ value: JSValue) -> Float { Float(value.toDouble()) }

    private func items(_ list: JSValue) -> [JSValue] {
        (0..<Int(list["length"].toInt32())).map { list.atIndex($0) }
    }

    private func read<Element>(_ array: JSValue, as type: Element.Type) -> [Element] {
        let ref = array.jsValueRef, js = context.jsGlobalContextRef
        guard let ref, let js, let object = JSValueToObject(js, ref, nil), let start = JSObjectGetTypedArrayBytesPtr(js, object, nil) else { return [] }
        let count = JSObjectGetTypedArrayLength(js, object, nil)
        return Array(UnsafeBufferPointer(start: start.assumingMemoryBound(to: Element.self), count: count))
    }

    private func floats(_ array: JSValue) -> [Float] { read(array, as: Float.self) }

    /// Adds a shape as it is. Pictures start at the top here and at the bottom in the browser.
    private func add(_ shape: JSValue, to part: inout CharacterModel.Part) {
        let places = floats(shape["positions"]), facing = floats(shape["normals"]), spots = floats(shape["uvs"]), paint = floats(shape["colors"])
        let first = UInt32(part.places.count), count = places.count / 3
        guard facing.count == count * 3, spots.count == count * 2, paint.count == count * 3 else { return }
        for i in 0..<count {
            part.places.append(v3(places[i * 3], places[i * 3 + 1], places[i * 3 + 2]))
            part.facing.append(v3(facing[i * 3], facing[i * 3 + 1], facing[i * 3 + 2]))
            part.spots.append(SIMD2<Float>(spots[i * 2], 1 - spots[i * 2 + 1]))
            part.paint.append(SIMD4<Float>(paint[i * 3], paint[i * 3 + 1], paint[i * 3 + 2], 1))
        }
        for corner in read(shape["indices"], as: UInt32.self) { part.corners.append(first + corner) }
    }

    /// Gives a leaf the outline of a feather. A light character is drawn small, where edges cut out of a picture would flicker
    /// and edges of the shape itself are smooth.
    private static func trim(_ leaf: inout CharacterModel.Part) {
        for i in leaf.places.indices {
            let along: Float = min(1, max(0, leaf.places[i].y)), bulge: Float = sin(Float.pi * (0.15 + 0.85 * along))
            leaf.places[i].x *= max(0.12, bulge.squareRoot())
        }
    }

    /// Adds one leaf for every feather or tuft: twelve numbers say how it lies, three how it is coloured.
    private func spread(_ leaf: CharacterModel.Part, places: [Float], paints: [Float], over part: inout CharacterModel.Part) {
        let count = min(places.count / 12, paints.count / 3), points = leaf.places.count
        part.places.reserveCapacity(part.places.count + count * points)
        part.facing.reserveCapacity(part.facing.count + count * points)
        part.spots.reserveCapacity(part.spots.count + count * points)
        part.paint.reserveCapacity(part.paint.count + count * points)
        part.corners.reserveCapacity(part.corners.count + count * leaf.corners.count)
        for i in 0..<count {
            let k = i * 12
            let x = v3(places[k], places[k + 1], places[k + 2]), y = v3(places[k + 3], places[k + 4], places[k + 5])
            let z = v3(places[k + 6], places[k + 7], places[k + 8]), root = v3(places[k + 9], places[k + 10], places[k + 11])
            // Directions shrink where places stretch.
            let nx: SIMD3<Float> = x / simd_length_squared(x), ny: SIMD3<Float> = y / simd_length_squared(y), nz: SIMD3<Float> = z / simd_length_squared(z)
            let tint = SIMD4<Float>(paints[i * 3], paints[i * 3 + 1], paints[i * 3 + 2], 1), first = UInt32(part.places.count)
            for j in 0..<points {
                let p = leaf.places[j], n = leaf.facing[j]
                var place: SIMD3<Float> = root
                place += x * p.x
                place += y * p.y
                place += z * p.z
                var facing: SIMD3<Float> = nx * n.x
                facing += ny * n.y
                facing += nz * n.z
                part.places.append(place)
                part.facing.append(simd_normalize(facing))
                part.paint.append(leaf.paint[j] * tint)
            }
            part.spots.append(contentsOf: leaf.spots)
            for corner in leaf.corners { part.corners.append(first + corner) }
        }
    }
}

private extension JSValue {
    subscript(_ name: String) -> JSValue { objectForKeyedSubscript(name) }
}
