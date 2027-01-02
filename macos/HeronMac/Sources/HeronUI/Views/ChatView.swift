import SwiftUI
import HeronText
import AppKit
import HeronCore
import HeronInspector

/// The conversation: thread, activity track beside each reply, and the composer. Live approvals show as
/// a sheet from the main window.
struct ChatView: View {
    @Bindable var model: AppModel
    /// Open every reply's steps, as if "N steps" had been clicked. Snapshots use it to show tool output.
    var expandSteps = false
    @State private var showsProjects = false
    @State private var picksFiles = false
    @State private var readingScan = false
    @State private var showsDocumentReviews = false
    @State private var showsCopies = false
    @State private var reviewsCopy = false
    @State private var showsWork = false
    @State private var isDropTarget = false
    @FocusState private var isWriting: Bool
    @Environment(\.controlActiveState) private var windowState
    @Environment(\.heronTheme) private var theme
    @Environment(\.heronTextScale) private var scale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var chat: ChatStore { model.chat }

    var body: some View {
        VStack(spacing: 0) {
            header
            if model.organism.continuity.isVisible(in: chat.currentSessionID) {
                OrganismContinuityBar(store: model.organism)
            }
            if chat.isBorrowed { BorrowedBar() }
            if let team = chat.team { TeamBar(team: team, waiting: chat.liveApproval != nil).padding(.horizontal, Spacing.s6) }
            if let copy = model.copies.copy(of: chat.currentSessionID) {
                CopyBar(copy: copy, store: model.copies) { reviewsCopy = true }.padding(.horizontal, Spacing.s6)
            }
            if chat.messages.isEmpty && !chat.isRunning {
                firstConversation
            } else {
                thread
            }
            if chat.readOnlyTranscript {
                BannerView(kind: .info, text: ChatStore.scheduledTranscriptNote, actionTitle: "Continue in a new chat", action: { chat.continueInNewChat() })
                    .frame(maxWidth: Spacing.chatColumn)
                    .padding(.horizontal, Spacing.s4)
                    .padding(.bottom, Spacing.s3)
            } else {
                composer
            }
        }
        .task { await model.intelligence.load() }
        .task(id: [chat.currentSessionID, model.state?.model]) { await chat.refreshTextOffer() }
        .sheet(isPresented: Binding(get: { chat.textPreview != nil }, set: { if !$0 { chat.dismissTextReview() } })) {
            if let offer = chat.textPreview {
                TextRequestReview(chat: chat, offer: offer)
            }
        }
        .task(id: chat.currentSessionID) {
            await model.copies.load()
            await model.copies.look(at: chat.currentSessionID)
        }
        .onChange(of: chat.isRunning) { _, _ in
            guard !model.copies.copies.isEmpty else { return }
            Task { await model.copies.refresh() }
        }
        .sheet(isPresented: $readingScan) { ScanReviewView() }
        .sheet(isPresented: $showsDocumentReviews) { DocumentReviewSheet(client: chat.client) }
        .sheet(isPresented: $showsCopies) { CopiesView(model: model) }
        .sheet(isPresented: $showsWork) {
            WorkSheet(title: "How this conversation works", client: chat.client, target: chat.currentSessionID.map { .session($0) } ?? .new(agent: chat.selectedAgentID),
                      chosen: chat.chosenWork) { chat.chosenWork = $0 }
        }
        .sheet(isPresented: $reviewsCopy) { CopyReviewView(model: model) }
        .sheet(isPresented: $showsProjects, onDismiss: { Task { await model.intelligence.load() } }) {
            SheetStore(model: model) { IntelligenceProjectsView(store: $0) }
        }
        .onExitCommand { Task { await chat.stop() } }
        .task(id: chat.answeredElsewhere) {
            guard chat.answeredElsewhere else { return }
            try? await Task.sleep(for: .seconds(3))
            chat.clearAnsweredElsewhere()
        }
    }

    // MARK: Header

    private var projectName: String? { chat.projectID.flatMap { id in model.intelligence.projects.first { $0.id == id }?.name } }
    private var isNew: Bool { chat.messages.isEmpty && !chat.isRunning }

