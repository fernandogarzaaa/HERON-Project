import SwiftUI
import HeronText
import HeronCore

/// Schedules › Watch a page. First Heron looks at the page, then the owner says what to wait for and
/// what happens then.
struct PageWatchSheet: View {
    let client: any CoreClientProtocol
    @Environment(\.dismiss) private var dismiss
    @Environment(\.heronTheme) private var theme
    @State private var draft = PageWatchDraft()
    @State private var preview: PagePreview?
    @State private var choice = 0
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            Text("Watch a page").font(HeronFont.title2.weight(.semibold)).foregroundStyle(theme.ink).accessibilityAddTraits(.isHeader)
            Text("Heron looks at a public page while it is running, and looking never uses the AI model.")
                .foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            Form {
                TextField("Link to the page", text: $draft.url, prompt: Text("https://"))
                    .onChange(of: draft.url) { preview = nil; error = nil }
                    .onSubmit { if preview == nil { look() } }
                if let preview { fields(preview) }
            }
            if let error { Text(error).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(HButtonStyle(.secondary)).keyboardShortcut(.cancelAction)
                if preview == nil {
                    Button(busy ? "Looking…" : "Look at the page") { look() }
                        .buttonStyle(HButtonStyle(.primary)).disabled(busy || draft.url.trimmingCharacters(in: .whitespaces).isEmpty)
                } else {
                    Button(busy ? "Saving…" : "Watch this page") { save() }
                        .buttonStyle(HButtonStyle(.primary)).disabled(busy || !draft.isComplete)
                }
            }
        }
        .padding(24)
        .frame(width: 560)
    }

    @ViewBuilder private func fields(_ seen: PagePreview) -> some View {
        Text(Self.sees(seen)).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
        HPicker("Act when", selection: $draft.condition) {
            ForEach(Self.conditions(for: seen), id: \.self) { Text($0.words).tag($0) }
        }
        .onChange(of: draft.condition) { draft.once = draft.condition.onceByDefault }
        if draft.condition.needsWords {
            TextField("Which words?", text: $draft.words, prompt: Text("in stock"))
        }
        if draft.condition.needsPrice, seen.prices.count > 1 {
            HPicker("Which price?", selection: $choice) {
                ForEach(Array(seen.prices.enumerated()), id: \.offset) { i, price in Text(price.choice).tag(i) }
            }
            .onChange(of: choice) { draft.price = seen.prices[choice] }
        }
        if draft.condition == .priceAtMost {
            TextField("At or under", text: $draft.amount, prompt: Text("50"))
            if let price = draft.price { Text("It is \(price.shown) now.").font(HeronFont.callout).foregroundStyle(theme.ink2) }
        }
        HPicker("Check", selection: $draft.every) {
            Text("every 15 minutes").tag(15)
            Text("every hour").tag(60)
            Text("every 6 hours").tag(360)
            Text("every day").tag(1440)
        }
        TextField("Then do this (optional)", text: $draft.prompt, axis: .vertical).lineLimit(2...4)
        Text("Leave it empty and Heron just tells you. If you fill it in, Heron does it with the AI model. A web page can't be trusted, so any step that changes or sends something waits for your approval.")
            .font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
        Toggle("Stop after the first time", isOn: $draft.once)
    }

    static func sees(_ seen: PagePreview) -> String {
        let name = seen.title.isEmpty ? seen.text : seen.title
        return "Heron can read \"\(name)\"\(seen.prices.isEmpty ? ", but found no price on it" : "").\(seen.cut ? " It is long, so only the first part is watched." : "")"
    }

    /// Without a price on the page there is none to wait for.
    static func conditions(for seen: PagePreview) -> [PageWatchDraft.Condition] {
        PageWatchDraft.Condition.allCases.filter { !$0.needsPrice || !seen.prices.isEmpty }
    }

    private func look() {
        busy = true
        error = nil
        let url = draft.url
        Task {
            defer { busy = false }
            do {
                let seen = try await client.lookAtPage(url: url)
                // The link may have been edited while Heron looked.
                guard draft.url == url else { return }
                choice = 0
                draft.price = seen.prices.first
                draft.condition = seen.prices.isEmpty ? .changes : .priceDrops
                draft.once = draft.condition.onceByDefault
                preview = seen
            } catch { if !calledOff(error) { self.error = describe(error) } }
        }
    }

    private func save() {
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                try await client.addPageWatch(draft)
                dismiss()
            } catch { self.error = describe(error) }
        }
    }
}

/// One watched page in Schedules.
struct PageWatchRow: View {
    @Bindable var model: AppModel
    let schedule: ScheduleItem
    let page: PageWatch
    @Environment(\.heronTheme) private var theme
    @State private var confirmsRemoval = false

