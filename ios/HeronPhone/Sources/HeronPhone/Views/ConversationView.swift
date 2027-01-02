import Foundation
import Observation

@MainActor @Observable
final class PhoneDrafts {
    enum Target: Hashable { case agent(String), team(String), conversation(String?) }
    private var text: [Target: String] = [:]

    /// Words that did not go out, while something new stood in their field already. They keep whom they were for.
    struct Unsent: Identifiable, Equatable {
        let id = UUID()
        let target: Target
        let words: String
        /// The one of a team they were for.
        let name: String?
        /// They may not be the owner's.
        let outside: Bool
    }
    private(set) var unsent: [Unsent] = []

    /// Puts words that did not go out back into their field, or beside it. True when they stand in the field.
    @discardableResult
    func giveBack(_ words: String, to target: Target, name: String? = nil, outside: Bool = false, canName: Bool = true) -> Bool {
        if self[target].isEmpty, !outside, name == nil || canName {
            self[target] = words
            return true
        }
        if !unsent.contains(where: { $0.target == target && $0.words == words && $0.name == name && $0.outside == outside }) {
            unsent.append(Unsent(target: target, words: words, name: name, outside: outside))
        }
        return false
    }

    /// The owner sends it again or lets it go. Nil when that was done already.
    @discardableResult
    func take(_ one: Unsent) -> Unsent? {
        guard let at = unsent.firstIndex(of: one) else { return nil }
        return unsent.remove(at: at)
    }

    subscript(_ target: Target) -> String {
        get { text[target] ?? "" }
        set { text[target] = newValue.isEmpty ? nil : newValue }
    }

    func send(in session: String?, model: PhoneModel, selection: UUID) async {
        guard selection == model.visitSelection, session == model.openID, model.sending == nil else { return }
        let target = Target.conversation(session), words = self[target]
        self[target] = ""
        await send(words, to: target, model: model, selection: selection)
    }

    func sendAgain(_ one: Unsent, model: PhoneModel, selection: UUID) async {
        guard selection == model.visitSelection, one.target == .conversation(model.openID), model.sending == nil, take(one) != nil else { return }
        await send(one.words, to: one.target, model: model, selection: selection)
    }

    private func send(_ words: String, to target: Target, model: PhoneModel, selection: UUID) async {
        if await !model.send(words), selection == model.visitSelection { giveBack(words, to: target) }
    }
}

#if os(iOS)
import HeronInspector
import SwiftUI

/// One conversation, to read along and to go on with it. Opens over the lake.
struct ConversationView: View {
    let model: PhoneModel
    @Bindable var drafts: PhoneDrafts
    @FocusState private var typing: Bool
    @Environment(\.dismiss) private var dismiss

    private struct OpenCitation: Identifiable {
        let id = UUID()
        let source: FileCitation
        let session: String
        let selection: UUID
    }

    @State private var citation: OpenCitation?
    @State private var readingScan = false
    @State private var atEnd = true

    private var working: Bool { model.transcript?.busy == true || model.sending != nil }
    private var team: TeamChat? { model.team(model.openID) }

    private func teamPost(_ text: String) -> TeamChat.Post? {
        if let team { return team.post(text) }
        return model.transcript?.teamNotice(text, openID: model.openID)
    }
    private var worker: Worker? { model.workers.first { $0.sessionId == model.openID } }