    /// Who this chat is with and what it belongs to, Call, and everything else about it in one menu.
    private var header: some View {
        VStack(alignment: .leading, spacing: Spacing.s1) {
            HStack(spacing: Spacing.s3) {
                AgentPortrait(look: model.looks.look(of: chat.selectedAgentID) ?? model.looks.shown.heron, size: 32)
                VStack(alignment: .leading, spacing: 1) {
                    Text(isNew ? "New chat" : chat.title).font(HeronFont.title3).foregroundStyle(theme.ink).lineLimit(1).accessibilityAddTraits(.isHeader)
                    Text([chat.hasTeamTranscript ? "Team" : chat.selectedAgentName, projectName].compactMap { $0 }.joined(separator: " · ")).font(HeronFont.callout).foregroundStyle(theme.ink2).lineLimit(1)
                }
                Spacer(minLength: Spacing.s2)
                if isNew && !model.intelligence.projects.isEmpty { projectMenu }
                if !model.call.isOn, !chat.hasTeamTranscript, !chat.readOnlyTranscript {
                    Button { Task { await model.startCall() } } label: { Label("Call", systemImage: "phone") }
                        .buttonStyle(HButtonStyle(.secondary)).fixedSize()
                        .disabled(model.call.isConnecting)
                        .help("Call \(chat.selectedAgentName) (⇧⌘C)")
                        .accessibilityLabel("Call \(chat.selectedAgentName)")
                }
                moreMenu
            }
            if let error = chat.openError ?? chat.projectError {
                Text(error).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, Spacing.s5).padding(.vertical, Spacing.s3)
        .overlay(alignment: .bottom) { Rectangle().fill(theme.hairline).frame(height: 1) }
    }

    /// Only a new chat can be put into a project: later its context would change under it.
    private var projectMenu: some View {
        Menu {
            ForEach([nil] + model.intelligence.projects.map { Optional($0) }, id: \.?.id) { project in
                Button { Task { await chat.selectProject(project?.id) } } label: {
                    let name = project.map { $0.name + ($0.archived ? " · Archived" : "") } ?? "No project"
                    if chat.projectID == project?.id { Label(name, systemImage: "checkmark") } else { Text(name) }
                }
            }
        } label: { Label(projectName ?? "No project", systemImage: "folder") }
            .menuStyle(.button).buttonStyle(HButtonStyle(.secondary)).fixedSize()
            .disabled(chat.isChangingProject)
            .help("The project's context follows this conversation. Confirmed global memories remain shared.")
            .accessibilityLabel("Project")
    }

    private var moreMenu: some View {
        Menu {
            // Each bot of a team has its own choice.
            if !chat.hasTeamTranscript && !chat.readOnlyTranscript { Button("How this chat works…") { showsWork = true } }
            Button("Project context…") { showsProjects = true }
            if !model.copies.copies.isEmpty { Button("Copies (\(model.copies.copies.count))") { showsCopies = true } }
            Divider()
            Button("New chat") { model.newConversation() }
        } label: { Image(systemName: "ellipsis").frame(width: HeronText.room(18), height: HeronText.room(18)) }
            .menuStyle(.button).buttonStyle(HButtonStyle(.secondary)).menuIndicator(.hidden).fixedSize()
            .help("Who leads the work, project context and copies").accessibilityLabel("More about this chat")
    }

    // MARK: Empty state

    private var firstConversation: some View {
        VStack(spacing: Spacing.s5) {
            EmptyStateView(title: "What should we get done?",
                           text: "\(chat.selectedAgentName) works in \(model.state?.workspace ?? "~/Work"). It can read and write files there, run commands, search the web and remember what matters to you.")
            HStack(spacing: Spacing.s2) {
                starter("Plan my day") { Task { await model.prepMyDay() } }
                starter("Tidy my Downloads folder") { Task { await chat.send("Tidy my Downloads folder.") } }
                starter("Draft a reply to my latest email") { Task { await chat.send("Draft a reply to my latest email.") } }
            }
            .opacity(startsInCopy ? 0 : 1).disabled(startsInCopy).accessibilityHidden(startsInCopy)
            if chat.currentSessionID == nil { NewCopyChoice(store: model.copies, workspace: model.state?.workspace ?? "~/Work") }
        }
    }

    /// The starters are not about a project, so they give way to the choice of one.
    private var startsInCopy: Bool { chat.currentSessionID == nil && model.copies.startsInCopy }

    private func starter(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action).buttonStyle(HButtonStyle(.secondary))
    }