    private var schedules: SchedulesStore { model.schedules }

    var body: some View {
        HStack(alignment: .top, spacing: Spacing.s3) {
            VStack(alignment: .leading, spacing: 2) {
                Text(schedule.name).font(HeronFont.body.weight(.semibold)).foregroundStyle(theme.ink)
                Text(Self.plan(schedule, page)).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                Text(Self.status(schedule, page)).font(HeronFont.sub).foregroundStyle(theme.ink3).monospacedDigit()
                if !page.tellsOnly { ScheduleModelPrivacy(schedule: schedule, schedules: schedules) }
                if !page.problem.isEmpty, schedule.enabled {
                    Text("Heron could not check it: \(page.problem). It tries again by itself.")
                        .font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
                }
                if page.history.count > 1 { PriceLine(page: page).frame(width: 140, height: 28).padding(.top, 4) }
            }
            Spacer()
            if let link = page.link { Link("Open the page", destination: link).font(HeronFont.callout) }
            if schedule.enabled || page.owed {
                Button(page.owed ? "Run it now" : "Check now") { Task { await schedules.runNow(schedule) } }.buttonStyle(HButtonStyle(.secondary))
            }
            Button(schedule.enabled ? "Pause" : page.finished ? "Watch again" : "Turn on") { Task { await schedules.setEnabled(schedule, !schedule.enabled) } }
                .buttonStyle(HButtonStyle(.secondary))
            Button("Remove") { confirmsRemoval = true }.buttonStyle(HButtonStyle(.secondary))
        }
        .padding(.horizontal, Spacing.s4).padding(.vertical, 10)
        .accessibilityElement(children: .contain)
        .confirmationDialog("Stop watching this page?", isPresented: $confirmsRemoval) {
            Button("Remove the watch", role: .destructive) { Task { await schedules.remove(schedule) } }
        } message: {
            Text("Heron forgets the watch and the prices it saw.")
        }
    }

    static func plan(_ s: ScheduleItem, _ page: PageWatch) -> String {
        let when = s.name == s.trigger ? "" : "\(s.trigger). "
        return when + (page.tellsOnly ? "Heron tells you" : s.hasSteps ? "Then Heron runs its saved steps" : "Then: \(s.prompt)") + (page.once && !page.finished ? ", one time only" : "")
    }

    static func status(_ s: ScheduleItem, _ page: PageWatch, now: Date = Date()) -> String {
        var parts: [String] = []
        if page.finished {
            parts.append("It happened\(page.hitAt.map { " \(Fmt.relative($0, now: now))" } ?? ""), and this watch is done")
        } else if !s.enabled {
            parts.append("Paused")
        } else if page.lookingAgain {
            parts.append("Something changed. Looking again to be sure")
        } else if let checked = page.checkedAt {
            parts.append("Checked \(Fmt.relative(checked, now: now)), \(page.howOften)")
        } else {
            parts.append("Not checked yet, \(page.howOften)")
        }
        if !page.shows.isEmpty { parts.append("Now \(page.shows)") }
        if let hit = page.hitAt, !page.finished { parts.append("Last happened \(Fmt.relative(hit, now: now))") }
        return parts.joined(separator: " · ")
    }
}

/// The prices seen so far, as a stepped line: a price holds until the next one.
private struct PriceLine: View {
    let page: PageWatch
    @Environment(\.heronTheme) private var theme

    var body: some View {
        Canvas { context, size in
            guard let first = page.history.first, let last = page.history.last else { return }
            let amounts = page.history.map(\.amount)
            let low = amounts.min() ?? 0, high = amounts.max() ?? 0
            let span = max(1, last.at.timeIntervalSince(first.at))
            func point(_ p: PageWatch.Point) -> CGPoint {
                let x = 2 + p.at.timeIntervalSince(first.at) / span * (Double(size.width) - 8)
                let y = high == low ? Double(size.height) / 2 : Double(size.height) - 4 - (p.amount - low) / (high - low) * (Double(size.height) - 8)
                return CGPoint(x: x, y: y)
            }
            var path = Path()
            var at = point(first)
            path.move(to: at)
            for p in page.history.dropFirst() {
                let next = point(p)
                path.addLine(to: CGPoint(x: next.x, y: at.y))
                path.addLine(to: next)
                at = next
            }
            context.stroke(path, with: .color(theme.accent), style: StrokeStyle(lineWidth: 1.8, lineJoin: .round))
            context.fill(Path(ellipseIn: CGRect(x: at.x - 3, y: at.y - 3, width: 6, height: 6)), with: .color(theme.accent))
        }
        .accessibilityElement()
        .accessibilityLabel("Prices so far, now \(page.shows)")
    }
}
