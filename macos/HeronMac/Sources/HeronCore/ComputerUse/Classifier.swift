import Foundation

/// What an element is to the driver (heron-computer-use.md §4.3).
public enum ElementClass: String, Sendable, Equatable, Codable {
    case plain
    case textInput = "text_input"
    case secureField = "secure_field"
    case irreversible
}

/// The classes, the word lists and the card-number shape. Pure, so every rule is tested on fixtures.
public enum Classifier {
    public static let securePhrases = ["password", "passcode", "pin", "cvv", "cvc", "card number", "security code", "iban",
                                       "routing number", "one-time code"]

    public static let irreversiblePhrases = [
        "send", "delete", "remove", "erase", "trash", "empty", "clear", "discard", "replace", "overwrite", "revert", "reset",
        "archive", "move", "forward", "export", "upload", "invite", "leave", "block", "approve", "decline", "buy", "purchase",
        "pay", "order", "checkout", "confirm", "submit", "transfer", "publish", "post", "share", "unshare", "sign", "accept",
        "agree", "subscribe", "unsubscribe", "install", "uninstall", "format", "don't save",
    ]

    public static let pressableRoles: Set<String> = ["AXButton", "AXMenuItem", "AXMenuButton", "AXPopUpButton", "AXCheckBox",
                                                    "AXRadioButton", "AXRow"]
    public static let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]

    /// Lower-cased, words separated by single spaces, padded with a space at each end.
    static func spaced(_ text: String) -> String {
        var out = " "
        for ch in text.lowercased() {
            if ch.isLetter || ch.isNumber || ch == "'" || ch == "\u{2019}" {
                out.append(ch == "\u{2019}" ? "'" : ch)
            } else if !out.hasSuffix(" ") {
                out.append(" ")
            }
        }
        if !out.hasSuffix(" ") { out.append(" ") }
        return out
    }

    /// Whether any phrase appears in `text` as a whole word or phrase, ignoring case.
    public static func contains(_ text: String, anyOf phrases: [String]) -> Bool {
        let hay = spaced(text)
        return phrases.contains { hay.contains(spaced($0)) }
    }

    public static func isSecure(_ e: ElementInfo) -> Bool {
        if e.subrole == "AXSecureTextField" { return true }
        let isText = textRoles.contains(e.role) || e.role == "AXTextField"
        return isText && contains(e.names, anyOf: securePhrases)
    }

    /// The element's class. `extraWords` are the owner's own irreversible words (CQ8).
    public static func classify(_ e: ElementInfo, extraWords: [String] = []) -> ElementClass {
        if isSecure(e) { return .secureField }
        if e.inFilePanel {
            // Everything in an open or save panel but its Cancel button.
            return e.role == "AXButton" && spaced(e.names) == " cancel " ? .plain : .irreversible
        }
        if e.role == "AXLink" { return .irreversible }
        if pressableRoles.contains(e.role) {
            if e.names.trimmingCharacters(in: .whitespaces).isEmpty { return .irreversible }
            if contains(e.names, anyOf: irreversiblePhrases + extraWords) { return .irreversible }
            return .plain
        }
        if textRoles.contains(e.role) { return .textInput }
        return .plain
    }

    /// Services menu items can run the owner's shell-script Quick Actions: refused, not carded.
    public static func isRefused(_ e: ElementInfo) -> Bool { e.inServicesMenu }

    /// 13 to 19 digits, spaces or dashes allowed, passing the Luhn check.
    public static func isCardNumber(_ text: String) -> Bool {
        let digits = text.compactMap { $0.wholeNumberValue }
        guard (13...19).contains(digits.count) else { return false }
        // Anything but digits, spaces and dashes means it isn't a bare card number.
        let allowed = CharacterSet(charactersIn: "0123456789 -")
        guard text.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return false }
        var sum = 0
        for (i, d) in digits.reversed().enumerated() {
            var v = d
            if i % 2 == 1 {
                v *= 2
                if v > 9 { v -= 9 }
            }
            sum += v
        }
        return sum % 10 == 0
    }

    /// Whether `text` contains a card number anywhere (for masking observations).
    public static func containsCardNumber(_ text: String) -> Bool {
        let runs = text.split(whereSeparator: { !($0.isNumber || $0 == " " || $0 == "-") })
        return runs.contains { isCardNumber(String($0)) }
    }
}
