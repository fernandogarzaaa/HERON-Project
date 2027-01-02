import AppKit
import SwiftUI
import HeronText
import HeronCore

/// Who owes the owner an answer, what the owner promised, and whether Heron looks in the mail for it.
struct FollowUpsView: View {
    @Bindable var model: AppModel
    @Environment(\.heronTheme) private var theme

    private var store: FollowUpsStore { model.followUps }

    var body: some View {
        ScreenScaffold(loading: !store.hasLoaded, failure: store.loadError, isEmpty: !store.hasLoaded, empty: EmptyView()) {
            VStack(alignment: .leading, spacing: Spacing.s4) {
                Text("Who owes you an answer, and what you said you would do. Heron finds these in the calls your agents join and, if you turn it on, in your mail. It never sends anything itself.")
                    .foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                SectionLabel("Waiting on others")
                if store.theirs.isEmpty { nothing("No outstanding replies.") }
                ForEach(store.theirs) { FollowUpCard(model: model, store: store, item: $0) }
                SectionLabel("You promised")
                if store.mine.isEmpty {
                    nothing("Nothing open. If something you said in a call is under the other list, press “That was me” there.")
                }
                ForEach(store.mine) { FollowUpCard(model: model, store: store, item: $0) }
                if !store.list.closed.isEmpty { closed }
                SectionLabel("Mail")
                mail
            }
        }
        .task { await store.load() }
    }

    private func nothing(_ text: String) -> some View {
        Text(text).foregroundStyle(theme.ink3).fixedSize(horizontal: false, vertical: true)
    }

