import SwiftUI
import HeronCore

/// Gives a sheet its own store, created once when the sheet opens.
struct SheetStore<Content: View>: View {
    @State private var store: IntelligenceStore
    private let content: (IntelligenceStore) -> Content
    init(model: AppModel, @ViewBuilder content: @escaping (IntelligenceStore) -> Content) {
        _store = State(initialValue: model.makeIntelligenceStore())
        self.content = content
    }
    var body: some View { content(store) }
}

struct IntelligenceExecutionView: View {
    @Bindable var store: IntelligenceStore
    var taskID: Int?
    @Environment(\.dismiss) private var dismiss
    @State private var instruction = ""
    @State private var stepID = "result"
    @State private var output = ""
    @State private var criterion = ""
    @State private var ownerCheck = false
    @State private var advanced = ""
    @State private var editing = false
    @State private var recipeName = ""
    @State private var recipeDescription = ""
    @State private var recipeWhen = ""
    @State private var retryAddress: String?
    @State private var showsRetry = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack { Text("Plans and evidence").font(.title2); Spacer(); Button("Done") { dismiss() } }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let taskID {
                        Text("Prepare a plan, review every step and check, then choose Run. Asking for a proposal starts no work.").foregroundStyle(.secondary)
                        Picker("Project", selection: $store.selectedProject) {
                            Text("No project").tag(nil as Int?)
                            ForEach(store.projects.filter { !$0.archived }) { Text($0.name).tag(Optional($0.id)) }
                        }
                        TextField("Describe the proposed work", text: $instruction, axis: .vertical).lineLimit(2...4)
                        Button("Propose plan") { Task { await store.propose(task: taskID, instruction: instruction) } }.disabled(instruction.isEmpty)
                        DisclosureGroup("Create a manual draft") {
                            draftFields
                            Button("Create draft") { Task { await store.createDraft(task: taskID, body: manualPlan) } }
                        }
                    }
                    ForEach(store.executions.filter { taskID == nil || $0.task_id == taskID }) { execution in
                        Button { Task { await store.openExecution(id: execution.id) } } label: {
                            HStack { Text("Task \(execution.task_id)"); Spacer(); Text(execution.phase.title) }
                        }
                    }
                    if let detail = store.detail { executionDetail(detail) }
                }
            }
            if let error = store.error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            if let warning = store.pollWarning { Text(warning).foregroundStyle(.orange) }
            if let notice = store.notice { Text(notice).foregroundStyle(.secondary) }
            if let drafting = store.drafting {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text(drafting.message).foregroundStyle(.secondary) }
            }
            if store.busy { ProgressView().controlSize(.small) }
        }
        .textFieldStyle(.roundedBorder).padding(24).frame(width: 620, height: 550)
        .task { await store.load() }
        .task(id: store.drafting?.task) { await store.pollDrafting() }
        .onDisappear { store.stopDrafting() }
        .task(id: store.liveExecutionID) {
            guard let id = store.liveExecutionID else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                await store.refreshExecution(id: id)
            }
        }
        .confirmationDialog("Retry an action with unknown effects?", isPresented: $showsRetry) {
            Button("Request retry and acknowledge duplicate risk", role: .destructive) {
                if let id = store.detail?.execution.id, let address = retryAddress {
                    Task { await store.executionAction(.reconcile(id, address)) }
                }
            }
        } message: { Text("The earlier action may have already happened. Retrying may duplicate it. Heron may still require approval, and Resume remains blocked until reconciliation completes.") }
    }

    private var draftFields: some View {
        VStack(alignment: .leading) {
            Text("Record a value as a step, then define how its output is checked. Use Advanced for tool calls, branches and loops.").font(.caption)
            TextField("Step ID", text: $stepID)
            TextField("Value to record", text: $output, axis: .vertical).lineLimit(2...4)
            Toggle("Require my confirmation", isOn: $ownerCheck)
            TextField(ownerCheck ? "What will you confirm?" : "Output must contain (optional)", text: $criterion)
        }
    }

    private var manualPlan: IntelligenceJSON {
        let check: IntelligenceJSON = ownerCheck ? .object(["kind": .string("owner_confirmation")]) : .object(["kind": .string("output_contains"), "step": .string(stepID), "text": .string(criterion)])
        return .object([
            "project_id": store.selectedProject.map { .number(Double($0)) } ?? .null,
            "workflow": .object(["steps": .array([.object(["id": .string(stepID), "do": .string("set"), "value": .string(output)])])]),
            "inputs": .object([:]),
            "criteria": .array(criterion.isEmpty ? [] : [.object(["id": .string("check-1"), "description": .string(criterion), "check": check])])
        ])
    }

    @ViewBuilder private func executionDetail(_ detail: IntelligenceExecutionDetail) -> some View {
        let execution = detail.execution
        Divider()
        HStack { Text(execution.phase.title).font(.headline); Spacer(); Text(execution.id.prefix(8)).font(.caption).foregroundStyle(.secondary) }
        Text("Completed means the steps finished. Verified means every acceptance check passed. A successful tool call alone is not verification.").font(.caption).foregroundStyle(.secondary)
        Text("Plan").font(.headline)
        ForEach(Array(execution.workflow["steps"].values.enumerated()), id: \.offset) { index, step in
            VStack(alignment: .leading) {
                Text("\(index + 1). \(step["id"].text ?? "Step") · \(step["do"].text ?? "Unknown action")")
                Text(step["tool"].text ?? step["value"].text ?? step.formatted).font(.caption).textSelection(.enabled)
            }
        }
        Text("Acceptance checks").font(.headline)
        if execution.criteria.isEmpty { Text("No acceptance checks. This run can complete, but cannot be called verified.").foregroundStyle(.secondary) }
        ForEach(execution.criteria) { check in
            VStack(alignment: .leading) {
                Text(check.description)
                Text(check.check["kind"].text?.replacingOccurrences(of: "_", with: " ") ?? "Unknown check").font(.caption)
                if let result = detail.checks.first(where: { $0.criterion_id == check.id }) {
                    Text(result.outcome.title).font(.headline)
                    Text(result.observed).textSelection(.enabled)
                    Text(result.evidence_ref ?? "Evidence reference unavailable").font(.caption).foregroundStyle(.secondary)
                } else { Text("Not checked yet · Evidence unavailable").font(.caption).foregroundStyle(.secondary) }
                if check.requiresOwnerConfirmation && execution.phase != .draft {
                    Button("Confirm this check myself") { Task { await store.executionAction(.confirm(execution.id, check.id)) } }
                }
            }
        }
        if execution.phase.canEdit {
            DisclosureGroup("Edit draft and checks", isExpanded: $editing) {
                draftFields
                Button("Replace draft with these fields") { Task { await store.editDraft(id: execution.id, body: manualPlan) } }
                DisclosureGroup("Advanced workflow, inputs and checks") {
                    TextEditor(text: $advanced).font(.system(.caption, design: .monospaced)).frame(minHeight: 130)
                    Button("Load draft JSON") { advanced = IntelligenceJSON.object(["workflow": execution.workflow, "inputs": execution.inputs, "criteria": (try? JSONDecoder().decode(IntelligenceJSON.self, from: JSONEncoder().encode(execution.criteria))) ?? .array([])]).formatted }
                    Button("Save advanced draft") { Task { await store.editDraftJSON(id: execution.id, text: advanced) } }.disabled(advanced.isEmpty)
                }
            }
            Button("Run reviewed plan") { Task { await store.executionAction(.start(execution.id)) } }.disabled(store.busy)
        }
        if execution.phase == .interrupted || execution.phase == .waiting_approval || execution.phase == .failed {
            Button("Resume") { Task { await store.executionAction(.resume(execution.id)) } }.disabled(detail.hasUncertainEffects || detail.steps.contains { $0.phase == .failed } || store.busy)
        }
        if ![ExecutionPhase.verified, .completed, .cancelled, .failed].contains(execution.phase) {
            Button("Cancel execution", role: .destructive) { Task { await store.executionAction(.cancel(execution.id)) } }
        }
        Text("Actual progress").font(.headline)
        if detail.steps.isEmpty { Text("No step has run.").foregroundStyle(.secondary) }
        ForEach(detail.steps) { step in
            VStack(alignment: .leading) {
                Text("\(step.step_id) · \(step.phase.rawValue.capitalized)").font(.headline)
                Text(step.output.isEmpty ? "No recorded output" : step.output).textSelection(.enabled)
                Text(step.evidence_ref ?? "Evidence reference unavailable").font(.caption).foregroundStyle(.secondary)
                if step.phase == .uncertain || step.phase == .failed {
                    Text(step.phase == .uncertain ? "Effect unknown. Resume is blocked." : "This step failed. Resume is blocked until you retry it.").foregroundStyle(.orange)
                    Button("Review retry…") { retryAddress = step.address; showsRetry = true }
                }
                if step.phase == .waiting { Text("Waiting for a decision. Check the Inbox for the actual approval request.").foregroundStyle(.secondary) }
            }
        }
        DisclosureGroup("Save as a reusable recipe") {
            TextField("Recipe name", text: $recipeName)
            TextField("Description", text: $recipeDescription)
            TextField("When should someone use it?", text: $recipeWhen)
            Button("Export recipe document") { Task { await store.saveRecipe(id: execution.id, name: recipeName, description: recipeDescription, when: recipeWhen) } }.disabled(recipeName.isEmpty)
            if let recipe = store.exportedRecipe {
                Text(recipe).font(.system(.caption, design: .monospaced)).textSelection(.enabled).lineLimit(12)
            }
            Text("Paste the document into Recipes to review inputs, permissions and acceptance checks before import. Exporting grants no permission and enables no schedule.").font(.caption)
        }
    }
}