    var body: some View {
        NavigationStack {
            ScrollViewReader { reader in
                ScrollView {
                    talk
                    Color.clear.frame(height: 1).id("end")
                        // Somebody who scrolled up to read is left there while the answer comes in.
                        .onGeometryChange(for: Bool.self) { end in
                            end.bounds(of: .scrollView).map { $0.maxY > -160 } ?? true
                        } action: { atEnd = $0 }
                }
                .defaultScrollAnchor(.bottom)
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: model.incoming) { if atEnd { reader.scrollTo("end", anchor: .bottom) } }
                .onChange(of: model.transcript?.messages.count) { withAnimation { reader.scrollTo("end", anchor: .bottom) } }
            }
            .background(Look.window)
            .foregroundStyle(Look.ink)
            .safeAreaInset(edge: .bottom, spacing: 0) { composer }
            .navigationTitle(model.transcript.map { PageWish.short($0.title) }.flatMap { $0.isEmpty ? nil : $0 } ?? (model.openID == nil ? "Ask \(model.mainName)" : "Conversation")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { typing = false; readingScan = true } label: {
                        Label("Read a scan on this iPhone", systemImage: "text.viewfinder")
                    }
                }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .modifier(Around(model: model))
        .onAppear { typing = model.openID == nil }
        .sheet(isPresented: $readingScan) { ScanReviewView() }
        .sheet(item: $citation) { selected in
            NavigationStack {
                Group {
                    if model.canShowCitation(selected.source, in: selected.session, selection: selected.selection) {
                        CitationReader(name: selected.source.fileName) {
                            try await model.citation(selected.source, in: selected.session, selection: selected.selection)
                        }
                    } else {
                        ContentUnavailableView("Source unavailable", systemImage: "doc.badge.ellipsis")
                    }
                }
                .navigationTitle("File source")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Done") { citation = nil } }
            }
            .presentationDetents([.medium, .large])
        }
    }

    private var talk: some View {
        VStack(alignment: .leading, spacing: 18) {
            ForEach(model.transcript?.lines ?? []) { line in
                if let card = line.card {
                    CallCardView(card: card, look: .chat).padding(.leading, 44)
                } else if line.mine {
                    mine(line.text)
                } else if let post = teamPost(line.text) {
                    theirs(post)
                } else {
                    theirs(line.text, line.steps)
                }
                if let session = model.transcript?.id, !line.sources.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(line.sources) { source in
                            Button {
                                citation = OpenCitation(source: source, session: session, selection: model.linkSelection)
                            } label: {
                                Label("[\(source.number)] \(source.fileName)", systemImage: "doc.text")
                                    .font(.subheadline).lineLimit(2).truncationMode(.middle)
                                    .frame(minHeight: 44)
                            }
                            .accessibilityLabel("Source \(source.number), \(source.fileName)")
                        }
                    }
                    .padding(.leading, 44)
                }
            }
            if let text = model.sending, model.transcript?.lines.last?.text != text { mine(text) }
            if working {
                if let text = model.incoming { if let post = teamPost(text) { theirs(post) } else { theirs(text, 0) } }
                HStack(spacing: 10) {
                    ProgressView()
                    Text(model.openID.flatMap { model.live[$0]?.doing } ?? team?.speaker.map { "\($0.name) has the word" } ?? "Working on it").foregroundStyle(Look.ink2).lines(1)
                }
                .font(.subheadline)
            }
            ForEach(model.needs.filter { $0.sessionId == model.openID }) { NeedCard(model: model, need: $0) }
            RuleOfferCard(model: model)
            AwayNote(model: model)
        }
        .padding(.horizontal, 20).padding(.top, 12)
    }

    private func mine(_ text: String) -> some View {
        Text(text)
            .padding(.horizontal, 16).padding(.vertical, 11)
            .foregroundStyle(Look.onAccent)
            .background(Look.accent, in: .rect(topLeadingRadius: 20, bottomLeadingRadius: 20, bottomTrailingRadius: 5, topTrailingRadius: 20))
            .frame(maxWidth: .infinity, alignment: .trailing).padding(.leading, 48)
            .accessibilityLabel("You: \(text)")
    }

    private func theirs(_ text: String, _ steps: Int) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Face(look: model.look(of: worker?.id ?? "heron"), size: 32)
            VStack(alignment: .leading, spacing: 6) {
                if steps > 0 { Text(steps == 1 ? "Did 1 thing first" : "Did \(steps) things first").font(.footnote).foregroundStyle(Look.ink2) }
                ReplyText(text: text)
            }
            .padding(.top, 4)
        }
    }

    /// What one bot said in a team's chat, with its face and name.
    private func theirs(_ post: TeamChat.Post) -> some View {
        let speaker = post.speaker(in: team?.members ?? [], mainName: model.mainName)
        return HStack(alignment: .top, spacing: 12) {
            Face(look: speaker.look ?? model.look(of: "heron"), size: 32)
            VStack(alignment: .leading, spacing: 4) {
                Text(speaker.name).font(.subheadline.weight(.semibold)) + Text(post.about.isEmpty ? "" : "  \(post.about)").font(.footnote).foregroundStyle(Look.ink2)
                ReplyText(text: post.text)
            }
            .padding(.top, 4)
        }
    }

    private var composer: some View {
        let session = model.openID, selection = model.visitSelection
        let target = PhoneDrafts.Target.conversation(session), words = drafts[target]
        return VStack(spacing: 0) {
            ForEach(drafts.unsent.filter { $0.target == target }) { one in
                UnsentCard(one: one, off: model.status != .awake || working) { Task { await drafts.sendAgain(one, model: model, selection: selection) } } discard: { drafts.take(one) }
                    .padding(.bottom, 8)
            }
            write(session, selection, target, words)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(Look.window)
    }

    private func write(_ session: String?, _ selection: UUID, _ target: PhoneDrafts.Target, _ words: String) -> some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField(team.map { "Write to \($0.names)" } ?? "Write here", text: $drafts[target], axis: .vertical)
                .lineLimit(1...6).focused($typing)
                .disabled(session == nil && model.sending != nil)
                .padding(.horizontal, 16).padding(.vertical, 12)
                .background(Look.window, in: .rect(cornerRadius: 23))
                .overlay { RoundedRectangle(cornerRadius: 23).stroke(Look.hairline) }
            if working && model.sending == nil {
                round("stop.fill", "Stop") { Task { await model.stop() } }
            }
            // A team reads along while it works.
            if !working || model.sending != nil || (team != nil && !words.isEmpty) {
                round("arrow.up", "Send") {
                    Task { await drafts.send(in: session, model: model, selection: selection) }
                }
                .disabled(words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.status != .awake || model.sending != nil)
            }
        }
    }

    private func round(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.body.weight(.bold)).foregroundStyle(Look.onAccent).frame(width: 46, height: 46).fixedPlace().background(Look.accent, in: .circle)
        }
        .accessibilityLabel(label)
    }
}

