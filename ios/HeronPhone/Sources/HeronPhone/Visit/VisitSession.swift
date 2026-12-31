import Foundation

/// One selection of a computer, even when it replaces a pairing with the same id.
@MainActor
final class VisitSession {
    enum Issue: Hashable { case readLooks, readVisit, wear(String), save, travel, finish, feed }

    let id = UUID()
    var looksRequest = 0
    var visitRequest = 0
    var issues: [Issue: String] = [:]
    var needsRefresh = false
    private var tail: Task<Bool, Never>?
    private var pending = 0
    var isWriting: Bool { pending > 0 }

    func write(_ operation: @escaping @MainActor () async -> Bool) async -> Bool {
        pending += 1
        let task = Task { [tail] in
            _ = await tail?.value
            return await operation()
        }
        tail = task
        let saved = await task.value
        pending -= 1
        if pending == 0 { tail = nil }
        return saved
    }
}

struct VisitDraft<Value: Equatable> {
    let selection: UUID
    let original: Value
    let choice: Value

    func preview(on selection: UUID, saved: Value) -> Value? {
        self.selection == selection && original == saved ? choice : nil
    }
}

/// The place that the Travel panel shows. It goes with the panel, unless the owner chose to stay there.
struct TravelTrial {
    private(set) var draft: VisitDraft<VisitPlace>?
    private var stays = false

    mutating func show(_ next: VisitDraft<VisitPlace>) { (draft, stays) = (next, false) }
    mutating func stay(_ next: VisitDraft<VisitPlace>) { (draft, stays) = (next, true) }
    mutating func panelClosed() { if !stays { draft = nil } }
    /// The computer answered. A place that was tried since then stays.
    mutating func answered() { if stays { self = TravelTrial() } }
}

struct VisitRetry: Codable, Equatable {
    var travel: VisitPlace?
    var outfit: StageWardrobe? {
        didSet { if outfit == nil { outfitBase = nil } }
    }
    var outfitBase: StageWardrobe?
    var finish: PBRFinish? {
        didSet { if finish == nil { finishBase = nil } }
    }
    private(set) var finishBase: PBRFinish?
    /// Some computers can keep Travel but have no feed route. A treat is never retried.
    var careIsLocal = false

    mutating func keepOutfit(_ next: StageWardrobe, from original: StageWardrobe) {
        outfit = next
        outfitBase = original
    }

    func base(for next: StageWardrobe, from shown: StageWardrobe) -> StageWardrobe {
        guard let outfit, next.look == outfit.look || shown.look == outfit.look else { return shown }
        return outfitBase ?? outfit
    }

    func expectedFinish(for next: PBRFinish, from shown: PBRFinish) -> PBRFinish? {
        guard let finish, next == finish || shown == finish else { return shown }
        return finishBase
    }

    mutating func keepFinish(_ next: PBRFinish, from shown: PBRFinish) {
        finishBase = expectedFinish(for: next, from: shown)
        finish = next
    }

    func wardrobe(over current: StageWardrobe) -> StageWardrobe? {
        guard outfit != nil || finish != nil else { return nil }
        return StageWardrobe(look: outfit?.look ?? current.look, finish: finish ?? current.finish)
    }

    static func key(_ id: String) -> String { "visit-retry-\(id)" }

    static func load(_ id: String, settings: UserDefaults) -> Self {
        guard let data = settings.data(forKey: key(id)) else { return Self() }
        return (try? JSONDecoder().decode(Self.self, from: data)) ?? Self()
    }

    func save(_ id: String, settings: UserDefaults) {
        if self == Self() { settings.removeObject(forKey: Self.key(id)) }
        else { settings.set(try? JSONEncoder().encode(self), forKey: Self.key(id)) }
    }
}

extension LinkError {
    var isOffline: Bool {
        switch self {
        case .unreachable, .anotherComputer, .relayFull: true
        default: false
        }
    }
}
