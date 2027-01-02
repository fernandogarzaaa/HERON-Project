#if os(iOS)
import SwiftUI

/// One thing to answer, shown whole: nobody should allow what they could not read. For a signed yes everything here comes
/// from the card that is signed, and nothing from anywhere else.
struct NeedCard: View {
    let model: PhoneModel
    let need: Need
    /// For a card that the owner opened: it was answered, with yes or no.
    var done: ((Bool) -> Void)?
    private struct Request: Equatable {
        let cycle: UUID
        let need: Need
    }
    @State private var drawn: (Request, ApprovalCard)?
    private var request: Request? { model.approvalCycle(for: need).map { Request(cycle: $0, need: need) } }
    private var card: ApprovalCard? {
        guard let drawn, drawn.0 == request else { return nil }
        return drawn.1
    }
    @State private var cardAt = Date.distantPast
    @State private var changed = false
    /// The computer didn't send the card.
    @State private var failed = false
    @State private var setsUp = false
    @State private var signing = false
    @State private var showsCommand = false

    /// The plain sentence from Heron's gate. The signed card's own sentence wins, since it is what gets signed.
    /// Without one (an older computer, or the demo) the title, which comes from the tool alone, stands in.
    /// Never the summary or detail: those can be the raw command, or words the agent wrote.
    private var sentence: String {
        if let card { return card.sentence ?? card.title }
        return need.cardSentence(signed: nil, who: model.who(need))
    }

    /// Everything that will be run or sent, exactly as it is.
    private var command: String {
        if let card { return card.text }
        return !need.detail.isEmpty && need.detail != need.summary ? "\(need.summary)\n\(need.detail)" : need.summary
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label { Text(verbatim: sentence).font(.headline) } icon: { Image(systemName: symbol).foregroundStyle(Look.waiting) }
            if changed { Text("This changed. Look at it again.").font(.subheadline.weight(.semibold)).foregroundStyle(Look.waiting) }
            if let card { signed(card) } else { plain }
            SideBySide {
                Button(done == nil ? "Don't allow" : "Not now") { if let done { done(false) } else { Task { await model.answer(need, allow: false) } } }.buttonStyle(WideButton(quiet: true))
                if let card {
                    Button("Allow once with \(Owner.face)") { allow(card) }.buttonStyle(WideButton())
                } else if need.phoneMayAllow, !need.phoneMaySign, let way = Owner.way {
                    Button("Allow once with \(way)") { Task { await model.answer(need, allow: true) { await Owner.confirm("Allow this on your computer") } } }.buttonStyle(WideButton())
                } else if model.isDemo {
                    // Nothing real happens in the demo, so it also works on a phone without a passcode.
                    Button("Allow once") { Task { await model.answer(need, allow: true) } }.buttonStyle(WideButton())
                }
            }
        }
        .disabled(signing || model.answering.contains(need.id))
        .padding(16)
        .background(Look.window, in: .rect(cornerRadius: 20))
        .overlay { RoundedRectangle(cornerRadius: 20).stroke(Look.waitingMark, lineWidth: 1.5) }
        .task(id: request) {
            if request != nil { await draw() } else { drawn = nil }
        }
        .sheet(isPresented: $setsUp) { ApproveSetup(model: model) }
    }

    @ViewBuilder
    private func signed(_ card: ApprovalCard) -> some View {
        if card.tainted { outside }
        ForEach(card.warnings, id: \.self) { warning in
            Label(warning, systemImage: "exclamationmark.triangle").font(.subheadline.weight(.medium)).foregroundStyle(Look.danger)
                .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                .background(Look.dangerSoft, in: .rect(cornerRadius: 12))
        }
        showCommand
        if showsCommand, let says = card.says {
            Text("What the agent says this does").font(.subheadline.weight(.medium))
            CodeBox(text: says, wraps: true)
        }
    }

    @ViewBuilder
    private var plain: some View {
        showCommand
        if need.tainted { outside }
        if request != nil, failed {
            Text("Your computer didn't send all of it.").font(.subheadline).foregroundStyle(Look.ink2)
            Button("Try again") { Task { await draw() } }.fontWeight(.semibold)
        } else if request != nil {
            HStack(spacing: 10) { ProgressView(); Text("Asking your computer for all of it").foregroundStyle(Look.ink2) }.font(.subheadline)
        } else if !need.phoneMayAllow || need.phoneMaySign {
            if model.canSign, model.approving != .on {
                Button(model.approving == .waiting ? "Show the six numbers" : "Allow things from this iPhone") { setsUp = true }.fontWeight(.semibold)
            }
            Label("Allow this at your computer. From the phone you can only say no.", systemImage: "laptopcomputer").font(.subheadline).foregroundStyle(Look.ink2)
        } else if Owner.way == nil, !model.isDemo {
            Text("Set a passcode on this phone to allow things from here.").font(.footnote).foregroundStyle(Look.ink2)
        }
    }

    /// The raw command stays out of sight until asked for.
    private var showCommand: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { showsCommand.toggle() } label: {
                Label(showsCommand ? "Hide command" : "Show command", systemImage: showsCommand ? "chevron.down" : "chevron.right")
                    .font(.subheadline.weight(.medium))
            }
            .buttonStyle(.plain)
            .accessibilityHint(showsCommand ? "Hides exactly what it asks for" : "Shows exactly what it asks for")
            if showsCommand {
                if card != nil { Text("Exactly what it asks for").font(.subheadline.weight(.medium)) }
                CodeBox(text: command, wraps: true)
                if let card {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Tool: \(card.tool)")
                        if let target = card.target { Text("Reaches: \(target)") }
                        if let folder = card.folder { Text("In: \(folder)") }
                    }
                    .font(.footnote).foregroundStyle(Look.ink2)
                }
            }
        }
    }

    private var outside: some View {
        Label("The agent read outside content before asking this.", systemImage: "exclamationmark.circle")
            .font(.subheadline).foregroundStyle(Look.outside)
            .frame(maxWidth: .infinity, alignment: .leading).padding(12)
            .background(Look.outsideSoft, in: .rect(cornerRadius: 12))
    }

    private var symbol: String {
        switch card?.tool ?? need.tool {
        case "shell": "terminal"
        case "write_file", "edit_file": "doc.badge.ellipsis"
        case let t where t.contains("mail"): "envelope"
        case let t where t.contains("calendar"): "calendar"
        default: "hand.raised"
        }
    }

    private func draw() async {
        guard let target = request else { return }
        failed = false
        let reply = await model.card(for: need)
        guard request == target, !Task.isCancelled else { return }
        guard let new = reply else {
            (drawn, failed) = (nil, true)
            return
        }
        changed = card.map { !$0.shows(new) } ?? false
        (drawn, cardAt) = ((target, new), .now)
    }

    private func allow(_ shown: ApprovalCard) {
        guard let target = request else { return }
        signing = true
        Task {
            defer { signing = false }
            guard request == target else { return }
            var card = shown
            // The computer takes a card for two minutes. A fresh one that says the same is as good.
            if Date.now.timeIntervalSince(cardAt) > 80 {
                await draw()
                guard let new = self.card, shown.shows(new) else { return }
                card = new
            }
            guard request == target else { return }
            if await model.allow(need, card) { done?(true) }
            else if request == target { await draw() }
        }
    }
}