/// Words that did not go out, beside the field where something new is written already.
struct UnsentCard: View {
    let one: PhoneDrafts.Unsent
    /// Whom they are for, where the screen doesn't say it.
    var to: String?
    let off: Bool
    let send: () -> Void
    let discard: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text((one.name ?? to).map { "This did not go out to \($0)" } ?? "This did not go out").font(.subheadline.weight(.semibold))
            Text(one.words).font(.subheadline).lineLimit(4)
            if one.outside { Label("These may not be your words", systemImage: "globe").font(.footnote).foregroundStyle(Look.outside) }
            HStack(spacing: 18) {
                Button("Send again", action: send).disabled(off).frame(minHeight: 44)
                Button("Discard", role: .destructive, action: discard).frame(minHeight: 44)
            }
            .font(.subheadline.weight(.semibold))
        }
        .padding(.horizontal, 14).padding(.top, 10).frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(Look.ink).background(Look.raised, in: .rect(cornerRadius: 16))
        .accessibilityElement(children: .contain)
    }
}

/// Earlier conversations, the newest first.
struct HistoryView: View {
    let model: PhoneModel
    /// Shows the conversation with this id.
    let read: (String) -> Void

    var body: some View {
        List(model.conversations) { chat in
            Button {
                read(chat.id)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(chat.title.isEmpty ? "New conversation" : PageWish.short(chat.title)).foregroundStyle(Look.ink).lines(2)
                    Text(Date(timeIntervalSince1970: chat.updatedAt), format: .relative(presentation: .named)).font(.footnote).foregroundStyle(Look.ink2)
                }
            }
        }
        .overlay { if model.conversations.isEmpty { ContentUnavailableView("No conversations yet", systemImage: "bubble.left") } }
        .navigationTitle("Conversations").navigationBarTitleDisplayMode(.inline)
    }
}
#endif
