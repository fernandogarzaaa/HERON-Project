import Foundation

public enum CreatorSave: Equatable, Sendable {
    case saved(AgentLook)
    case changed(AgentLook)
    case failed(String)

    public func checked(against latest: AgentLook?) -> Self {
        if case .failed = self { return self }
        guard let latest else { return .failed("This character is no longer available.") }
        return self == .saved(latest) ? self : .changed(latest)
    }
}

public struct CreatorHat: Sendable {
    public let id: String
    public let requirement: String?

    public init(_ id: String, requirement: String? = nil) {
        self.id = id
        self.requirement = requirement
    }
}

enum CreatorPart: String, CaseIterable {
    case body = "Character", build = "Build", color = "Colour", outfit = "Outfit colour"
    case skin = "Skin", hair = "Hair", face = "Face", wear = "Wear"
    case hat = "Hat", glasses = "Glasses", mark = "Chest badge", desk = "Desk"

    /// Whether each choice shows a small picture of the character with it. Colours have swatches, and a build, a
    /// badge and a desk can't be seen in a picture of head and shoulders.
    var showsPictures: Bool { [.body, .hair, .face, .wear, .hat, .glasses].contains(self) }

    /// The look with this one choice made.
    func trying(_ value: String, on look: AgentLook) -> AgentLook {
        var next = look
        next[keyPath: field] = value
        return next
    }

    var field: WritableKeyPath<AgentLook, String> {
        switch self {
        case .body: \.body
        case .build: \.build
        case .color: \.color
        case .outfit: \.outfit
        case .skin: \.skin
        case .hair: \.hair
        case .face: \.face
        case .wear: \.wear
        case .hat: \.hat
        case .glasses: \.glasses
        case .mark: \.mark
        case .desk: \.desk
        }
    }

    func choices(_ hats: [CreatorHat]) -> [String] {
        switch self {
        case .body: AgentLook.bodies
        case .build: AgentLook.builds
        case .color, .outfit: AgentLook.colors + ["#c8473b", "#f2e13c", "#8a5f43", "#f7f5f0"]
        case .skin: AgentLook.skins
        case .hair: AgentLook.hairs
        case .face: AgentLook.faces
        case .wear: AgentLook.wears
        case .hat: hats.map(\.id)
        case .glasses: AgentLook.glassesKinds
        case .mark: AgentLook.marks
        case .desk: AgentLook.desks
        }
    }

    func previewAngle(for look: AgentLook) -> Double {
        (self == .wear || self == .outfit) && ["cape", "backpack"].contains(look.wear) ? 145 : 15
    }

    static func available(_ look: AgentLook) -> [Self] {
        allCases.filter { look.body == "person" || ($0 != .skin && $0 != .hair) }
    }
}

/// What became of a described look.
enum CreatorAnswer { case used, late, unsupported, locked }

struct CreatorDraft {
    private(set) var saved: AgentLook
    private(set) var look: AgentLook
    private(set) var conflict = false
    private(set) var restoreTarget: AgentLook?
    private(set) var question: UUID?
    private struct PendingSave {
        var latest: AgentLook?
    }
    private var pending: PendingSave?

    init(_ initial: AgentLook) { saved = initial; look = initial }

    var dirty: Bool { look != saved }
    var saving: Bool { pending != nil }
    var confirmingRestore: Bool {
        get { restoreTarget != nil }
        set { restoreTarget = newValue ? saved : nil }
    }

    mutating func beginSave() { pending = PendingSave() }

    mutating func finishSave(_ reply: CreatorSave) -> CreatorSave {
        let latest = pending?.latest
        pending = nil
        var result = reply
        if case .saved = reply, let latest { result = reply.checked(against: latest) }
        switch result {
        case .saved(let actual):
            self = CreatorDraft(actual)
        case .changed(let current):
            receive(current)
            conflict = dirty
        case .failed:
            if let latest { receive(latest) }
        }
        return result
    }

