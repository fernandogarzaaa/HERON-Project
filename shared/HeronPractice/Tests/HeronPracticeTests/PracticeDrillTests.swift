import XCTest
@testable import HeronPractice

final class PracticeDrillTests: XCTestCase {
    func testInterviewRunsToCompletionWithNoProviderOrDeviceModel() throws {
        var drill = PracticeDrill(topic: .interview, language: .english, feedback: .english)
        XCTAssertEqual(drill.prompt, "Tell me about a time you had to fix a problem at work.")
        XCTAssertFalse(drill.answer("  "))
        XCTAssertFalse(drill.answer(String(repeating: "x", count: 6_001)))
        XCTAssertTrue(drill.answer("In my previous job, we lost leads."))
        XCTAssertNil(drill.checks)
        XCTAssertTrue(drill.answer("I designed a form."))
        XCTAssertTrue(drill.answer("We reduced losses by 20%."))
        XCTAssertTrue(drill.isComplete)
        XCTAssertNil(drill.prompt)
        XCTAssertFalse(drill.answer("Extra."))
        XCTAssertEqual(drill.entries.count, 3)
        let checks = try XCTUnwrap(drill.checks)
        XCTAssertEqual(checks.map(\.turn), [0, 1, 2, 2])
        XCTAssertEqual(checks.last?.evidence, "We reduced losses by 20%.")
    }

    func testBilingualPitchesIdentifyEquivalentGoalsWithIndependentFeedbackLanguage() throws {
        for language in [PracticeDrill.Language.english, .spanish] {
            var drill = PracticeDrill(topic: .pitch, language: language, feedback: .spanish)
            let prompts = drill.questions
            for question in prompts { XCTAssertTrue(drill.answer(question.example)) }
            let saved = drill.entries.map(\.answer)
            let spanish = try XCTUnwrap(drill.checks)
            XCTAssertEqual(spanish.map(\.title), ["Identifica el problema", "Presenta tu propuesta", "Pide el siguiente paso", "Da una cifra"])
            XCTAssertEqual(spanish.filter { $0.evidence != nil }.count, 4)
            XCTAssertEqual(spanish[2].evidence, prompts[2].example)
            drill.feedback = .english
            let english = try XCTUnwrap(drill.checks)
            XCTAssertEqual(english.map(\.title), ["Name the problem", "Describe the offer", "Ask for a next step", "Use a number"])
            XCTAssertEqual(english.map(\.evidence), spanish.map(\.evidence))
            XCTAssertEqual(drill.entries.map(\.answer), saved)
            drill.feedback = .other
            XCTAssertNil(drill.checks)
        }
    }

    func testMatchedPitchesRecognizeSpokenQuantitiesAndInformalQuestions() throws {
        let pitches: [(PracticeDrill.Language, [String])] = [
            (.english, ["We noticed delays.", "Our tool saves twenty-two hours.", "Can we start on Monday?"]),
            (.spanish, ["Observamos retrasos.", "Nuestra herramienta ahorra veintidós horas.", "Podemos empezar el lunes?"]),
            (.spanish, ["Observamos retrasos.", "Nuestra herramienta ahorra veintidos horas.", "¿Podemos empezar el lunes?"])
        ]
        for (language, answers) in pitches {
            var drill = PracticeDrill(topic: .pitch, language: language, feedback: .english)
            for answer in answers { XCTAssertTrue(drill.answer(answer)) }
            for feedback in [PracticeDrill.Language.english, .spanish] {
                drill.feedback = feedback
                let checks = try XCTUnwrap(drill.checks)
                XCTAssertEqual(checks.map(\.turn), [0, 1, 2, 1])
                XCTAssertEqual(checks.last?.evidence, answers[1])
            }
        }
        var statement = PracticeDrill(topic: .pitch, language: .spanish, feedback: .spanish)
        for answer in ["Hay retrasos.", "Nuestra herramienta los detecta.", "Podemos empezar el lunes."] {
            XCTAssertTrue(statement.answer(answer))
        }
        let checks = try XCTUnwrap(statement.checks)
        XCTAssertNil(checks[2].evidence)
        XCTAssertNil(checks[3].evidence)
    }

    func testSpanishGoalRequiresAWholePhraseInTheLearnersWords() throws {
        var drill = PracticeDrill(topic: .pitch, language: .spanish, feedback: .english)
        for line in ["Es problemático.", "Nosotros podemos hacerlo.", "Nuestra herramienta cuesta veinte pesos."] {
            XCTAssertTrue(drill.answer(line))
        }
        let checks = try XCTUnwrap(drill.checks)
        XCTAssertNil(checks.first?.evidence)
        XCTAssertNil(checks[2].evidence)
        XCTAssertEqual(checks.last?.evidence, "Nuestra herramienta cuesta veinte pesos.")
        XCTAssertEqual(checks[1].evidence, "Nuestra herramienta cuesta veinte pesos.")
    }

    func testUnsupportedLanguagesKeepTheTranscriptWithoutAFabricatedGrade() {
        for language in [PracticeDrill.Language.other, .english] {
            var drill = PracticeDrill(topic: .pitch, language: language, feedback: .spanish)
            if language == .other {
                XCTAssertFalse(DrillQuestionWriter.available(for: language))
                XCTAssertFalse(drill.useAlternate("Should this replace the prompt?", step: 0))
            }
            let words = ["製品について質問があります。", "始めるには2日必要です。", "来週はいかがですか。"]
            for answer in words { XCTAssertTrue(drill.answer(answer)) }
            XCTAssertEqual(drill.entries.map(\.answer), words)
            XCTAssertNil(drill.checks)
        }
    }

    func testContinuingWithTheOriginalKeepsTheEarlierAnswersAndIgnoresALateRephrase() {
        var drill = PracticeDrill(topic: .interview, language: .english, feedback: .english)
        XCTAssertTrue(drill.answer("In my last job we had a backlog."))
        let original = drill.prompt
        XCTAssertTrue(drill.useAlternate("What was your contribution?", step: 1))
        drill.restoreQuestion()
        XCTAssertEqual(drill.prompt, original)
        XCTAssertTrue(drill.answer("I built a tracker."))
        XCTAssertFalse(drill.useAlternate("How did you help the team?", step: 1))
        XCTAssertEqual(drill.entries.map(\.answer), ["In my last job we had a backlog.", "I built a tracker."])
        XCTAssertEqual(drill.entries.last?.prompt, original)
        XCTAssertEqual(drill.prompt, drill.questions[2].text)
    }

    func testParaphraseNeverAppliesToACompletedOrDifferentStep() {
        var drill = PracticeDrill(topic: .interview, language: .english, feedback: .english)
        let original = drill.prompt
        XCTAssertFalse(drill.useAlternate("", step: 0))
        XCTAssertFalse(drill.useAlternate("What happened? What else?", step: 0))
        XCTAssertEqual(drill.prompt, original)
        XCTAssertTrue(drill.useAlternate("What work issue did you solve?", step: 0))
        drill.restoreQuestion()
        XCTAssertEqual(drill.prompt, original)
        XCTAssertTrue(drill.useAlternate("What was the problem?", step: 0))
        XCTAssertTrue(drill.answer("For example, we ran short of stock."))
        XCTAssertFalse(drill.useAlternate("Would you like a new prompt?", step: 0))
        XCTAssertEqual(drill.entries.first?.prompt, "What was the problem?")
        XCTAssertEqual(drill.prompt, "What part of the solution did you own?")
    }
}
