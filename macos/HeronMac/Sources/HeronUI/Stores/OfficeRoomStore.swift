import Foundation
import Observation
import HeronAvatar
import HeronCore

/// How the office is arranged, and changing it. Every change shows at once, can be undone, and is saved a moment later.
@MainActor
@Observable
public final class OfficeRoomStore {
    public let client: any CoreClientProtocol
    /// nil until the core has answered: until then nothing can be changed, so a saved room is never written over.
    public private(set) var plan: OfficePlan?
    public private(set) var isEditing = false
    /// The chosen piece of furniture.
    public private(set) var picked: String?
    /// What came of the last change, or why it could not be done.
    public private(set) var note = ""
    public var failure: String? { askFailure ?? saveFailure }
    private var askFailure: String?
    /// Why the room as it is on screen is not saved yet. It stays until a save works, also with the editor closed.
    public private(set) var saveFailure: String?
    public private(set) var isAsking = false
    /// Rows of desks. More agents need more of them, and the room grows.
    var rows = 2

    private var past: [OfficePlan] = []
    private var future: [OfficePlan] = []
    @ObservationIgnored private var unsaved = false
    @ObservationIgnored private var resting: Task<Void, Never>?
    @ObservationIgnored private var lastSave: Task<Void, Never>?
    @ObservationIgnored private var saving = 0
    @ObservationIgnored private var question = 0

    private var planner: OfficePlanner { .shared }

    public init(client: any CoreClientProtocol) { self.client = client }

    public var canUndo: Bool { !past.isEmpty }
    public var canRedo: Bool { !future.isEmpty }

    /// Another device may have changed the room, so this runs again now and then. What is being changed here is newer.
    public func load() async {
        guard !isEditing, !unsaved, saving == 0 else { return }
        guard let data = try? await client.office(.room), let answer = try? JSONDecoder().decode(ArrangedOffice.self, from: data) else { return }
        guard !isEditing, !unsaved, saving == 0 else { return }
        let next = planner.read(answer.data)
        if next != plan { plan = next }
    }

    public func edit() {
        guard plan != nil else { return }
        isEditing = true
        note = ""
        askFailure = nil
    }

    /// Stops changing the room, and saves what is not saved yet.
    public func finish() {
        question += 1
        isAsking = false
        isEditing = false
        picked = nil
        past = []
        future = []
        saveNow()
    }

    // MARK: Changing

    /// Every change goes through here, so each one can be undone.
    private func change(_ next: OfficePlan, _ said: String = "") {
        guard let plan else { return }
        note = said
        guard next != plan else { return }
        past.append(plan)
        if past.count > 60 { past.removeFirst() }
        future = []
        show(next)
    }

