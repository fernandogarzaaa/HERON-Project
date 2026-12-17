import Foundation

/// The wire contract with the core (heron-computer-use.md §2.1, and `src/computer/bridge.rs`).
/// Decoded here, not in `CoreEvent`/`Wire`, so the driver keeps its own small decoder.
public enum ComputerWire {}

/// The error codes the driver answers with.
public enum DriverError: String, Sendable, Equatable, Codable {
    case noPermit = "no_permit"
    case appNotInPermit = "app_not_in_permit"
    case appDenied = "app_denied"
    case typingNotAllowed = "typing_not_allowed"
    case secureField = "secure_field"
    case secureInputOn = "secure_input_on"
    case cardNumber = "card_number"
    case staleElement = "stale_element"
    case targetMoved = "target_moved"
    case keyNotAllowed = "key_not_allowed"
    case declined
    case ownerStopped = "owner_stopped"
    case limit
    case sheetCancelled = "sheet_cancelled"
    case busy
    case appDisconnected = "app_disconnected"
    case actionFailed = "action_failed"
    case windowOutsideDisplay = "window_outside_display"
}

/// A permit, as the app approved it.
public struct DrivingPermit: Sendable, Equatable, Codable {
    public var id: String
    public var goal: String
    public var apps: [String]
    public var allowTyping: Bool
    public var maxSteps: Int
    /// Unix seconds.
    public var expiresAt: Int

    public init(id: String, goal: String, apps: [String], allowTyping: Bool, maxSteps: Int, expiresAt: Int) {
        self.id = id
        self.goal = goal
        self.apps = apps
        self.allowTyping = allowTyping
        self.maxSteps = maxSteps
        self.expiresAt = expiresAt
    }

    enum CodingKeys: String, CodingKey {
        case id, goal, apps, allowTyping = "allow_typing", maxSteps = "max_steps", expiresAt = "expires_at"
    }
}

/// What the model asked the driver to do.
public enum DriverAction: Sendable, Equatable {
    case start(goal: String, apps: [String], allowTyping: Bool, maxSteps: Int, minutes: Int, tainted: Bool)
    case observe(app: String?)
    case act(DriverAct)
    case openApp(String)
    case stop(summary: String)
}

public struct DriverAct: Sendable, Equatable {
    public enum Kind: String, Sendable, Equatable { case click, rightClick = "right_click", type, key, scroll }
    public var kind: Kind
    public var element: Int?
    public var x: Double?
    public var y: Double?
    public var text: String?
    public var keys: String?
    public var direction: ScrollDirection?
    public var amount: Int?

    public init(kind: Kind, element: Int? = nil, x: Double? = nil, y: Double? = nil, text: String? = nil, keys: String? = nil,
                direction: ScrollDirection? = nil, amount: Int? = nil) {
        self.kind = kind
        self.element = element
        self.x = x
        self.y = y
        self.text = text
        self.keys = keys
        self.direction = direction
        self.amount = amount
    }
}

/// One `computer_request` event.
public struct DriverRequest: Sendable, Equatable {
    public var id: String
    public var permit: String?
    public var sessionID: String
    public var runID: String
    public var action: DriverAction

    public init(id: String, permit: String?, sessionID: String = "", runID: String = "", action: DriverAction) {
        self.id = id
        self.permit = permit
        self.sessionID = sessionID
        self.runID = runID
        self.action = action
    }
}

/// The driver's answer, posted to `/api/computer/result`.
public struct DriverAnswer: Sendable, Equatable {
    public var id: String
    public var ok: Bool
    public var permit: DrivingPermit?
    public var observation: ElementTree?
    public var error: DriverError?

    public init(id: String, ok: Bool, permit: DrivingPermit? = nil, observation: ElementTree? = nil, error: DriverError? = nil) {
        self.id = id
        self.ok = ok
        self.permit = permit
        self.observation = observation
        self.error = error
    }

    public static func refused(_ id: String, _ error: DriverError, observation: ElementTree? = nil) -> DriverAnswer {
        DriverAnswer(id: id, ok: false, observation: observation, error: error)
    }
}