    private var closed: some View {
        DisclosureGroup("Closed lately") {
            VStack(alignment: .leading, spacing: Spacing.s1) {
                ForEach(store.list.closed) { item in
                    Text("\(item.isMine ? "You" : item.who): \(item.what). \(item.state == "answered" ? "They wrote back." : "Done.")")
                        .font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var mail: some View {
        let list = store.list
        return VStack(alignment: .leading, spacing: Spacing.s2) {
            HCheckbox(isOn: Binding(get: { list.mail }, set: { on in Task { await store.setMail(on) } }), label: "Look for follow-ups in my mail")
                .disabled(!list.mail && !list.canReadMail)
            Text("Heron reads the mail you sent, and mail from people you wrote to, up to 14 days back. The text goes to your AI model, which picks out questions and promises. Heron keeps the sentence and the subject, not the mail.")
                .font(HeronFont.callout).foregroundStyle(theme.ink3).fixedSize(horizontal: false, vertical: true)
            HPicker("Remind me when nobody has answered for", selection: Binding(get: { list.waitDays }, set: { days in Task { await store.setWaitDays(days) } })) {
                ForEach(Set([1, 2, 3, 5, 7, 14, list.waitDays]).sorted(), id: \.self) { Text($0 == 1 ? "1 day" : "\($0) days").tag($0) }
            }
            .fixedSize()
            if let note { Text(note).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true) }
            if !list.mail && list.hasMail {
                Button("Remove what came from my mail") { Task { await store.forgetMail() } }.buttonStyle(HButtonStyle(.secondary))
            }
            if let error = store.settingsError { Text(error).font(HeronFont.callout).foregroundStyle(theme.danger) }
        }
        .disabled(store.saving)
        .frame(maxWidth: .infinity, alignment: .leading).heronCard()
    }

    private var note: String? {
        let list = store.list
        if !list.canReadMail { return "Connect Google, Microsoft or a mailbox in Settings › Connections first. The Mac's Mail app shares its inbox only, so it can't help here yet." }
        if !list.mail { return nil }
        if !list.note.isEmpty { return list.note }
        guard list.lookedAt > 0 else { return "The first mail check starts within a few minutes." }
        return "Last looked \(moment(list.lookedAt))."
    }
}

private func moment(_ at: Int) -> String {
    Date(timeIntervalSince1970: TimeInterval(at)).formatted(date: .abbreviated, time: .shortened)
}

struct FollowUpCard: View {
    let model: AppModel
    @Bindable var store: FollowUpsStore
    let item: FollowUp
    @Environment(\.heronTheme) private var theme

    var compact = false
    private var actions: AnyLayout {
        compact ? AnyLayout(VStackLayout(alignment: .leading, spacing: Spacing.s2)) : AnyLayout(HStackLayout(spacing: Spacing.s2))
    }

    private var isBusy: Bool { store.busy.contains(item.id) }

    private var status: String {
        var parts: [String] = []
        if let due = item.dueText { parts.append("Due \(due).") } else if item.isDue && !item.isMine { parts.append("No answer yet.") }
        if !item.address.isEmpty { parts.append(item.isMine ? "To \(item.who), \(item.address)." : "\(item.address).") }
        parts.append("\(item.place), \(moment(item.at))")
        if let until = item.quietUntil { parts[parts.count - 1] += ". Quiet until \(moment(until))" }
        return parts.joined(separator: " ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            Text(item.isMine ? item.what.prefix(1).uppercased() + item.what.dropFirst() : "\(item.who): \(item.what)")
                .font(HeronFont.body.weight(.semibold)).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
            Text(status).font(HeronFont.callout).foregroundStyle(item.isDue ? theme.waiting : theme.ink2).fixedSize(horizontal: false, vertical: true)
            Text("“\(item.quote)”")
                .foregroundStyle(theme.ink2).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                .padding(.leading, Spacing.s3)
                .overlay(alignment: .leading) { Rectangle().fill(theme.outside).frame(width: 2) }
                .accessibilityLabel("The words it came from: \(item.quote)")
            if !item.isMine && !item.draft.isEmpty { nudge }
            if item.maybeMe {
                Text("Was this you? Someone in the call had your name.").foregroundStyle(theme.ink)
            }
            actions {
                if item.maybeMe {
                    Button("Yes, that was me") { Task { await store.setMe(item, true) } }.buttonStyle(HButtonStyle(.primary))
                    Button("No") { Task { await store.setMe(item, false) } }.buttonStyle(HButtonStyle(.secondary))
                } else if item.isMine {
                    Button(item.sessionId == nil ? "Start on it" : "Open the conversation") { Task { await model.startFollowUp(item) } }
                        .buttonStyle(HButtonStyle(.primary))
                } else if item.draft.isEmpty {
                    Button(isBusy ? "Writing…" : "Draft a nudge") { Task { await store.writeNudge(item) } }
                        .buttonStyle(HButtonStyle(.primary))
                }
                Button("Done") { Task { await store.done(item) } }.buttonStyle(HButtonStyle(.secondary))
                Button("In a week") { Task { await store.later(item, days: 7) } }.buttonStyle(HButtonStyle(.secondary))
                Menu(words: "More") {
                    Button(item.kind == "reply" ? "No answer needed" : "Not a promise") { Task { await store.drop(item) } }
                    if item.call != nil && !item.maybeMe {
                        Button(item.isMine ? "That wasn't me" : "That was me") { Task { await store.setMe(item, !item.isMine) } }
                    }
                }
                .fixedSize()
            }
            .disabled(isBusy)
            if let problem = store.problems[item.id] {
                Text(problem).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).heronCard()
    }

    private var nudge: some View {
        let text = Binding(get: { store.draft(for: item) }, set: { store.typed[item.id] = $0 })
        return VStack(alignment: .leading, spacing: Spacing.s2) {
            Text("A nudge for \(item.who). Change it as you like; you send it.").font(HeronFont.callout).foregroundStyle(theme.ink2)
            TextField("Nudge", text: text, axis: .vertical).lineLimit(3...10).textFieldStyle(.roundedBorder).accessibilityLabel("The nudge")
            actions {
                if let link = item.mailLink(text: text.wrappedValue) {
                    Button("Open in Mail") { model.urlOpener.open(link) }.buttonStyle(HButtonStyle(.primary))
                }
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text.wrappedValue, forType: .string)
                }
                .buttonStyle(HButtonStyle(.secondary))
                Button("I sent it") { Task { await store.nudged(item) } }.buttonStyle(HButtonStyle(.secondary))
                Button("Write another") { Task { await store.writeNudge(item) } }.buttonStyle(HButtonStyle(.secondary))
            }
            .disabled(isBusy)
        }
    }
}
