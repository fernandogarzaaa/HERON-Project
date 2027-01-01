#if os(iOS)
import SwiftUI

/// What the share sheet could not send: each with Send and Remove.
struct KeptView: View {
    let model: PhoneModel
    @Environment(\.dismiss) private var dismiss
    @State private var removing: Outbox.Kept?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Your computer didn't answer when you shared this. What waits for more than a few hours goes out only when you say so, and after a week it is deleted.")
                        .font(.subheadline).foregroundStyle(Look.ink2)
                    AwayNote(model: model)
                    ForEach(model.kept) { one in card(one) }
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(20)
            }
            .background(Look.window)
            .foregroundStyle(Look.ink)
            .navigationTitle("Waiting to be sent").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
        }
        .modifier(Around(model: model))
        .task { await model.lookAtKept() }
        .confirmationDialog("Remove this without sending it?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible, presenting: removing) { one in
            Button("Remove", role: .destructive) { Task { await model.remove(one) } }
            Button("Cancel", role: .cancel) {}
        }
        .onChange(of: model.kept.isEmpty) { _, empty in if empty { dismiss() } }
    }

    private func card(_ one: Outbox.Kept) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                if one.isDamaged {
                    Text("This can't be opened any more").fontWeight(.semibold)
                    Text("It can't be sent. Share it again if you still need it, then remove it here.").font(.subheadline)
                } else {
                    Text(one.text).fontWeight(.semibold).lineLimit(4)
                    Text(one.names.formatted(.list(type: .and))).font(.subheadline).lineLimit(3)
                }
                Text("Shared \(one.since.formatted(.relative(presentation: .named)))").font(.footnote).foregroundStyle(Look.ink2)
            }
            .accessibilityElement(children: .combine)
            HStack(spacing: 10) {
                Button("Remove", role: .destructive) {
                    if one.isDamaged { Task { await model.remove(one) } } else { removing = one }
                }.buttonStyle(WideButton(quiet: true))
                if !one.isDamaged { Button("Send") { Task { await model.send(one) } }.buttonStyle(WideButton()).disabled(model.status != .awake) }
            }
            .disabled(model.emptying)
        }
        .padding(14)
        .background(Look.raised, in: .rect(cornerRadius: 16))
    }
}
#endif
