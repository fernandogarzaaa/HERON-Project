import SwiftUI
import HeronText
import HeronCore

/// What is inside the Quick Heron panel. The panel itself is transparent and taller than this, so the card can grow
/// downwards while the answer is written.
public struct QuickView: View {
    public static let width: CGFloat = 640
    /// Room around the card for its shadow.
    public static let margin: CGFloat = 40

    let model: AppModel
    let openMain: () -> Void

    public init(model: AppModel, openMain: @escaping () -> Void) {
        self.model = model
        self.openMain = openMain
    }

    public var body: some View {
        HeronThemed(preferences: model.preferences) {
            QuickCard(model: model, quick: model.quick, openMain: openMain)
                .frame(width: Self.width)
                .padding(Self.margin)
                .frame(maxHeight: .infinity, alignment: .top)
        }
        .environment(\.agentFaces, model.looks.shown)
    }
}

struct QuickCard: View {
    let model: AppModel
    let quick: QuickStore
    let openMain: () -> Void
    @FocusState private var isTyping: Bool
    @Environment(\.heronTheme) private var theme
    @Environment(\.heronTextScale) private var scale

    private var chat: ChatStore { quick.chat }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            if let selection = quick.selection { selected(selection) } else if quick.asked == nil { noText }
            box
            if quick.asked == nil {
                if quick.selection != nil { actions }
            } else {
                Divider().overlay(theme.hairline)
                answer
            }
            if quick.needsSetup {
                HStack {
                    Text("Finish setting up Heron first.").foregroundStyle(theme.ink)
                    Spacer()
                    Button("Open Heron") { openMain(); quick.close() }.buttonStyle(HButtonStyle(.primary))
                }
            } else if let error = quick.answerError {
                problem(error)
            }
            Text(footer).font(HeronFont.foot).foregroundStyle(theme.ink3)
        }
        .padding(Spacing.s4)
        .background(RoundedRectangle(cornerRadius: Radius.sheet, style: .continuous).fill(theme.surface)
            .shadow(color: .black.opacity(0.28), radius: 18, y: 10))
        .overlay(RoundedRectangle(cornerRadius: Radius.sheet, style: .continuous).stroke(theme.cardBorder, lineWidth: theme.cardBorderWidth))
        .onAppear { isTyping = true }
        .onChange(of: quick.openings) { _, _ in isTyping = true }
        .onExitCommand { quick.close() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Quick Heron")
    }

    private var footer: String {
        if quick.asked != nil { return "Esc closes. The answer stays in your conversations." }
        return quick.selection == nil ? "Esc closes." : "Nothing is sent until you choose something. Esc closes."
    }

    // MARK: The selected text

    /// Violet, as everywhere: these words are not the owner's or Heron's.
    private func selected(_ selection: QuickSelection) -> some View {
        HStack(alignment: .top, spacing: Spacing.s2) {
            VStack(alignment: .leading, spacing: 2) {
                Text(selection.isCut ? "The first part of the text from \(selection.app)" : "Text from \(selection.app)")
                    .font(HeronFont.subLabel).foregroundStyle(theme.outside)
                Text(selection.text.trimmingCharacters(in: .whitespacesAndNewlines)).font(HeronFont.callout).foregroundStyle(theme.ink)
                    .lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
            }
            if quick.asked == nil {
                Button { quick.removeSelection() } label: { Image(systemName: "xmark").frame(width: 24, height: 24).contentShape(Rectangle()) }
                    .buttonStyle(.plain).foregroundStyle(theme.ink2)
                    .help("Don't share this text").accessibilityLabel("Don't share this text")
            }
        }
        .padding(Spacing.s3)
        .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(theme.outsideSoft))
    }

    @ViewBuilder private var noText: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            if let line = noTextLine { Text(line).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true) }
            HStack(spacing: Spacing.s2) {
                if quick.reading == .noAccess {
                    Button("Allow access…") { quick.requestAccess() }.buttonStyle(HButtonStyle(.primary))
                }
                Button("Use what I copied") { quick.useClipboard() }.buttonStyle(HButtonStyle(.secondary))
            }
            if let error = quick.clipboardError { Text(error).font(HeronFont.callout).foregroundStyle(theme.danger) }
        }
    }

    private var noTextLine: String? {
        switch quick.reading {
        case .noAccess: "To see the text you select, Heron needs Accessibility access. It reads only what you have selected, and only when you press the shortcut. You can also copy the text and use that."
        case .hidden: "This is a password field, or an app Heron leaves alone, so it read nothing."
        case .nothing, .selected: nil
        }
    }

    // MARK: The box

    private var box: some View {
        HStack(spacing: Spacing.s3) {
            AvatarView(style: model.preferences.avatarStyle, state: quick.mood, name: model.agentName, size: 32,
                       image: model.preferences.avatarStyle == .image ? DisplayPreferences.avatarImage() : nil)
            TextField(placeholder, text: Bindable(chat).composer, axis: .vertical)
                .textFieldStyle(.plain).font(HeronFont.plain(.title3)).lineLimit(1...4)
                .focused($isTyping)
                .disabled(chat.liveApproval != nil)
                .onSubmit { Task { await quick.askTyped() } }
                .accessibilityLabel(placeholder)
            if chat.isRunning {
                Button { Task { await chat.stop() } } label: { Image(systemName: "stop.circle.fill").font(HeronFont.plain(.title2)) }
                    .buttonStyle(.plain).foregroundStyle(chat.isStopping ? theme.ink3 : theme.accent).disabled(chat.isStopping)
                    .help("Stop").accessibilityLabel("Stop \(model.agentName)")
            } else {
                Button { Task { await quick.askTyped() } } label: { Image(systemName: "arrow.up.circle.fill").font(HeronFont.plain(.title2)) }
                    .buttonStyle(.plain).foregroundStyle(quick.canAsk ? theme.accent : theme.ink3).disabled(!quick.canAsk)
                    .help("Send (Return)").accessibilityLabel("Send")
            }
        }
    }

    private var placeholder: String {
        if chat.liveApproval != nil { return "\(model.agentName) is waiting for your answer" }
        if quick.asked != nil { return "Ask a follow-up" }
        return quick.selection == nil ? "Ask \(model.agentName) anything" : "Ask about this text"
    }

    private var actions: some View {
        HStack(spacing: Spacing.s2) {
            ForEach(QuickAction.buttons, id: \.title) { action in
                Button(action.title) { Task { await quick.ask(action) } }.buttonStyle(HButtonStyle(.secondary))
            }
            Menu(words: "Translate") {
                ForEach(QuickAction.languages(), id: \.self) { language in
                    Button(language) { Task { await quick.ask(.translate(to: language)) } }
                }
            }
            .fixedSize()
        }
        .lineLimit(1)
    }

    // MARK: The answer

    @ViewBuilder private var answer: some View {
        if let asked = quick.asked { Text(asked).font(HeronFont.sub).foregroundStyle(theme.ink2).lineLimit(2) }
        if let line = chat.runStatusLine, chat.liveApproval == nil {
            Text(line == chat.thinkingLine ? "Thinking…" : line).foregroundStyle(theme.ink3)
        }
        if !quick.answer.isEmpty {
            ViewThatFits(in: .vertical) {
                words
                ScrollView { words }.defaultScrollAnchor(chat.isRunning ? .bottom : .top)
            }
            .frame(maxHeight: 260)
        }
        if let request = chat.liveApproval { approval(request) }
        if quick.hasAnswer { whatNext }
    }

    private var words: some View {
        Text(quick.answer).font(HeronFont.reading(scale: scale)).foregroundStyle(theme.ink)
            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The panel never approves anything: the whole request, with its risk, is in the main window.
    private func approval(_ request: ApprovalRequest) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            Text("\(model.agentName) needs your OK").font(HeronFont.title3).foregroundStyle(theme.waiting)
            Text(request.summary).foregroundStyle(theme.ink).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            Button("Review in Heron") { model.review(live: request); openMain(); quick.close() }.buttonStyle(HButtonStyle(.primary))
        }
        .padding(Spacing.s3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(theme.waitingSoft))
    }

    private var whatNext: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            HStack(spacing: Spacing.s2) {
                if quick.canReplace {
                    Button("Replace the text") { Task { await quick.replaceSelection() } }.buttonStyle(HButtonStyle(.primary))
                }
                if quick.replaced == .done {
                    Button("Put my text back") { Task { await quick.putBack() } }.buttonStyle(HButtonStyle(.secondary)).disabled(quick.isReplacing)
                }
                if [.unsure, .couldNotPutBack].contains(quick.replaced) {
                    Button("Copy my old text") { quick.copyOriginal() }.buttonStyle(HButtonStyle(.secondary))
                }
                Button(quick.copied ? "Copied" : "Copy") { quick.copyAnswer() }.buttonStyle(HButtonStyle(.secondary))
                Button("Open in Heron") {
                    guard let id = chat.currentSessionID else { return }
                    Task { await model.openConversation(id) }
                    openMain()
                    quick.close()
                }.buttonStyle(HButtonStyle(.secondary))
                Button("New question") { quick.startOver(); isTyping = true }.buttonStyle(HButtonStyle(.secondary))
            }
            if quick.addsLines {
                Text("The answer has several lines and your text had one, so copy it instead.").font(HeronFont.callout).foregroundStyle(theme.ink2)
            }
            if let line = replacedLine { Text(line).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true) }
        }
    }

    private var replacedLine: String? {
        let app = quick.selection?.app ?? "the app"
        switch quick.replaced {
        case .no: return nil
        case .done: return "Replaced in \(app)."
        case .putBack: return "Your text is back."
        case .unsure: return "\(app) didn't confirm the change, so check the text there."
        case .refused: return "The selection in \(app) changed, or it can't be replaced. Nothing was changed. Copy the answer instead."
        case .couldNotPutBack: return "The text in \(app) has changed since, so Heron left it alone."
        }
    }

    private func problem(_ error: ChatErrorCard) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            Label(error.title, systemImage: "exclamationmark.triangle").foregroundStyle(theme.danger)
            Text(error.text).font(HeronFont.callout).foregroundStyle(theme.ink).lineLimit(4).fixedSize(horizontal: false, vertical: true)
            Button("Open Heron") {
                if let id = chat.currentSessionID { Task { await model.openConversation(id) } }
                openMain()
                quick.close()
            }.buttonStyle(HButtonStyle(.secondary))
        }
        .padding(Spacing.s3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(theme.dangerSoft))
    }
}

/// Settings › General: the keys that open Quick Heron.
struct QuickSettings: View {
    let quick: QuickStore
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            SectionLabel("Quick Heron")
            Toggle("Open Quick Ask from any app", isOn: Binding(get: { quick.hotKeyEnabled }, set: { quick.setHotKeyEnabled($0) }))
            HPicker("Open from any app with", selection: Binding(get: { quick.shortcut }, set: { quick.choose($0) })) {
                ForEach(QuickShortcut.allCases) { Text($0.label).tag($0) }
            }
            .frame(maxWidth: 320)
            .disabled(!quick.hotKeyEnabled)
            Text("Select text in any app and press the keys. Heron sees only what you selected, and sends it only when you ask something.")
                .font(HeronFont.callout).foregroundStyle(theme.ink2)
            if let error = quick.shortcutError { Text(error).font(HeronFont.callout).foregroundStyle(theme.danger) }
        }
    }
}
