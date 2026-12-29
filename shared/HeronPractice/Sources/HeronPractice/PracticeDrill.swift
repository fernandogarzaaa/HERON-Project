import Foundation
#if canImport(FoundationModels) && (os(iOS) || os(macOS))
import FoundationModels
#endif

struct PracticeDrill: Sendable {
    enum Topic: Sendable { case interview, pitch }
    enum Language: CaseIterable, Sendable {
        case english, spanish, other
        var name: String {
            switch self {
            case .english: "English"
            case .spanish: "Español"
            case .other: "Other language"
            }
        }

        func text(_ english: String, _ spanish: String) -> String {
            self == .spanish ? spanish : english
        }
    }

    struct Question: Sendable {
        let text: String
        let example: String
    }

    struct Entry: Identifiable, Sendable {
        let id: Int
        let prompt: String
        let answer: String
    }

    struct Check: Identifiable, Sendable {
        let id: Int
        let title: String
        let tip: String
        let evidence: String?
        let turn: Int?
    }

    let topic: Topic
    let language: Language
    var feedback: Language
    let questions: [Question]
    private(set) var entries: [Entry] = []
    private(set) var alternate: String?

    init(topic: Topic, language: Language, feedback: Language) {
        self.topic = topic
        self.language = language
        self.feedback = feedback
        questions = Self.script(topic, language)
    }

    var isComplete: Bool { entries.count == questions.count }
    var prompt: String? {
        guard !isComplete else { return nil }
        return alternate ?? questions[entries.count].text
    }

    mutating func useAlternate(_ suggested: String, step: Int) -> Bool {
        let words = suggested.trimmingCharacters(in: .whitespacesAndNewlines)
        guard language != .other, !isComplete, step == entries.count, words != prompt,
              words.count <= 240, words.count >= 10, words.hasSuffix("?"),
              !words.contains(where: \.isNewline), words.filter({ $0 == "?" }).count == 1 else { return false }
        alternate = words
        return true
    }

    mutating func restoreQuestion() { alternate = nil }

    mutating func answer(_ words: String) -> Bool {
        let text = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let prompt, !text.isEmpty, text.unicodeScalars.count <= 6_000 else { return false }
        entries.append(Entry(id: entries.count, prompt: prompt, answer: text))
        alternate = nil
        return true
    }

    private static func script(_ topic: Topic, _ language: Language) -> [Question] {
        switch (topic, language) {
        case (.interview, .spanish):
            return [
                Question(text: "Cuéntame de un problema que tuviste que resolver en el trabajo.",
                         example: "En mi último empleo, dos sucursales anotaban los pedidos de manera distinta."),
                Question(text: "¿Qué hiciste tú para resolverlo?",
                         example: "Diseñé un formato común y lo probé con los dos equipos."),
                Question(text: "¿Cómo supiste que funcionó?",
                         example: "Reducimos los errores de 12 a 3 por semana.")
            ]
        case (.interview, _):
            return [
                Question(text: "Tell me about a time you had to fix a problem at work.",
                         example: "In my last role, a change in shift patterns left our evening team short."),
                Question(text: "What part of the solution did you own?",
                         example: "I designed a shift swap process and tested it with our night team."),
                Question(text: "How did you know it worked?",
                         example: "We cut uncovered shifts from 12 to 3 per week.")
            ]
        case (.pitch, .spanish):
            return [
                Question(text: "¿Qué problema de mi equipo quieres resolver?",
                         example: "Su equipo dedica dos días al mes a corregir facturas duplicadas. Ese retraso afecta a los proveedores."),
                Question(text: "¿Qué propones y qué resultados puedo esperar?",
                         example: "Nuestra herramienta detecta duplicados antes del pago. En la prueba ahorramos 6 horas."),
                Question(text: "¿Qué necesitas de mí para empezar?",
                         example: "¿Le parece si empezamos con el equipo de compras el lunes?")
            ]
        case (.pitch, _):
            return [
                Question(text: "What problem would this solve for my team?",
                         example: "Your hiring team loses good candidates when scheduling delays stretch into a second week."),
                Question(text: "What are you offering, and what changed in your pilot?",
                         example: "Our tool finds shared openings. A small pilot saved 6 hours every week."),
                Question(text: "What would you like me to do next?",
                         example: "Could we try this with your recruiting team on Monday?")
            ]
        }
    }

