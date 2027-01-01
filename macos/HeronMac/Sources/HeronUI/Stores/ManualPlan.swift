import Foundation
import HeronCore

/// The fields behind "Create a manual draft": one recorded value, and how its output is checked.
struct ManualPlan: Equatable {
    var stepID = "result"
    var output = ""
    var ownerCheck = false
    var criterion = ""

    private var check: String { criterion.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Why these fields can't become a draft yet. Without words for it, the confirmation the owner asked for would be left out.
    var problem: String? {
        ownerCheck && check.isEmpty ? "Write what you will confirm, or turn off Require my confirmation." : nil
    }

    func body(project: Int?) -> IntelligenceJSON {
        let test: IntelligenceJSON = ownerCheck ? .object(["kind": .string("owner_confirmation")]) : .object(["kind": .string("output_contains"), "step": .string(stepID), "text": .string(check)])
        return .object([
            "project_id": project.map { .number(Double($0)) } ?? .null,
            "workflow": .object(["steps": .array([.object(["id": .string(stepID), "do": .string("set"), "value": .string(output)])])]),
            "inputs": .object([:]),
            "criteria": .array(check.isEmpty ? [] : [.object(["id": .string("check-1"), "description": .string(check), "check": test])])
        ])
    }
}
