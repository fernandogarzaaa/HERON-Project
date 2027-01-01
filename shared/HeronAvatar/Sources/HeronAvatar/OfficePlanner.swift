import Foundation
import JavaScriptCore

/// Changes a plan of the office and works out the room, with `Characters/room.js`, which the browser runs too.
///
/// The script is Heron's own and runs with nothing but numbers: it can read no file and reach no network. An answer takes a
/// few thousandths of a second, so it can be asked while a piece of furniture is being dragged.
@MainActor
public final class OfficePlanner {
    public static let shared = OfficePlanner()

    /// What came of a change: the new plan, or the old one and why not (a key of `OfficeChoices.why`).
    public struct Outcome: Decodable, Sendable {
        public let plan: OfficePlan
        public let why: String?
        /// The new piece, when one was added.
        public let id: String?
    }

    /// What came of a change asked for in words.
    public struct Applied: Decodable, Sendable {
        public let plan: OfficePlan
        /// The kinds that found no free place.
        public let missing: [String]
    }

    /// Whether a piece may stand somewhere, and the floor or wall it would take up there, as from, to, from, to.
    public struct Try: Decodable, Sendable {
        public let why: String?
        public let ground: [Float]
    }

    /// Each question goes in as JSON and comes back as JSON.
    private static let calls = """
    const HeronRoomCalls = (() => {
      const R = HeronRoom, list = from => Object.entries(from).map(([key, name]) => ({ key, name }));
      let last = '', stood = null; const standing = (plan, rows) => { const key = JSON.stringify([plan, rows]); if (key !== last) { stood = R.layout(plan, rows); last = key; } return stood; };
      const calls = {
        choices: () => ({ styles: Object.entries(R.STYLES).map(([key, s]) => ({ key, name: s.name, wall: R.paint(s.wallColor), floor: R.paint(s.floorColor), cloth: R.paint(s.cloth), accent: R.paint(s.accent) })),
          walls: list(R.WALLS), floors: list(R.FLOORS), views: list(R.VIEWS), arts: list(R.ARTS), sizes: R.SIZES, why: R.WHY,
          kinds: Object.entries(R.KINDS).map(([key, K]) => ({ key, name: K.name, group: K.core ? null : K.group, colored: !!K.tint, sized: !!K.sizes, pictured: !!K.arts, hangs: !!K.wall, flat: !!K.flat })) }),
        clean: q => R.clean(q.plan),
        brief: q => R.brief(R.clean(q.plan)),
        arranged: q => R.arranged(q.plan),
        build: q => { const L = standing(q.plan, q.rows), B = R.build(L, q.night); return { ...B, grid: { ...B.grid, shut: Array.from(B.grid.shut) }, standing: L.pieces }; },
        standing: q => standing(q.plan, q.rows).pieces,
        test: q => { const L = standing(q.plan, q.rows), o = { ...L.pieces.find(p => p.id === q.id), ...q.to }; return { why: R.refuse(L, o), ground: R.footprint(o) }; },
        move: q => R.move(q.plan, q.rows, q.id, q.to),
        rotate: q => R.rotate(q.plan, q.rows, q.id),
        restyle: q => R.restyle(q.plan, q.rows, q.id, q.look),
        remove: q => R.remove(q.plan, q.id),
        add: q => R.add(q.plan, q.rows, q.kind),
        style: q => R.restyled(q.plan, q.style, q.furniture),
        apply: q => R.apply(q.plan, q.rows, q.change),
        piece: q => R.piece(q.plan, { kind: q.kind, turn: 0, size: 1 }, false),
        art: q => R.art(q.kind),
        paint: q => [R.paint(q.color, '#888888')],
      };
      return (name, question) => JSON.stringify(calls[name](JSON.parse(question)));
    })();
    """

    private let context: JSContext?
    private var known: OfficeChoices?
    private var paints: [String: OfficeColor] = [:]

    private init() {
        context = JSContext()
        context?.evaluateScript(CharacterFiles.room)
        context?.evaluateScript(Self.calls)
    }

    private struct Question: Encodable {
        /// A place to try. What is nil stays as it is.
        struct Spot: Encodable {
            var x: Double?, z: Double?, y: Double?, wall: String?
        }
        struct Look: Encodable {
            var color: String?, size: Double?, art: String?
        }
        var plan: OfficePlan?
        var rows: Int?
        var night: Bool?
        var id: String?
        var kind: String?
        var style: String?
        var furniture: Bool?
        var color: String?
        var to: Spot?
        var look: Look?
    }

    private func answer(_ name: String, _ question: String) -> Data? {
        // The function is a `const`, so it is no property of the global object and has to be asked for by name.
        guard let context, let said = context.evaluateScript("HeronRoomCalls")?.call(withArguments: [name, question]), said.isString else {
            context?.exception = nil
            return nil
        }
        return said.toString().data(using: .utf8)
    }

    private func ask<Answer: Decodable>(_ name: String, _ question: Question = Question()) -> Answer? {
        guard let asked = try? JSONEncoder().encode(question), let said = answer(name, String(decoding: asked, as: UTF8.self)) else { return nil }
        return try? JSONDecoder().decode(Answer.self, from: said)
    }