/// A shorter card for the home screen and the list of jobs. Its one action opens the full card; it never allows anything itself.
struct QuestionPreview: View {
    let need: Need
    let who: String
    let action: String
    let open: () -> Void
    @State private var showsCommand = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: need.cardSentence(signed: nil, who: who)).font(.subheadline.weight(.semibold)).foregroundStyle(Look.ink)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(action, action: open).font(.subheadline.weight(.semibold)).frame(minHeight: 44)
                Spacer(minLength: 8)
                Button(showsCommand ? "Hide command" : "Show command") { showsCommand.toggle() }
                    .font(.subheadline).foregroundStyle(Look.ink2).frame(minHeight: 44)
            }
            .buttonStyle(.borderless)
            if showsCommand {
                CodeBox(text: raw, wraps: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: need.id) { _, _ in showsCommand = false }
    }

    private var raw: String {
        !need.detail.isEmpty && need.detail != need.summary ? need.summary + "\n" + need.detail : need.summary
    }
}

/// Turning on yes with Face ID: a key on this phone, and six numbers typed at the computer.
struct ApproveSetup: View {
    let model: PhoneModel
    @State private var working = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            switch model.approving {
            case .on:
                Text("This iPhone can allow things").font(Look.panelTitle)
                Text("Heron shows you all of what it wants to do, and waits for your face each time. You can switch this off on your computer, in Settings, then Phone.").foregroundStyle(Look.ink2)
                Spacer(minLength: 0)
                Button("Done") { dismiss() }.buttonStyle(WideButton())
            case .waiting where model.digits != nil:
                Text("Type these at your computer").font(Look.panelTitle)
                Text("Open \(AppName.text) on \(model.computerName), then Settings, then Phone. The numbers work for five minutes.").foregroundStyle(Look.ink2)
                Text(spaced).font(.system(size: 46, weight: .semibold, design: .rounded).monospacedDigit()).frame(maxWidth: .infinity).padding(.vertical, 18)
                    .minimumScaleFactor(0.6).lineLimit(1)
                    .accessibilityLabel((model.digits ?? "").map(String.init).joined(separator: " "))
                Spacer(minLength: 0)
                Button("Later") { dismiss() }.buttonStyle(WideButton(quiet: true))
                Button("Make new numbers") { start() }.fontWeight(.semibold).frame(maxWidth: .infinity, minHeight: 44)
            case .off, .waiting:
                Text("Allow things from this iPhone?").font(Look.panelTitle)
                Text("When Heron needs your yes, such as to send an email, run a command or delete a file, you can give it here with \(Owner.face).")
                Text("You always see all of it first, and one yes is for one thing. Without this, you give your yes at the computer.").foregroundStyle(Look.ink2)
                Spacer(minLength: 0)
                if model.canSign { Button("Turn on with \(Owner.face)") { start() }.buttonStyle(WideButton()) } else {
                    Text("Set up Face ID or Touch ID on this phone first.").font(.subheadline).foregroundStyle(Look.ink2)
                }
                Button("Not now") { dismiss() }.buttonStyle(WideButton(quiet: true))
            }
        }
        .disabled(working)
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(Look.ink)
        .background(Look.window)
        .modifier(Around(model: model))
        .presentationDetents([.medium, .large])
    }

    private var spaced: String {
        let digits = model.digits ?? ""
        return "\(digits.prefix(3)) \(digits.dropFirst(3))"
    }

    private func start() {
        working = true
        Task {
            await model.startApproving()
            working = false
        }
    }
}
#endif