    // MARK: Thread

    /// The transcript is the page's one scroll container. `defaultScrollAnchor(.bottom)` keeps it on the newest
    /// message while a reply streams in, and leaves it where it is once the user has scrolled up to read.
    /// Sending a message always jumps to the bottom.
    private var thread: some View {
        ScrollViewReader { proxy in
            HScroll {
                LazyVStack(alignment: .leading, spacing: Spacing.s5) {
                    ForEach(chat.messages) { message in
                        MessageRow(message: message, model: model, scale: scale, expandSteps: expandSteps).id(message.id)
                    }
                    let made = model.artifacts.made(in: chat.currentSessionID)
                    if !made.isEmpty { ArtifactCardRow(artifacts: made, model: model).transition(.opacity) }
                    if chat.answeredElsewhere {
                        Label("Answered from your phone", systemImage: "iphone").font(HeronFont.sub).foregroundStyle(theme.ink2)
                            .transition(.opacity)
                    }
                    if let line = chat.runStatusLine {
                        Text(line).font(HeronFont.sub).foregroundStyle(theme.ink3)
                    }
                    Color.clear.frame(height: 1).id(Self.bottomID)
                }
                .frame(maxWidth: Spacing.chatColumn, alignment: .leading)
                .padding(.horizontal, Spacing.s6).padding(.vertical, Spacing.s5)
                .frame(maxWidth: .infinity)
            }
            .defaultScrollAnchor(.bottom)
            .onChange(of: chat.messages.last?.id) { _, _ in
                guard chat.messages.last?.role == .user else { return }
                withAnimation(Motion.animation(Motion.std, reduceMotion: reduceMotion)) { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
            }
        }
    }

    static let bottomID = "bottom"

    // MARK: Composer

    private var composer: some View {
        VStack(spacing: Spacing.s2) {
            if chat.textPending {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Waiting for Claude’s text-only answer…").font(HeronFont.callout)
                }
            } else if chat.acceptsTextRequest && model.copies.copy(of: chat.currentSessionID) == nil {
                if let offer = chat.continuation, chat.composer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    TimelineView(.periodic(from: .now, by: 1)) { clock in
                        if clock.date.timeIntervalSince1970 < offer.expires {
                            HStack {
                                Text("Paused · \(offer.model). Earlier text counts as new input. Heron will reserve \(TextRequestReview.usd(offer.reservedUsd)) against your cap.")
                                    .font(HeronFont.callout).fixedSize(horizontal: false, vertical: true)
                                Spacer()
                                Button(words: "Continue") { Task { await chat.confirmTextRequest(offer) } }
                            }
                        } else {
                            Text("The time to continue this answer has expired.").font(HeronFont.callout)
                        }
                    }.frame(maxWidth: Spacing.chatColumn, alignment: .leading)
                } else if chat.textModel != nil && chat.canSend {
                    Button(words: "Review a text-only answer with Continue…") { Task { await chat.reviewTextRequest() } }
                        .help("Check the price for a Claude API answer that can resume if it stops early.")
                        .frame(maxWidth: Spacing.chatColumn, alignment: .leading)
                }
            }
            if let error = chat.composerError {
                ErrorCardView(card: error, model: model).frame(maxWidth: Spacing.chatColumn)
            }
            if !chat.attachments.isEmpty || chat.readingAttachments > 0 { attachmentChips }
            if chat.filesWaitForTheReply {
                Text("Files can't be added to a reply. Send this message when \(chat.replyAgentName) is done.")
                    .font(HeronFont.sub).foregroundStyle(theme.ink2)
                    .frame(maxWidth: Spacing.chatColumn, alignment: .leading)
            }
            if let error = chat.attachmentError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(HeronFont.sub).foregroundStyle(theme.danger)
                    .frame(maxWidth: Spacing.chatColumn, alignment: .leading)
            }
            if !chat.waiting.isEmpty { WaitingList(chat: chat) }
            HStack(alignment: .bottom, spacing: Spacing.s2) {
                attachMenu
                if !chat.hasTeamTranscript { agentChip }
                TextField(chat.composerPlaceholder, text: Bindable(chat).composer, axis: .vertical)
                    .textFieldStyle(.plain).lineLimit(1...6)
                    .disabled(chat.liveApproval != nil)
                    .focused($isWriting)
                    .pasteToShare(isActive: isWriting && windowState == .key) { [chat] in Task { await chat.attachClipboard() } }
                    .onSubmit { if chat.canSend { Task { await chat.send() } } }
                    .accessibilityLabel("Message")
                if chat.isRunning {
                    Button { Task { await chat.stop() } } label: { Image(systemName: "stop.circle.fill").font(HeronFont.plain(.title2)) }
                        .buttonStyle(.plain).foregroundStyle(chat.isStopping ? theme.ink3 : theme.accent)
                        .disabled(chat.isStopping)
                        .accessibilityLabel(chat.isStopping ? "Stopping \(chat.replyAgentName)" : "Stop \(chat.replyAgentName)").help(chat.isStopping ? "Stopping…" : "Stop (Esc)")
                }
                if chat.addsToReply && chat.canSend {
                    Button("After this reply") { Task { await chat.send(when: .next) } }
                        .buttonStyle(HButtonStyle(.secondary))
                        .keyboardShortcut(.return, modifiers: .command)
                        .help("\(chat.replyAgentName) answers this once the reply is done (⌘Return)")
                    Button { Task { await chat.send() } } label: { Image(systemName: "arrow.up.circle.fill").font(HeronFont.plain(.title2)) }
                        .buttonStyle(.plain).foregroundStyle(theme.accent)
                        .accessibilityLabel("Send now").help("\(chat.replyAgentName) reads this at its next step (Return)")
                }
                if !chat.isRunning || chat.hasTeamTranscript {
                    Button { Task { await chat.send() } } label: { Image(systemName: "arrow.up.circle.fill").font(HeronFont.plain(.title2)) }
                        .buttonStyle(.plain).foregroundStyle(chat.canSend ? theme.accent : theme.ink3)
                        .disabled(!chat.canSend)
                        .accessibilityLabel("Send").help("Send (Return)")
                }
            }
            .padding(Spacing.s3)
            .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(theme.raised))
            .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).stroke(isDropTarget ? theme.accent : theme.cardBorder, lineWidth: isDropTarget ? 2 : theme.cardBorderWidth))
            .frame(maxWidth: Spacing.chatColumn)
            if model.voice.microphoneIsOn {
                Label("Microphone on", systemImage: "mic.fill")
                    .font(HeronFont.sub)
                    .foregroundStyle(theme.danger)
                    .frame(maxWidth: Spacing.chatColumn, alignment: .leading)
                    .accessibilityLabel("Microphone on")
                    .help("Talk is on. Audio stays in memory and is not saved.")
            }
            if let line = model.voice.echoLine {
                Label(line, systemImage: "speaker.wave.2")
                    .font(HeronFont.sub)
                    .foregroundStyle(model.voice.sparesHeadset ? theme.ink3 : theme.danger)
                    .frame(maxWidth: Spacing.chatColumn, alignment: .leading)
                    .accessibilityLabel(line)
            }
            if let line = model.voice.outsideLine {
                Label(line, systemImage: "globe")
                    .font(HeronFont.sub)
                    .foregroundStyle(theme.outside)
                    .frame(maxWidth: Spacing.chatColumn, alignment: .leading)
                    .accessibilityLabel(line)
            }
            if let error = model.voice.sendError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(HeronFont.sub)
                    .foregroundStyle(theme.danger)
                    .frame(maxWidth: Spacing.chatColumn, alignment: .leading)
                    .accessibilityLabel("Talk did not reach \(model.agentName). \(error)")
            }
            HStack {
                Label(model.state?.workspace ?? "~/Work", systemImage: "folder").labelStyle(.titleAndIcon)
                Spacer()
                Button(model.voice.microphoneIsOn ? "End" : "Talk") { Task { await model.voice.toggle() } }
                    .buttonStyle(HButtonStyle(model.voice.microphoneIsOn ? .danger : .secondary))
                    .help(model.voice.microphoneIsOn ? "End Talk (\(TalkHotKey.label))" : "Talk (\(TalkHotKey.label))")
                    .accessibilityLabel(model.voice.microphoneIsOn ? "End Talk" : "Talk")
                Text("Esc stops \(chat.isRunning ? chat.replyAgentName : chat.selectedAgentName)")
            }
            .font(HeronFont.sub).foregroundStyle(theme.ink3).frame(maxWidth: Spacing.chatColumn)
        }
        .padding(Spacing.s4)
        .frame(maxWidth: .infinity)
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            guard !files.isEmpty else { return false }
            Task { await chat.attach(files) }
            return true
        } isTargeted: { isDropTarget = $0 }
        .fileImporter(isPresented: $picksFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            if case .success(let files) = result { Task { await chat.attach(files) } }
        }
        .task { await model.agents.load() }
    }

    /// Pictures, recordings and documents for the next message. Files can also be dropped on the box.
    private var attachMenu: some View {
        Menu {
            Button("Read a scan on this Mac…") { readingScan = true }
            Button("Review a document…") { showsDocumentReviews = true }
            Divider()
            Button("Choose files…") { picksFiles = true }
            Button("Paste picture or files") { Task { await chat.attachClipboard() } }
                .keyboardShortcut("v", modifiers: [.command, .shift])
        } label: {
            Image(systemName: "paperclip").foregroundStyle(theme.ink2)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(chat.liveApproval != nil)
        .help("Share a picture, a recording or a document")
        .accessibilityLabel("Attach")
    }

    private var attachmentChips: some View {
        HStack(spacing: Spacing.s2) {
            ForEach(chat.attachments) { item in
                HStack(spacing: 4) {
                    Image(systemName: Self.symbol(for: item.kind))
                    Text(item.name).lineLimit(1).truncationMode(.middle)
                    Button { chat.removeAttachment(item.id) } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(theme.ink3)
                        .accessibilityLabel("Remove \(item.name)")
                }
                .font(HeronFont.sub).foregroundStyle(theme.ink)
                .padding(.horizontal, Spacing.s2).padding(.vertical, 4)
                .background(Capsule().fill(theme.raised))
            }
            if chat.readingAttachments > 0 { ProgressView().controlSize(.small).accessibilityLabel("Reading the file") }
        }
        .frame(maxWidth: Spacing.chatColumn, alignment: .leading)
    }

    private static func symbol(for voice: AgentVoiceState?) -> String {
        switch voice {
        case .speaking: "waveform"
        case .listening: "ear"
        case .idle, nil: "person.crop.circle"
        }
    }

    private static func symbol(for kind: SharedItem.Kind) -> String {
        switch kind {
        case .picture: "photo"
        case .recording: "waveform"
        case .document: "doc.text"
        }
    }

    /// Who the next message is for. Heron is always one of the choices.
    private var agentChip: some View {
        Menu {
            ForEach(model.agents.agents) { agent in
                Button { chat.select(agent) } label: {
                    if chat.selectedAgentID == agent.id { Label(agent.name, systemImage: "checkmark") } else { Text(agent.name) }
                }
            }
        } label: {
            HStack(spacing: 4) {
                if model.agents.voices[chat.selectedAgentID] ?? .idle == .idle, let look = model.looks.look(of: chat.selectedAgentID) {
                    AgentPortrait(look: look, size: 18)
                } else {
                    Image(systemName: Self.symbol(for: model.agents.voices[chat.selectedAgentID]))
                }
                Text(chat.selectedAgentName).font(HeronFont.callout).lineLimit(1).frame(maxWidth: 150, alignment: .leading)
            }
            .font(HeronFont.callout)
            .foregroundStyle(theme.ink)
            .padding(.horizontal, Spacing.s2)
            .padding(.vertical, 4)
            .background(Capsule().fill(theme.accentSoft))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Talk to \(chat.selectedAgentName)")
        .accessibilityLabel("Agent")
        .accessibilityValue(chat.selectedAgentName)
    }
}

// MARK: Waiting messages

/// Above the box: what the owner sent while Heron was replying, until Heron reads it.
private struct WaitingList: View {
    let chat: ChatStore
    @Environment(\.heronTheme) private var theme

    var body: some View {
        RowGroup {
            ForEach(Array(chat.waiting.enumerated()), id: \.element.id) { index, message in
                if index > 0 { RowDivider() }
                row(message)
            }
        }
        .frame(maxWidth: Spacing.chatColumn)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Messages waiting for \(chat.replyAgentName)")
    }

    private func row(_ message: WaitingMessage) -> some View {
        HStack(spacing: Spacing.s3) {
            Image(systemName: message.held ? "pause.circle" : "clock").foregroundStyle(theme.ink3)
            VStack(alignment: .leading, spacing: 1) {
                Text(message.text).foregroundStyle(theme.ink).lineLimit(2).help(message.text)
                Text(ChatStore.note(on: message, agentName: chat.replyAgentName)).font(HeronFont.sub).foregroundStyle(theme.ink2)
            }
            Spacer(minLength: Spacing.s2)
            if message.held { Button("Send") { release(message, .now) }.buttonStyle(HButtonStyle(.secondary)) }
            Menu {
                if !message.held {
                    if message.when == .next { Button("Read at the next step") { release(message, .now) } }
                    if message.when == .now { Button("Answer after this reply") { release(message, .next) } }
                }
                Button("Edit") { Task { await chat.editWaiting(message) } }
                Button("Remove", role: .destructive) { Task { await chat.removeWaiting(message) } }
            } label: { Image(systemName: "ellipsis") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("Change this message")
        }
        .padding(.horizontal, Spacing.s3).padding(.vertical, Spacing.s2)
    }

    private func release(_ message: WaitingMessage, _ when: WaitingMessage.When) { Task { await chat.release(message, when: when) } }
}

// MARK: Messages

private struct MessageRow: View {
    let message: ChatMessage
    @Bindable var model: AppModel
    let scale: CGFloat
    let expandSteps: Bool
    @Environment(\.heronTheme) private var theme

    /// Other AIs can judge Heron's newest answer. A team has its own reviewers.
    @State private var inspectingMemory = false

    private var memorySession: String? {
        let chat = model.chat
        guard !chat.hasTeamTranscript, !chat.isBorrowed, !chat.readOnlyTranscript, !chat.isRunning,
              message.finished, message.error == nil, !message.text.isEmpty,
              !message.text.hasPrefix(Opinion.messageStart) else { return nil }
        return chat.currentSessionID
    }

    private func memoryDetails(_ session: String) -> some View {
        Button { inspectingMemory = true } label: {
            Label("Memory context", systemImage: "book.closed")
                .frame(minWidth: 24, minHeight: secondOpinionSession == nil ? 22 : nil)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .font(HeronFont.sub)
        .foregroundStyle(theme.ink2)
        .help("See the facts supplied with this answer")
        .sheet(isPresented: $inspectingMemory) {
            AnswerMemorySheet(client: model.chat.client, session: session,
                              position: model.chat.messages.firstIndex { $0.id == message.id },
                              answer: message.shownText)
        }
    }

    private var secondOpinionSession: String? {
        let chat = model.chat
        guard !chat.hasTeamTranscript, !chat.readOnlyTranscript, !chat.isRunning, message.finished, message.error == nil, !message.text.isEmpty,
              !message.text.hasPrefix(Opinion.messageStart), chat.messages.last?.id == message.id else { return nil }
        return chat.currentSessionID
    }

    var body: some View {
        switch message.role {
        case .user:
            HStack {
                Spacer(minLength: Spacing.s12)
                Text(message.text).font(HeronFont.reading(scale: scale)).foregroundStyle(theme.ink)
                    .padding(.horizontal, Spacing.s3).padding(.vertical, Spacing.s2)
                    .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(theme.raised))
                    .textSelection(.enabled)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("You: \(message.text)")
        case .assistant:
            HStack(alignment: .top, spacing: Spacing.s3) {
                VStack(spacing: 0) {
                    AvatarView(style: model.preferences.avatarStyle, state: message.finished ? .idle : model.avatar.state, name: model.agentName, size: 28,
                               image: model.preferences.avatarStyle == .image ? DisplayPreferences.avatarImage() : nil)
                    if let session = memorySession, secondOpinionSession == nil {
                        memoryDetails(session).labelStyle(.iconOnly)
                    }
                }
                VStack(alignment: .leading, spacing: Spacing.s2) {
                    if !message.steps.isEmpty { ActivityTrack(steps: message.steps, finished: message.finished, startsExpanded: expandSteps) }
                    if let notice = model.chat.teamNotice(for: message) {
                        if !notice.memberPost.isEmpty {
                            MarkdownText(markdown: notice.memberPost, font: HeronFont.reading(scale: scale))
                        }
                        Text(verbatim: notice.name).font(HeronFont.reading(scale: scale).bold()).textSelection(.enabled)
                        MarkdownText(markdown: notice.body, font: HeronFont.reading(scale: scale))
                    } else if !message.shownText.isEmpty, model.chat.hasTeamTranscript || message.text.hasPrefix(Opinion.messageStart) {
                        MarkdownText(markdown: message.shownText, font: HeronFont.reading(scale: scale))
                    } else if !message.shownText.isEmpty {
                        Text(message.shownText).font(HeronFont.reading(scale: scale)).foregroundStyle(theme.ink)
                            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                    if message.finished, !message.sources.isEmpty {
                        SourceList(sources: message.sources, session: model.chat.currentSessionID, client: model.chat.client)
                    }
                    ForEach(message.notes, id: \.self) { note in
                        Label(note, systemImage: "checkmark.shield").font(HeronFont.callout).foregroundStyle(theme.ink2)
                            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                    if let error = message.error { ErrorCardView(card: error, reply: message.id, model: model) }
                    if let session = secondOpinionSession {
                        HStack(spacing: Spacing.s3) {
                            Button("Second opinion") { Task { await model.opinions.ask(about: session) } }
                                .help("Ask other AIs the same question and see where they disagree")
                            if let memory = memorySession { memoryDetails(memory).labelStyle(.titleOnly) }
                        }
                        .buttonStyle(.plain).font(HeronFont.sub).foregroundStyle(theme.ink2)
                    }
                }
            }
            .accessibilityElement(children: .contain)
        }
    }
}

/// The thin vertical track of the steps a run took. It collapses to "3 steps" once the reply finishes.
struct ActivityTrack: View {
    let steps: [ChatStep]
    let finished: Bool
    @Environment(\.heronTheme) private var theme
    @State private var expanded: Bool

    init(steps: [ChatStep], finished: Bool, startsExpanded: Bool = false) {
        self.steps = steps
        self.finished = finished
        self._expanded = State(initialValue: startsExpanded)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if finished && !expanded {
                Button { withAnimation(Motion.std) { expanded = true } } label: {
                    Label("\(steps.count) step\(steps.count == 1 ? "" : "s")", systemImage: "chevron.right").font(HeronFont.sub)
                }
                .buttonStyle(.plain).foregroundStyle(theme.ink2)
                .accessibilityLabel("\(steps.count) steps. Show")
            } else {
                if finished {
                    Button { withAnimation(Motion.std) { expanded = false } } label: {
                        Label("Hide steps", systemImage: "chevron.down").font(HeronFont.sub)
                    }.buttonStyle(.plain).foregroundStyle(theme.ink2)
                }
                HStack(alignment: .top, spacing: Spacing.s3) {
                    Rectangle().fill(theme.hairline).frame(width: 2)
                    VStack(alignment: .leading, spacing: Spacing.s2) {
                        ForEach(steps) { step in StepRow(step: step) }
                    }
                }
                .padding(.top, Spacing.s1)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Steps in this reply")
            }
        }
    }

    static func symbol(for tool: String) -> String {
        switch tool {
        case "upcoming_events", "calendar": "calendar"
        case "read_file", "write_file", "edit_file", "read_my_file": "doc.text"
        case "read_project": "folder"
        case "create_artifact", "update_artifact", "read_artifact", "list_artifacts": "square.on.square"
        case "list_dir", "find_files": "folder"
        case "shell", "run_command": "terminal"
        case "send_email", "read_email", "search_email": "envelope"
        case "web_search", "search_files", "search_knowledge": "magnifyingglass"
        default: "wrench.and.screwdriver"
        }
    }
}

private struct StepRow: View {
    let step: ChatStep
    @Environment(\.heronTheme) private var theme

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.s2) {
            if step.status == .waiting {
                Circle().fill(theme.waitingMark).frame(width: 8, height: 8).accessibilityHidden(true)
            } else {
                Image(systemName: ActivityTrack.symbol(for: step.name)).foregroundStyle(theme.ink2).frame(width: 16)
            }
            // Tool output can be long: it wraps, and the transcript (the page's one scroll view) scrolls.
            Text(step.sentence).foregroundStyle(step.status == .waiting ? theme.waiting : theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            if step.untrusted { HTag("Outside content", tone: .outside, symbol: "globe") }
            if step.status == .failed { HTag("Failed", tone: .danger) }
            Spacer(minLength: Spacing.s2)
            Text([step.name, step.durationMs.map { "\($0) ms" }].compactMap { $0 }.joined(separator: " · "))
                .font(HeronFont.mono).foregroundStyle(theme.ink3)
        }
        .font(HeronFont.callout)
        .accessibilityElement(children: .combine)
    }
}

/// An error under a reply: a `dangerSoft` card with a title, text and actions.
struct ErrorCardView: View {
    let card: ChatErrorCard
    /// The reply it stands under. Nil on the composer.
    var reply: ChatMessage.ID?
    @Bindable var model: AppModel
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            Label(card.title, systemImage: "exclamationmark.triangle").font(HeronFont.title3).foregroundStyle(theme.danger)
            Text(card.text).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
            if !card.actions.isEmpty {
                HStack { ForEach(Array(card.actions.enumerated()), id: \.offset) { _, a in button(a) } }
            }
        }
        .padding(Spacing.s4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(theme.dangerSoft))
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private func button(_ action: ChatErrorAction) -> some View {
        switch action {
        case .copyCommand(let c):
            Button("Copy command") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(c, forType: .string) }
                .buttonStyle(HButtonStyle(.secondary))
        case .tryAgain:
            Button("Try again") { Task { if let reply { await model.chat.retry(under: reply) } else { await model.chat.retry() } } }
                .buttonStyle(HButtonStyle(.secondary)).disabled(reply != nil && model.chat.isRunning)
        case .continueUntested(let provider, let version):
            Button("Continue with \(version)") {
                Task { await model.continueUntested(provider: provider, version: version, reply: reply) }
            }.buttonStyle(HButtonStyle(.primary)).disabled(reply != nil && model.chat.isRunning)
        case .modelSettings:
            Button("Model settings") { model.openSettings(.model) }.buttonStyle(HButtonStyle(.secondary))
        case .stopReply:
            Button("Stop the current reply") { Task { await model.chat.stop() } }.buttonStyle(HButtonStyle(.secondary))
        case .chooseFolder:
            Button("Choose folder…") { model.openSettings(.general) }.buttonStyle(HButtonStyle(.secondary))
        case .showCause:
            Button("Show the cause") { model.openSettings(.permissions) }.buttonStyle(HButtonStyle(.secondary))
        }
    }
}

private struct TextRequestReview: View {
    let chat: ChatStore
    let offer: TextOffer

    static func usd(_ amount: Double) -> String { String(format: "US$%.6f", amount) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Text-only answer").font(HeronFont.title2.bold())
            Text("Claude API beta · \(offer.model)").font(HeronFont.headline)
            Text("Send this draft and the text in this conversation to Claude. This request uses no tools, files, project context or saved memories.")
            ScrollView {
                Text(chat.composer).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: 120)
            Text("Heron will reserve \(Self.usd(offer.reservedUsd)) against your cap for up to \(offer.outputLimit) output tokens and the input. The final estimate uses reported tokens.")
            Text("Claude’s storage rules for your model and account apply. Continue makes a separate paid request if the answer pauses. The option expires within 24 hours or when the core restarts.").foregroundStyle(.secondary)
            HStack {
                Button(words: "Cancel") { chat.dismissTextReview() }.keyboardShortcut(.cancelAction)
                Spacer()
                TimelineView(.periodic(from: .now, by: 1)) { clock in
                    let expired = clock.date.timeIntervalSince1970 >= offer.expires
                    Button(words: expired ? "Estimate expired" : "Send to Claude") { Task { await chat.confirmTextRequest(offer) } }
                        .disabled(expired || !chat.acceptsTextRequest)
                }
            }
        }.padding(22).frame(width: 480)
    }
}