    mutating func edit(_ next: AgentLook) {
        question = nil
        look = next
        if !dirty { conflict = false }
    }

    mutating func receive(_ incoming: AgentLook) {
        if saving {
            pending?.latest = incoming
            return
        }
        guard incoming != saved else { return }
        restoreTarget = nil
        let keep = dirty && incoming != look
        saved = incoming
        conflict = keep
        question = nil
        if !keep { look = incoming }
    }

    mutating func resolve(keepDraft: Bool) {
        conflict = false
        edit(keepDraft ? look : saved)
    }

    mutating func ask() -> UUID {
        let token = UUID()
        question = token
        return token
    }

    mutating func cancel() { question = nil }

    mutating func accept(_ token: UUID, _ answer: AgentLook?, hats: [CreatorHat]) -> CreatorAnswer {
        guard question == token else { return .late }
        question = nil
        guard let answer, answer.isCreatorLook else { return .unsupported }
        guard answer.hat == look.hat || hats.contains(where: { $0.id == answer.hat && $0.requirement == nil }) else { return .locked }
        edit(answer)
        return .used
    }
}

extension AgentLook {
    var isCreatorLook: Bool {
        Self.bodies.contains(body) && Self.builds.contains(build)
            && (Self.colors.contains(color) || Self.hex(color) != nil)
            && (Self.colors.contains(outfit) || Self.hex(outfit) != nil)
            && Self.skins.contains(skin) && Self.hairs.contains(hair)
            && Self.faces.contains(face) && Self.wears.contains(wear)
            && Self.hats.contains(hat) && Self.glassesKinds.contains(glasses)
            && Self.marks.contains(mark) && Self.desks.contains(desk)
    }

    public var creatorColours: AgentLook {
        var next = self
        next.color = Self.creatorColour(color)
        next.outfit = Self.creatorColour(outfit)
        return next
    }

    static func creatorColour(_ value: String) -> String {
        guard let hex = hex(value) else { return value }
        let r = Double(hex >> 16) / 255, g = Double((hex >> 8) & 255) / 255, b = Double(hex & 255) / 255
        let high = max(r, g, b), spread = high - min(r, g, b)
        guard high > 0.45, spread > 0 else { return value.lowercased() }
        let strength = spread / high
        var hue: Double
        if high == r {
            hue = (g - b) / spread
            if hue < 0 { hue += 6 }
        } else if high == g {
            hue = (b - r) / spread + 2
        } else {
            hue = (r - g) / spread + 4
        }
        hue *= 60
        if strength > 0.45 && (36..<51).contains(hue) { hue = 53 }
        else if strength > 0.22 && (246..<292).contains(hue) { hue = 304 }
        else { return value.lowercased() }
        func channel(_ n: Double) -> Int {
            let k = (n + hue / 60).truncatingRemainder(dividingBy: 6)
            return Int(((high - high * strength * max(0, min(1, k, 4 - k))) * 255).rounded())
        }
        return String(format: "#%02x%02x%02x", channel(5), channel(3), channel(1))
    }
}

public enum CreatorReceipt {
    public static func read(_ data: Data, agent: String, requested: AgentLook?) throws -> AgentLook {
        struct Row: Decodable {
            let id: String
            let look: [String: String]
        }
        let row = try JSONDecoder().decode(Row.self, from: data)
        let fields = ["body", "build", "color", "outfit", "skin", "hair", "face", "wear", "hat", "glasses", "mark", "desk"]
        guard row.id == agent, fields.allSatisfy({ row.look[$0] != nil }) else { throw CocoaError(.coderReadCorrupt) }
        let actual = try JSONDecoder().decode(AgentLook.self, from: JSONEncoder().encode(row.look))
        guard actual.isCreatorLook, requested == nil || requested == actual else { throw CocoaError(.coderReadCorrupt) }
        return actual
    }
}
