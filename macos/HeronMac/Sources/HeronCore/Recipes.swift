import Foundation

/// Where a recipe comes from: one of the examples that ship with Heron, or text the owner pasted or opened.
public enum RecipeSource: Sendable, Equatable {
    case bundled(String)
    case text(String)

    var body: [String: Any] {
        switch self {
        case .bundled(let id): ["bundled": id]
        case .text(let text): ["text": text]
        }
    }
}

public struct RecipePlaceholder: Sendable, Equatable, Identifiable, Decodable {
    public var name: String
    public var label: String
    public var example: String?
    public var id: String { name }

    public init(name: String, label: String, example: String? = nil) {
        self.name = name
        self.label = label
        self.example = example
    }
}

/// One bundled example from `GET /api/recipes`.
public struct RecipeSummary: Sendable, Equatable, Identifiable, Decodable {
    public var id: String
    public var name: String
    public var description: String
    public var when: String
    public var placeholders: [RecipePlaceholder]

    public init(id: String, name: String, description: String, when: String, placeholders: [RecipePlaceholder]) {
        self.id = id
        self.name = name
        self.description = description
        self.when = when
        self.placeholders = placeholders
    }
}

/// One permission a recipe needs, as the core classified the call. `waits`: run unattended with nothing granted
/// (as an imported recipe is), the step waits for the owner.
public struct RecipeNeed: Sendable, Equatable, Decodable, Identifiable {
    public var step: String
    public var tool: String
    public var effect: String
    public var sentence: String
    public var waits: Bool
    /// An agent step: each action is checked when it runs, so the preview cannot say it is quiet.
    public var perCall: Bool
    public var id: String { step }

    /// The tag the recipe sheet shows beside an agent step.
    public static let perCallTag = "checked each time"

    public init(step: String, tool: String, effect: String, sentence: String, waits: Bool, perCall: Bool = false) {
        self.step = step
        self.tool = tool
        self.effect = effect
        self.sentence = sentence
        self.waits = waits
        self.perCall = perCall
    }
}

/// `POST /api/recipes/preview`.
public struct RecipePreview: Sendable, Equatable, Decodable {
    public var name: String
    public var description: String
    public var when: String
    public var placeholders: [RecipePlaceholder]
    public var missing: [String]
    public var outline: String?
    public var usesModel: Bool?
    public var needs: [RecipeNeed]?
    public var error: String?

    public init(name: String, description: String, when: String, placeholders: [RecipePlaceholder], missing: [String],
                outline: String? = nil, usesModel: Bool? = nil, needs: [RecipeNeed]? = nil, error: String? = nil) {
        self.name = name
        self.description = description
        self.when = when
        self.placeholders = placeholders
        self.missing = missing
        self.outline = outline
        self.usesModel = usesModel
        self.needs = needs
        self.error = error
    }
}

public struct RecipeDryRunStep: Sendable, Equatable, Decodable {
    public var id: String
    public var what: String
    public var status: String
    public var output: String

    public init(id: String, what: String, status: String, output: String) {
        self.id = id
        self.what = what
        self.status = status
        self.output = output
    }
}

/// `POST /api/recipes/dry-run`. `check` names exactly the filled recipe that ran; import needs it.
public struct RecipeDryRun: Sendable, Equatable, Decodable {
    public var status: String
    public var steps: [RecipeDryRunStep]
    public var error: String?
    public var check: String

    public init(status: String, steps: [RecipeDryRunStep], error: String? = nil, check: String) {
        self.status = status
        self.steps = steps
        self.error = error
        self.check = check
    }
}
