import JavaScriptCore
import simd

/// The movement of one character. `Characters/characters.js` works it out, so it is the browser's movement exactly.
@MainActor
final class CharacterMotion {
    /// One engine for everybody who moves. Shapes are built in another one, so a new character never holds up the others.
    private static let script = CharacterScript()

    struct Joint {
        var place = SIMD3<Float>(), turn = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), size = SIMD3<Float>(1, 1, 1), seen = true
    }

    private let actor: JSValue
    private(set) var joints: [Joint]
    /// Turn, nod, tilt and breath.
    private(set) var bend = SIMD4<Float>()

    init?(_ model: CharacterModel) {
        guard let actor = Self.script?.actor(plan: model.plan) else { return nil }
        self.actor = actor
        joints = Array(repeating: Joint(), count: model.bones.count)
    }

    func react(_ name: String, at time: Float) { actor.invokeMethod("react", withArguments: [name, time]) }

    /// What happened since the last call.
    func events() -> [String] { actor.invokeMethod("events", withArguments: [])?.toArray() as? [String] ?? [] }

    func step(_ pose: String, seated: Bool, time: Float, dt: Float, still: Bool, mouth: AvatarMouth?, owner: Float?, eye: Float?) {
        let given: [Any] = [pose, seated, time, dt, still, mouth?.open ?? -1, mouth?.wide ?? 0, mouth?.stress ?? 0, owner ?? -1, eye ?? 99]
        guard let made = actor.invokeMethod("step", withArguments: given), made.isObject, let js = actor.context.jsGlobalContextRef,
              let object = JSValueToObject(js, made.jsValueRef, nil), JSObjectGetTypedArrayLength(js, object, nil) == joints.count * 11 + 4,
              let start = JSObjectGetTypedArrayBytesPtr(js, object, nil) else { return }
        let n = start.assumingMemoryBound(to: Float.self)
        for i in joints.indices {
            let k = i * 11
            joints[i] = Joint(place: v3(n[k], n[k + 1], n[k + 2]), turn: simd_quatf(ix: n[k + 3], iy: n[k + 4], iz: n[k + 5], r: n[k + 6]),
                              size: v3(n[k + 7], n[k + 8], n[k + 9]), seen: n[k + 10] > 0.5)
        }
        let o = joints.count * 11
        bend = SIMD4<Float>(n[o], n[o + 1], n[o + 2], n[o + 3])
    }
}
