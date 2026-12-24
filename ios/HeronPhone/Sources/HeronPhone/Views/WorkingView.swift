#if os(iOS)
import SwiftUI

/// Who is doing what on the computer, and a way to give it more to do.
struct WorkingView: View {
    let model: PhoneModel
    let showChat: () -> Void
    @State private var gives = false

    private var busy: [Worker] { model.workers.filter(\.isBusy) }

    private var headline: String {
        let waiting = busy.filter { $0.state == .waiting }.count, working = busy.count - waiting
        if busy.isEmpty { return "All quiet." }
        if waiting == 0 { return "\(working) working" }
        return working == 0 ? "\(waiting) waiting" : "\(working) working, \(waiting) waiting"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                LakeView(waiting: !model.needs.isEmpty).frame(height: 300)
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(headline).font(Look.title)
                        Text("On \(model.computerName). You can close the app.").foregroundStyle(Look.ink2)
                    }
                    AwayNote(model: model)
                    ForEach(busy) { row($0) }
                }
                .padding(.horizontal, 20)
            }
        }
        .ignoresSafeArea(edges: .top)
        .background(Look.window)
        .foregroundStyle(Look.ink)
        .safeAreaInset(edge: .bottom) {
            Button("Give a new job") { gives = true }.buttonStyle(WideButton()).disabled(model.status != .awake)
                .padding(.horizontal, 20).padding(.vertical, 10).background(Look.window)
        }
        .sheet(isPresented: $gives) {
            JobView(model: model) {
                gives = false
                showChat()
            }
        }
    }

    private func row(_ worker: Worker) -> some View {
        Button {
            guard let id = worker.sessionId else { return }
            showChat()
            Task { await model.open(id) }
        } label: {
            HStack(spacing: 14) {
                AvatarView(state: worker.state, size: 42)
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.title(of: worker.sessionId) ?? worker.name).font(.headline).lineLimit(2)
                    Text(worker.name).font(.subheadline).foregroundStyle(Look.ink2)
                    Text(doing(worker)).font(.subheadline).foregroundStyle(worker.state == .waiting ? Look.waiting : Look.ink).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .multilineTextAlignment(.leading)
            .padding(16)
            .background(Look.raised, in: .rect(cornerRadius: 20))
            .overlay { RoundedRectangle(cornerRadius: 20).stroke(worker.state == .waiting ? Look.waitingMark : Look.hairline) }
        }
    }

    private func doing(_ worker: Worker) -> String {
        switch worker.state {
        case .waiting: "Waiting for your answer"
        case .error: "Stopped with a problem"
        case .talking: "Writing an answer"
        case .listening: "Listening"
        case .working, .thinking, .done, .idle: worker.detail ?? "Thinking"
        }
    }
}

/// Something for the computer to do while the owner is away.
struct JobView: View {
    let model: PhoneModel
    let given: () -> Void
    @State private var job = ""
    @State private var agent = "heron"
    @State private var giving = false
    @State private var problem: String?
    @FocusState private var typing: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                if let problem { Text(problem).foregroundStyle(Look.danger) }
                Section {
                    TextField("What should be done?", text: $job, axis: .vertical).lineLimit(4...12).focused($typing)
                } footer: {
                    Text("It starts now on \(model.computerName) and goes on when you close the app. Anything that needs your yes waits under Needs you.")
                }
                Picker("Who does it", selection: $agent) {
                    ForEach(model.workers.filter(\.saved)) { Text($0.name).tag($0.id) }
                }
            }
            .navigationTitle("New job").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Start") {
                        (giving, problem) = (true, nil)
                        Task {
                            do { if try await model.give(job, to: agent) { given() } } catch { problem = PhoneModel.describe(error) }
                            giving = false
                        }
                    }
                    .disabled(giving || job.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear { typing = true }
        }
        .interactiveDismissDisabled(giving)
    }
}
#endif
