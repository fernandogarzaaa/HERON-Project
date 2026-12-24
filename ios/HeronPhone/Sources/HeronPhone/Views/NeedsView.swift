#if os(iOS)
import SwiftUI

/// What Heron may not do without the owner.
struct NeedsView: View {
    let model: PhoneModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Needs you").font(Look.title)
                    Text(model.needs.isEmpty ? "Nothing is waiting for you." : "Heron has stopped here until you answer.").foregroundStyle(Look.ink2)
                }
                .padding(.top, 24)
                AwayNote(model: model)
                ForEach(model.needs) { NeedCard(model: model, need: $0) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
        }
        .refreshable { await model.refresh() }
        .background(Look.window)
        .foregroundStyle(Look.ink)
    }
}

/// One thing to answer, shown whole: nobody should allow what they could not read. The computer says whether the phone may allow it.
struct NeedCard: View {
    let model: PhoneModel
    let need: Need

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label { Text(need.title(who: model.who(need))).font(.headline) } icon: { Image(systemName: symbol).foregroundStyle(Look.waiting) }
            Text(need.summary).font(need.tool == "shell" ? .callout.monospaced() : .callout)
            if !need.detail.isEmpty && need.detail != need.summary { CodeBox(text: need.detail, wraps: true) }
            if need.tainted {
                Label("Heron read something from outside before asking this.", systemImage: "exclamationmark.circle")
                    .font(.subheadline).foregroundStyle(Look.outside)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                    .background(Look.outsideSoft, in: .rect(cornerRadius: 12))
            }
            if need.phoneMayAllow {
                Button { answer(true) } label: { Label(Owner.way.map { "Allow once with \($0)" } ?? "Allow once", systemImage: "checkmark.shield") }
                    .buttonStyle(WideButton()).disabled(Owner.way == nil)
                if Owner.way == nil { Text("Set a passcode on this phone to allow things from here.").font(.footnote).foregroundStyle(Look.ink2) }
            } else {
                Label("Allow this at your computer. From the phone you can only say no.", systemImage: "laptopcomputer").font(.subheadline).foregroundStyle(Look.ink2)
            }
            Button("Don't allow") { answer(false) }.buttonStyle(WideButton(quiet: true))
        }
        .disabled(model.answering.contains(need.id))
        .padding(18)
        .background(Look.window, in: .rect(cornerRadius: 22))
        .overlay { RoundedRectangle(cornerRadius: 22).stroke(Look.waitingMark, lineWidth: 1.5) }
    }

    private var symbol: String {
        switch need.tool {
        case "shell": "terminal"
        case "write_file", "edit_file": "doc.badge.ellipsis"
        case let t where t.contains("mail"): "envelope"
        case let t where t.contains("calendar"): "calendar"
        default: "hand.raised"
        }
    }

    private func answer(_ allow: Bool) {
        Task { await model.answer(need, allow: allow) { await Owner.confirm("Allow this on your computer") } }
    }
}
#endif