/// What the driver listens for on its event subscription.
public enum DriverEvent: Sendable, Equatable {
    case request(DriverRequest)
    case permitEnded(permit: String, reason: String)
    case runEnded(runID: String)
}

extension ComputerWire {
    /// Decodes one SSE `data:` payload. Anything else on the bus is `nil`.
    public static func event(_ data: Data) -> DriverEvent? {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let type = obj["type"] as? String else { return nil }
        switch type {
        case "computer_request":
            guard let id = obj["id"] as? String, let action = obj["action"] as? [String: Any], let parsed = Self.action(action) else { return nil }
            return .request(DriverRequest(id: id, permit: obj["permit"] as? String, sessionID: obj["session_id"] as? String ?? "",
                                          runID: obj["run_id"] as? String ?? "", action: parsed))
        case "permit_ended":
            guard let permit = obj["permit"] as? String else { return nil }
            return .permitEnded(permit: permit, reason: obj["reason"] as? String ?? "")
        case "run_end":
            return .runEnded(runID: obj["run_id"] as? String ?? "")
        default:
            return nil
        }
    }

    static func int(_ v: Any?) -> Int? {
        if let i = v as? Int { return i }
        if let d = v as? Double { return Int(d) }
        return nil
    }

    static func action(_ a: [String: Any]) -> DriverAction? {
        switch a["kind"] as? String {
        case "start":
            return .start(goal: a["goal"] as? String ?? "", apps: a["apps"] as? [String] ?? [], allowTyping: a["allow_typing"] as? Bool ?? false,
                          maxSteps: int(a["max_steps"]) ?? 60, minutes: int(a["minutes"]) ?? 20, tainted: a["tainted"] as? Bool ?? true)
        case "observe":
            return .observe(app: a["app"] as? String)
        case "open_app":
            guard let app = a["app"] as? String else { return nil }
            return .openApp(app)
        case "stop":
            return .stop(summary: a["summary"] as? String ?? "")
        case "act":
            guard let kind = (a["act"] as? String).flatMap(DriverAct.Kind.init(rawValue:)) else { return nil }
            return .act(DriverAct(kind: kind, element: int(a["element"]), x: a["x"] as? Double, y: a["y"] as? Double, text: a["text"] as? String,
                                  keys: a["keys"] as? String, direction: (a["direction"] as? String).flatMap(ScrollDirection.init(rawValue:)),
                                  amount: int(a["amount"])))
        default:
            return nil
        }
    }

    /// The answer's JSON body.
    public static func body(_ answer: DriverAnswer) -> Data {
        var obj: [String: Any] = ["id": answer.id, "ok": answer.ok]
        let encoder = JSONEncoder()
        if let permit = answer.permit, let data = try? encoder.encode(permit), let json = try? JSONSerialization.jsonObject(with: data) {
            obj["permit"] = json
        }
        if let o = answer.observation {
            obj["observation"] = observationJSON(o)
        }
        if let error = answer.error { obj["error"] = error.rawValue }
        return (try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])) ?? Data()
    }

    /// The observation as the core reads it (`Observation` in bridge.rs): the class is the
    /// driver's, and a secure field's value is never included.
    public static func observationJSON(_ o: ElementTree, extraWords: [String] = []) -> [String: Any] {
        let elements: [[String: Any]] = o.elements.map { e in
            let cls = Classifier.classify(e, extraWords: extraWords)
            var value = cls == .secureField ? "" : e.value
            if Classifier.containsCardNumber(value) { value = "[card number hidden]" }
            return ["n": e.n, "role": e.role, "subrole": e.subrole, "label": e.label, "value": value, "class": cls.rawValue,
                    "frame": [e.frame.minX, e.frame.minY, e.frame.width, e.frame.height]]
        }
        return ["app": o.app, "bundle_id": o.bundleID, "window": o.window, "window_count": o.windowCount, "elements": elements]
    }
}
