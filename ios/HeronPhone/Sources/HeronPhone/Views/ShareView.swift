#if os(iOS)
import SwiftUI

/// The share sheet over another app: what goes along, what to do with it, and Send.
public struct ShareView: View {
    private let items: [NSExtensionItem]
    private let close: () -> Void
    @State private var model = ShareModel()
    @FocusState private var typing: Bool
    /// The mark at the end of a share, 44 points at the standard text size.
    @ScaledMetric(relativeTo: .largeTitle) private var endMarkSize: CGFloat = 44

    /// `close` takes the sheet away.
    public init(items: [NSExtensionItem], close: @escaping () -> Void) { (self.items, self.close) = (items, close) }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) { content }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(20)
            }
            .scrollBounceBehavior(.basedOnSize)
            .background(Look.window)
            .foregroundStyle(Look.ink)
            .navigationTitle("Send to Heron").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { if !isOver { Button("Cancel", action: close).disabled(model.phase == .sending) } } }
        }
        .tint(Look.accent)
        .interactiveDismissDisabled(model.phase == .sending)
        .task {
            let all = await HandedOver.read(items)
            model.take(links: all.links, things: all.things, left: all.left)
        }
        .onChange(of: model.phase) { _, now in
            guard now == .sent else { return }
            UIAccessibility.post(notification: .announcement, argument: "Heron has it")
            // Long enough to read. Whoever uses VoiceOver closes it.
            guard !UIAccessibility.isVoiceOverRunning else { return }
            Task {
                try? await Task.sleep(for: .seconds(1.6))
                close()
            }
        }
    }

    private var isOver: Bool {
        switch model.phase {
        case .sent, .kept, .stuck: true
        default: false
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .reading:
            HStack(spacing: 10) {
                ProgressView()
                Text("Getting it ready").foregroundStyle(Look.ink2)
            }
        case .ready, .sending: compose
        case .asks(let names):
            words("Who reads what you send", "This goes to your computer. Your computer sends it on to \(names.formatted(.list(type: .and))), whose AI writes the answer.")
            Button("Allow and send") { Task { await model.allowAI() } }.buttonStyle(WideButton())
            Button("Not now") { model.back() }.buttonStyle(WideButton(quiet: true))
        case .away:
            words("\(name) doesn't answer", "It may be asleep or offline. This can wait on your iPhone. Open \(AppName.text) in the next few hours and it goes out by itself. After that \(AppName.text) asks you first.")
            if let problem = model.problem { Text(problem).font(.subheadline).foregroundStyle(Look.ink2) }
            Button("Send it later") { model.keep() }.buttonStyle(WideButton())
            Button("Try again") { Task { await model.send() } }.buttonStyle(WideButton(quiet: true))
        case .sent: end("checkmark.circle.fill", Look.ok, "Heron has it", "The answer will be in \(AppName.text).")
        case .kept: end("clock.fill", Look.waitingMark, "It waits here", "Open \(AppName.text) when your computer is on, and it goes out.")
        case .stuck(let why): end("exclamationmark.circle", Look.danger, "This can't be sent", why)
        }
    }

    private var name: String { model.computer?.name ?? "Your computer" }

    @ViewBuilder
    private var compose: some View {
        ThingsRow(links: model.links, things: model.things)
        if !model.links.isEmpty { Text("Heron asks you before it opens a link from another app.").font(.footnote).foregroundStyle(Look.ink2) }
        ForEach(model.left, id: \.self) { Text($0).font(.footnote).foregroundStyle(Look.ink2) }
        TextField("What would you like done with it?", text: $model.note, axis: .vertical)
            .lineLimit(2...6).focused($typing).disabled(model.phase == .sending)
            .padding(.horizontal, 16).padding(.vertical, 12)
            .background(Look.raised, in: .rect(cornerRadius: 18))
        if let problem = model.problem { Text(problem).font(.subheadline).foregroundStyle(Look.danger) }
        Button {
            typing = false
            Task { await model.send() }
        } label: {
            if model.phase == .sending { ProgressView().tint(Look.onAccent).accessibilityLabel("Sending") } else { Text("Send") }
        }
        .buttonStyle(WideButton()).disabled(model.phase == .sending)
        Text("Goes to \(name). Leave the box empty to ask what matters.").font(.footnote).foregroundStyle(Look.ink2)
    }

    private func words(_ title: String, _ more: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(Look.panelTitle).accessibilityAddTraits(.isHeader)
            Text(more)
        }
    }

    @ViewBuilder
    private func end(_ symbol: String, _ color: Color, _ title: String, _ more: String) -> some View {
        Image(systemName: symbol).font(.system(size: endMarkSize)).foregroundStyle(color).accessibilityHidden(true)
        words(title, more)
        Button("Done", action: close).buttonStyle(WideButton(quiet: true))
    }
}

/// What goes along, small enough to see it all.
struct ThingsRow: View {
    var links: [URL] = []
    let things: [SharedThing]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(links, id: \.self) { link in
                row("link") {
                    Text(link.host() ?? "").fontWeight(.semibold)
                    Text(link.absoluteString).font(.footnote).foregroundStyle(Look.ink2).lines(2)
                }
            }
            ForEach(things.filter { !$0.isPicture }) { thing in
                row("doc.text") {
                    Text(thing.name).fontWeight(.semibold).lines(1)
                    Text((thing.text ?? "").prefix(200)).font(.footnote).foregroundStyle(Look.ink2).lines(2)
                }
            }
            if things.contains(where: \.isPicture) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) { ForEach(things.filter(\.isPicture)) { Thumb(thing: $0) } }
                }
            }
        }
    }

    private func row(_ symbol: String, @ViewBuilder _ words: () -> some View) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).foregroundStyle(Look.outside).frame(width: 26).fixedPlace().accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2, content: words)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Look.outsideSoft, in: .rect(cornerRadius: 16))
        .accessibilityElement(children: .combine)
    }

    private struct Thumb: View {
        let thing: SharedThing
        @State private var image: UIImage?

        var body: some View {
            Group {
                if let image { Image(uiImage: image).resizable().scaledToFill() } else { Look.raised }
            }
            .frame(width: 112, height: 112)
            .clipShape(.rect(cornerRadius: 16))
            .accessibilityLabel("Picture, \(thing.name)")
            .task(id: thing.id) { image = await UIImage(data: thing.data)?.byPreparingThumbnail(ofSize: CGSize(width: 336, height: 336)) }
        }
    }
}
#endif
