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
        "ok", "yes", "continue", "proceed", "done", "finish", "allow", "apply", "quit", "log out", "call", "dial", "merge", "run",
        "join", "donate", "book now", "reserve", "restore", "restart", "shut down", "unfriend", "unfollow",
        // The same for apps in German, French, Spanish, Italian, Portuguese and Dutch.
        "senden", "absenden", "abschicken", "löschen", "entfernen", "verwerfen", "ersetzen", "leeren", "verschieben", "kaufen",
        "bezahlen", "bestellen", "bestätigen", "überweisen", "veröffentlichen", "teilen", "akzeptieren", "zustimmen", "installieren",
        "ja", "weiter", "fertig", "erlauben", "beenden", "abmelden",
        "envoyer", "supprimer", "effacer", "vider", "remplacer", "déplacer", "acheter", "payer", "commander", "confirmer", "valider",
        "publier", "partager", "accepter", "installer", "oui", "continuer", "terminer", "autoriser", "quitter", "déconnexion",
        "enviar", "eliminar", "borrar", "vaciar", "reemplazar", "mover", "comprar", "pagar", "pedir", "confirmar", "publicar",
        "compartir", "aceptar", "instalar", "transferir", "sí", "continuar", "permitir", "salir", "cerrar sesión",
        "invia", "elimina", "cancella", "svuota", "sostituisci", "sposta", "acquista", "compra", "paga", "ordina", "conferma",
        "pubblica", "condividi", "accetta", "installa", "sì", "continua", "consenti", "esci",
        "excluir", "apagar", "esvaziar", "substituir", "encomendar", "partilhar", "compartilhar", "aceitar", "sim", "sair",
        "verzenden", "versturen", "verwijderen", "wissen", "vervangen", "verplaatsen", "kopen", "betalen", "bevestigen", "publiceren",
        "delen", "accepteren", "installeren", "doorgaan", "toestaan", "afmelden",
    ]

    /// The only buttons in a sheet or dialog that go ahead without a card.
    public static let safeDialogButtons: Set<String> = ["cancel", "close", "back", "not now", "later", "don't allow", "help", "show details", "hide details",
                                                        "learn more", "abbrechen", "annuler", "cancelar", "annulla", "annuleren"]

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

    /// Whether the text has a letter outside the Latin script. The word lists can't read those.
    static func isUnreadable(_ text: String) -> Bool {
        text.unicodeScalars.contains { $0.value > 0x24F && $0.properties.isAlphabetic && !(0x1E00...0x1EFF).contains($0.value) }
    }

    /// The element's class. `extraWords` are the owner's own irreversible words (CQ8).
    public static func classify(_ e: ElementInfo, extraWords: [String] = []) -> ElementClass {
        if isSecure(e) { return .secureField }
        if e.inFilePanel {
            // Everything in an open or save panel but its Cancel button.
            return e.role == "AXButton" && spaced(e.names) == " cancel " ? .plain : .irreversible
        }
        if e.role == "AXLink" { return .irreversible }
        if textRoles.contains(e.role) { return .textInput }
        let isControl = pressableRoles.contains(e.role)
        // Web and custom views put a press on groups, images and text, so the action counts as much as the role.
        guard isControl || e.actions.contains(AXAction.press.rawValue) else { return .plain }
        // A disclosure triangle only shows or hides rows, and it never has a label.
        if e.role == "AXDisclosureTriangle" { return .plain }
        // Pressable text says what it does in its value. A checkbox's value is only its state.
        let names = isControl || !e.names.isEmpty ? e.names : e.value
        if names.trimmingCharacters(in: .whitespaces).isEmpty { return .irreversible }
        // The buttons of a sheet or dialog answer a question the label alone doesn't show.
        if e.inDialog, e.role == "AXButton" || !isControl {
            let label = [e.label, e.description, names].first { !$0.isEmpty } ?? ""
            let safe = safeDialogButtons.contains(spaced(label).trimmingCharacters(in: .whitespaces)) && !contains(names, anyOf: extraWords)
            return safe ? .plain : .irreversible
        }
        return contains(names, anyOf: irreversiblePhrases + extraWords) || isUnreadable(names) ? .irreversible : .plain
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