    var checks: [Check]? {
        guard isComplete, language != .other, feedback != .other else { return nil }
        let goals = Self.goals(topic)
        let results = goals.enumerated().map { index, goal -> Check in
            let pattern = language.text(goal.english, goal.spanish)
            let row = entries.first {
                $0.answer.range(of: #"\b(?:\#(pattern))\b"#, options: [.regularExpression, .caseInsensitive]) != nil
            }
            return Check(id: index, title: feedback.text(goal.title, goal.titulo),
                         tip: feedback.text(goal.tip, goal.consejo), evidence: row?.answer, turn: row?.id)
        }
        return results.dropLast().contains { $0.evidence != nil } ? results : nil
    }

    private struct Goal {
        let title, titulo, tip, consejo, english, spanish: String
    }

    private static func goals(_ topic: Topic) -> [Goal] {
        let quantity = Goal(
            title: "Use a number", titulo: "Da una cifra",
            tip: "Try a count, duration or cost.", consejo: "Incluye una cantidad, un plazo o un costo.",
            english: "[0-9]+|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|thirteen|fourteen|fifteen|" +
                "sixteen|seventeen|eighteen|nineteen|twenty|thirty|forty|fifty|sixty|seventy|eighty|ninety|hundred|thousand",
            spanish: "[0-9]+|dos|tres|cuatro|cinco|seis|siete|ocho|nueve|diez|once|doce|trece|catorce|quince|" +
                "diecis[eé]is|diecisiete|dieciocho|diecinueve|veinte|veinti(?:ún|un[oa]?|d[oó]s|tr[eé]s|cuatro|cinco|s[eé]is|siete|ocho|nueve)|" +
                "treinta|cuarenta|cincuenta|sesenta|setenta|ochenta|noventa|cien(?:to)?|mil")
        switch topic {
        case .interview:
            return [
                Goal(title: "Give an example", titulo: "Describe una situación",
                     tip: "Name a time or a role.", consejo: "Cuenta dónde o cuándo ocurrió.",
                     english: "for example|one time|in my (last|previous) (job|role)|when I (worked|started|joined)",
                     spanish: "por ejemplo|una vez|en mi (último|anterior) (empleo|trabajo|puesto)|cuando (trabajaba|empecé|entré)"),
                Goal(title: "Name your role", titulo: "Explica tu papel",
                     tip: "Say what you did yourself.", consejo: "Explica qué hiciste tú.",
                     english: "I (led|built|planned|managed|designed|delivered|tested|taught|ran|created|changed|helped)|my role was",
                     spanish: "lideré|construí|planifiqué|gestioné|diseñé|entregué|probé|enseñé|organicé|creé|cambié|ayudé|mi papel fue"),
                Goal(title: "Describe a result", titulo: "Muestra el resultado",
                     tip: "What improved as a result?", consejo: "¿Qué mejoró con el cambio?",
                     english: "as a result|the result was|reduced|saved|increased|decreased|cut|improved|doubled|halved|won",
                     spanish: "como resultado|el resultado fue|reduje|redujimos|reducimos|ahorr[ée]|ahorramos|aumentamos|disminuimos|mejoramos|duplicamos|ganamos"),
                quantity
            ]
        case .pitch:
            return [
                Goal(title: "Name the problem", titulo: "Identifica el problema",
                     tip: "Explain what the delay costs.", consejo: "Explica cuánto cuesta el retraso.",
                     english: "problems?|challenges?|delays?|bottlenecks?|struggl(es?|ing)|wastes?|pain points?|frustrated|difficult|costly",
                     spanish: "problemas?|retos?|dificultad(es)?|retrasos?|demoras?|cuellos? de botella|desperdicia(n)?|pierde(n)?|costos[oa]s?"),
                Goal(title: "Describe the offer", titulo: "Presenta tu propuesta",
                     tip: "Explain what your product does.", consejo: "Explica para qué sirve tu producto.",
                     english: "(our|my) (product|app|service|solution|platform|tool|company)|(?:I|we) (help|offer|make|build|provide|solve|sell|deliver)|(?:it|this) helps",
                     spanish: "(nuestr[oa]|mi) (producto|aplicación|servicio|solución|plataforma|herramienta|empresa)|ofrecemos|proponemos|ayudamos|resolvemos|permite"),
                Goal(title: "Ask for a next step", titulo: "Pide el siguiente paso",
                     tip: "Ask to meet or try a pilot.", consejo: "Propón una reunión o una prueba.",
                     english: "(?:can|could|shall) we|(?:will|can|could|would) you|let['’]s (meet|book|schedule|try|start)",
                     spanish: "(?:le|les|te) parece si|(?:(?<=¿)|^(?=[^?!.]*[?]))" +
                         "(?:podemos|podr[ií]amos|agendamos|probamos|coordinamos|nos reunimos)|qué tal si"),
                quantity
            ]
        }
    }
}

enum DrillQuestionWriter {
    static func available(for language: PracticeDrill.Language) -> Bool {
        #if canImport(FoundationModels) && (os(iOS) || os(macOS))
        if #available(iOS 26.0, macOS 26.0, *), language != .other {
            let model = SystemLanguageModel.default
            if case .available = model.availability {
                return model.supportsLocale() && model.supportsLocale(Locale(identifier: language.text("en", "es")))
            }
        }
        #endif
        return false
    }

    static func alternate(for question: PracticeDrill.Question, in language: PracticeDrill.Language) async throws -> String? {
        #if canImport(FoundationModels) && (os(iOS) || os(macOS))
        if #available(iOS 26.0, macOS 26.0, *), available(for: language) {
            let instruction = language.text(
                "Rephrase this interview question in plain English. Return only one question with the same meaning. Do not answer.",
                "Reformula esta pregunta en español claro. Devuelve solo una pregunta con el mismo sentido. No la contestes."
            )
            let session = LanguageModelSession()
            let result = try await session.respond(to: "\(instruction)\n\(question.text)")
            return result.content
        }
        #endif
        return nil
    }
}