    private func show(_ next: OfficePlan) {
        plan = next
        if let picked, !isThere(picked, in: next) { self.picked = nil }
        unsaved = true
        resting?.cancel()
        resting = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            if !Task.isCancelled { self?.saveNow() }
        }
    }

    private func isThere(_ id: String, in plan: OfficePlan) -> Bool { !id.hasPrefix("t") || id == "table" || plan.things.contains { $0.id == id } }

    @discardableResult
    private func take(_ outcome: OfficePlanner.Outcome, _ said: String = "") -> Bool {
        if let why = outcome.why {
            note = planner.choices.why[why] ?? "That can't be done."
            return false
        }
        change(outcome.plan, said)
        return true
    }

    public func undo() {
        guard let plan, let last = past.popLast() else { return }
        future.append(plan)
        note = ""
        show(last)
    }

    public func redo() {
        guard let plan, let next = future.popLast() else { return }
        past.append(plan)
        note = ""
        show(next)
    }

    public func startAgain() { change(planner.first, "Back to the first room. Undo brings yours back.") }

    /// Has the owner's own furniture, which a new style leaves where it is.
    public var isArranged: Bool { plan.map(planner.isArranged) ?? false }

    public func style(_ key: String) {
        guard let plan else { return }
        let mine = planner.isArranged(plan)
        change(planner.style(plan, key, furniture: !mine), mine ? "Your furniture stayed where it was." : "")
    }

    /// The furniture that comes with the style, in place of the owner's.
    public func useItsFurniture() {
        guard let plan else { return }
        change(planner.style(plan, plan.style, furniture: true))
    }

    public func set<Value>(_ part: WritableKeyPath<OfficePlan, Value>, _ value: Value) {
        guard var next = plan else { return }
        next[keyPath: part] = value
        // Gold and violet carry a meaning, so the planner may give back a neighbour.
        if let data = try? JSONEncoder().encode(next) { next = planner.read(data) }
        change(next)
    }

    // MARK: Furniture

    /// Everything that stands or hangs in the room, desks included.
    public var standing: [OfficeBuilt.Standing] { plan.map { planner.standing($0, rows: rows) } ?? [] }
    public var pickedPiece: OfficeBuilt.Standing? { picked.flatMap { id in standing.first { $0.id == id } } }

    public func pick(_ id: String?) {
        guard id != picked else { return }
        picked = id
        note = ""
    }

    public func add(_ kind: String) {
        guard let plan else { return }
        let made = planner.add(plan, rows: rows, kind: kind), name = planner.choices.kind(kind)?.name ?? "It"
        if take(made, "\(name) added. Drag it where you want it.") { picked = made.id }
    }

    @discardableResult
    public func move(_ id: String, x: Double? = nil, z: Double? = nil, y: Double? = nil, wall: String? = nil) -> Bool {
        guard let plan else { return false }
        return take(planner.move(plan, rows: rows, id: id, x: x, z: z, y: y, wall: wall))
    }

    /// A quarter of a metre to a side, or up and down on a wall.
    public func nudge(_ right: Double, _ down: Double) {
        guard let o = pickedPiece else { return }
        let across = right * 0.25, along = down * 0.25
        switch o.wall {
        case "back"?: move(o.id, x: o.x + across, y: (o.y ?? 0) - along)
        case "left"?: move(o.id, z: o.z - across, y: (o.y ?? 0) - along)
        default: move(o.id, x: o.x + across, z: o.z + along)
        }
    }

    public func turn() {
        guard let plan, let o = pickedPiece, o.wall == nil else { return }
        take(planner.rotate(plan, rows: rows, id: o.id))
    }

    /// The next size there is.
    public func resize() {
        guard let plan, let o = pickedPiece else { return }
        let sizes = planner.choices.sizes, now = sizes.firstIndex(of: o.size ?? 1) ?? 0
        take(planner.restyle(plan, rows: rows, id: o.id, size: sizes[(now + 1) % sizes.count]))
    }

    /// The next picture there is.
    public func changePicture() {
        guard let plan, let o = pickedPiece else { return }
        let arts = planner.choices.arts.map(\.key), now = arts.firstIndex(of: o.art ?? "heron") ?? 0
        guard !arts.isEmpty else { return }
        take(planner.restyle(plan, rows: rows, id: o.id, art: arts[(now + 1) % arts.count]))
    }

    public func paint(_ color: String) {
        guard let plan, let o = pickedPiece else { return }
        take(planner.restyle(plan, rows: rows, id: o.id, color: color))
    }

    public func remove() {
        guard let plan, let o = pickedPiece else { return }
        let name = planner.choices.kind(o.kind)?.name ?? "It"
        take(planner.remove(plan, id: o.id), "\(name) removed. Undo brings it back.")
    }

    // MARK: In words

    /// Returns true when the room changed.
    @discardableResult
    public func ask(_ words: String) async -> Bool {
        let words = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, !isAsking, let asked = plan, let body = try? JSONEncoder().encode(asked) else { return false }
        question += 1
        let mine = question
        isAsking = true
        askFailure = nil
        note = ""
        defer { if mine == question { isAsking = false } }
        do {
            let answer = try JSONDecoder().decode(DescribedRoom.self, from: try await client.office(.redecorate(words: words, plan: body)))
            // What the owner did meanwhile stays: the change is made to the room as it is now.
            guard mine == question, let now = plan else { return false }
            guard answer.change != .null, let change = try? JSONEncoder().encode(answer.change) else {
                note = answer.note.isEmpty ? "Nothing to change." : answer.note
                return false
            }
            let made = planner.apply(change, to: now, rows: rows)
            let full = made.missing.compactMap { planner.choices.kind($0)?.name.lowercased() }
            var said = answer.note.isEmpty ? (made.plan == now ? "Nothing to change." : "Done.") : answer.note
            if !full.isEmpty { said += " No free place for: \(full.joined(separator: ", "))." }
            self.change(made.plan, said)
            return made.plan != now
        } catch {
            if mine == question { askFailure = "That did not work. " + error.localizedDescription }
            return false
        }
    }

    // MARK: Saving

    /// One save at a time, in order, so the last room is the one that stays.
    func saveNow() {
        resting?.cancel()
        guard unsaved, let plan else { return }
        unsaved = false
        saving += 1
        let body = planner.brief(plan), previous = lastSave
        lastSave = Task { [weak self, client] in
            await previous?.value
            do {
                _ = try await client.office(.arrange(plan: body))
                self?.saveFailure = nil
            } catch {
                // The next change, closing the panel, or Try again on the page saves it.
                self?.unsaved = true
                self?.saveFailure = "Your office was not saved. " + error.localizedDescription
            }
            self?.saving -= 1
        }
    }

    /// Tests: waits until everything is saved.
    func settle() async {
        saveNow()
        await lastSave?.value
    }
}