    /// Adds JSON from somewhere else to the question, as it is.
    private func ask<Answer: Decodable>(_ name: String, _ question: Question, _ key: String, _ json: Data) -> Answer? {
        guard let asked = try? JSONEncoder().encode(question), var whole = try? JSONSerialization.jsonObject(with: asked) as? [String: Any],
              let more = try? JSONSerialization.jsonObject(with: json, options: .fragmentsAllowed) else { return nil }
        whole[key] = more
        guard let data = try? JSONSerialization.data(withJSONObject: whole), let said = answer(name, String(decoding: data, as: UTF8.self)) else { return nil }
        return try? JSONDecoder().decode(Answer.self, from: said)
    }

    // MARK: Plans

    public var choices: OfficeChoices {
        if let known { return known }
        let made: OfficeChoices = ask("choices") ?? OfficeChoices(styles: [], walls: [], floors: [], views: [], arts: [], kinds: [], sizes: [1], why: [:])
        known = made
        return made
    }

    /// The first room, before anyone changed anything.
    public var first: OfficePlan { read(Data("null".utf8)) }

    /// A saved plan with only what this version knows. Anything else is the first room.
    public func read(_ saved: Data) -> OfficePlan {
        ask("clean", Question(), "plan", saved) ?? OfficePlan(style: "lakeside", big: false, wall: "plain", wallColor: "#f3eee5", floor: "planks", floorColor: "oak",
                                                             wood: "#e7cfac", cloth: "#6e9cc0", accent: "clay", view: "hills", moved: [:], things: [])
    }

    /// What to save: the plan as JSON, without what its style gives it anyway.
    public func brief(_ plan: OfficePlan) -> Data {
        guard let asked = try? JSONEncoder().encode(Question(plan: plan)), let said = answer("brief", String(decoding: asked, as: UTF8.self)) else {
            return (try? JSONEncoder().encode(plan)) ?? Data()
        }
        return said
    }

    /// Has the owner changed the furniture that came with the style?
    public func isArranged(_ plan: OfficePlan) -> Bool { ask("arranged", Question(plan: plan)) ?? false }

    /// Another style. The owner's own furniture stays, unless `furniture` is true.
    public func style(_ plan: OfficePlan, _ key: String, furniture: Bool) -> OfficePlan {
        ask("style", Question(plan: plan, style: key, furniture: furniture)) ?? plan
    }

    // MARK: Furniture

    public func standing(_ plan: OfficePlan, rows: Int) -> [OfficeBuilt.Standing] { ask("standing", Question(plan: plan, rows: rows)) ?? [] }

    /// May a piece stand there?
    public func test(_ plan: OfficePlan, rows: Int, id: String, x: Double, z: Double, y: Double? = nil, wall: String? = nil) -> Try? {
        ask("test", Question(plan: plan, rows: rows, id: id, to: .init(x: x, z: z, y: y, wall: wall)))
    }

    public func move(_ plan: OfficePlan, rows: Int, id: String, x: Double? = nil, z: Double? = nil, y: Double? = nil, wall: String? = nil) -> Outcome {
        outcome("move", Question(plan: plan, rows: rows, id: id, to: .init(x: x, z: z, y: y, wall: wall)))
    }

    /// A quarter turn.
    public func rotate(_ plan: OfficePlan, rows: Int, id: String) -> Outcome { outcome("rotate", Question(plan: plan, rows: rows, id: id)) }

    public func restyle(_ plan: OfficePlan, rows: Int, id: String, color: String? = nil, size: Double? = nil, art: String? = nil) -> Outcome {
        outcome("restyle", Question(plan: plan, rows: rows, id: id, look: .init(color: color, size: size, art: art)))
    }

    public func remove(_ plan: OfficePlan, id: String) -> Outcome { outcome("remove", Question(plan: plan, id: id)) }

    /// A new piece, in the best free place.
    public func add(_ plan: OfficePlan, rows: Int, kind: String) -> Outcome { outcome("add", Question(plan: plan, rows: rows, kind: kind)) }

    /// Carries out a change made from the owner's words, as `/api/office/room/describe` gives it.
    public func apply(_ change: Data, to plan: OfficePlan, rows: Int) -> Applied {
        ask("apply", Question(plan: plan, rows: rows), "change", change) ?? Applied(plan: plan, missing: [])
    }

    private func outcome(_ name: String, _ question: Question) -> Outcome {
        ask(name, question) ?? Outcome(plan: question.plan ?? first, why: "room", id: nil)
    }

    // MARK: Shapes

    public func build(_ plan: OfficePlan, rows: Int, night: Bool) -> OfficeBuilt? { ask("build", Question(plan: plan, rows: rows, night: night)) }

    /// One kind of furniture in the room's own colours, standing at 0.
    public func model(_ kind: String, in plan: OfficePlan) -> OfficeModel? { ask("piece", Question(plan: plan, kind: kind)) }

    /// What hangs in a frame.
    public func art(_ kind: String) -> [OfficeStroke] { ask("art", Question(kind: kind)) ?? [] }

    /// A colour of a plan, a name or `#rrggbb`.
    public func paint(_ color: String) -> OfficeColor {
        if let done = paints[color] { return done }
        let found: [String]? = ask("paint", Question(color: color))
        let made = OfficeColor(css: found?.first ?? "#888888")
        paints[color] = made
        return made
    }
}
