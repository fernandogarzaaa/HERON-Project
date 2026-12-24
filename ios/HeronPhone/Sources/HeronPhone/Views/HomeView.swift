#if os(iOS)
import SwiftUI

/// Talking with Heron. A new conversation opens on the lake and what matters today.
struct HomeView: View {
    let model: PhoneModel
    @Binding var showsComputers: Bool
    let showNeeds: () -> Void
    @State private var words = ""
    @State private var showsHistory = false
    @FocusState private var typing: Bool

    private var working: Bool { model.transcript?.busy == true || model.sending != nil }

    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if model.openID == nil && model.sending == nil { welcome } else { talk }
                    Color.clear.frame(height: 1).id("end")
                }
            }
            .ignoresSafeArea(edges: model.openID == nil && model.sending == nil ? .top : [])
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: model.incoming) { reader.scrollTo("end", anchor: .bottom) }
            .onChange(of: model.transcript?.messages.count) { withAnimation { reader.scrollTo("end", anchor: .bottom) } }
        }
        .background(Look.window)
        .foregroundStyle(Look.ink)
        .safeAreaInset(edge: .bottom, spacing: 0) { composer }
        .safeAreaInset(edge: .top, spacing: 0) { if model.openID != nil || model.sending != nil { bar } }
        .sheet(isPresented: $showsHistory) { HistoryView(model: model) }
    }

    // MARK: A new conversation

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 18) {
            LakeView(waiting: !model.needs.isEmpty)
                .frame(height: 300)
                .overlay(alignment: .bottomTrailing) {
                    Button { showsComputers = true } label: { StatusPill(model: model) }.padding(14)
                        .accessibilityHint("Shows your computers")
                }
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(greeting).font(Look.title)
                    Text("Here is what matters today.").foregroundStyle(Look.ink2)
                }
                AwayNote(model: model)
                if model.status == .awake { brief }
            }
            .padding(.horizontal, 20)
        }
    }

    private var greeting: String {
        switch Calendar.current.component(.hour, from: .now) {
        case 5..<12: "Good morning."
        case 12..<18: "Good afternoon."
        default: "Good evening."
        }
    }

    private var brief: some View {
        VStack(alignment: .leading, spacing: 16) {
            if !model.needs.isEmpty {
                Button(action: showNeeds) {
                    fact("exclamationmark.circle", Look.waiting, model.needs.count == 1 ? "1 thing needs your answer" : "\(model.needs.count) things need your answer", model.needs.map(\.summary).prefix(2).joined(separator: ", "))
                }
            }
            ForEach(Array(model.today.events.prefix(2).enumerated()), id: \.offset) { _, event in
                fact("calendar", Look.accent, event.title, event.start.map { Date(timeIntervalSince1970: $0).formatted(date: .omitted, time: .shortened) } ?? "Today")
            }
            ForEach(model.today.dueTasks.prefix(3), id: \.id) { task in
                fact("checklist", task.overdue ? Look.danger : Look.accent, task.title, task.overdue ? "Overdue" : "Due today")
            }
            if model.today.newMail > 0 { fact("envelope", Look.accent, model.today.newMail == 1 ? "1 new email" : "\(model.today.newMail) new emails", "Since yesterday") }
            if model.needs.isEmpty && model.today.events.isEmpty && model.today.dueTasks.isEmpty && model.today.newMail == 0 {
                fact("checkmark", Look.ok, "Nothing is waiting", "Ask me for something, or give me a job.")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(Look.raised, in: .rect(cornerRadius: 20))
    }

    private func fact(_ symbol: String, _ color: Color, _ title: String, _ more: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol).foregroundStyle(color).frame(width: 24).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.semibold).foregroundStyle(Look.ink)
                if !more.isEmpty { Text(more).font(.subheadline).foregroundStyle(Look.ink2).lineLimit(2) }
            }
            .multilineTextAlignment(.leading)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: A conversation

    private var bar: some View {
        HStack {
            Button { Task { await model.open(nil) } } label: { Image(systemName: "chevron.left").frame(width: 44, height: 44) }.accessibilityLabel("Back to today")
            Spacer()
            Text(model.transcript.map(\.title).flatMap { $0.isEmpty ? nil : $0 } ?? "Heron").font(.headline).lineLimit(1)
            Spacer()
            Button { showsHistory = true } label: { Image(systemName: "clock").frame(width: 44, height: 44) }.accessibilityLabel("Earlier conversations")
        }
        .padding(.horizontal, 6)
        .background(Look.window)
    }

    private var talk: some View {
        VStack(alignment: .leading, spacing: 18) {
            ForEach(model.transcript?.lines ?? []) { line in
                if line.mine { mine(line.text) } else { theirs(line.text, line.steps) }
            }
            if let text = model.sending, model.transcript?.lines.last?.text != text { mine(text) }
            if working {
                if let text = model.incoming { theirs(text, 0) }
                HStack(spacing: 10) {
                    ProgressView()
                    Text(model.openID.flatMap { model.live[$0]?.doing } ?? "Working on it").foregroundStyle(Look.ink2).lineLimit(1)
                }
                .font(.subheadline)
            }
            ForEach(model.needs.filter { $0.sessionId == model.openID }) { NeedCard(model: model, need: $0) }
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
            AvatarView(state: .talking, size: 30)
            VStack(alignment: .leading, spacing: 6) {
                if steps > 0 { Text(steps == 1 ? "Did 1 thing first" : "Did \(steps) things first").font(.footnote).foregroundStyle(Look.ink2) }
                ReplyText(text: text)
            }
            .padding(.top, 4)
        }
    }

    // MARK: Writing

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 10) {
            if model.openID == nil {
                Button { showsHistory = true } label: { Image(systemName: "clock").font(.title3).frame(width: 44, height: 46) }.accessibilityLabel("Earlier conversations")
            }
            TextField("Message Heron", text: $words, axis: .vertical)
                .lineLimit(1...6).focused($typing)
                .padding(.horizontal, 16).padding(.vertical, 12)
                .background(Look.window, in: .rect(cornerRadius: 23))
                .overlay { RoundedRectangle(cornerRadius: 23).stroke(Look.hairline) }
            if working && model.sending == nil {
                round("stop.fill", "Stop") { Task { await model.stop() } }
            } else {
                round("arrow.up", "Send", action: send).disabled(words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.status != .awake || model.sending != nil)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(Look.window)
    }

    private func round(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.body.weight(.bold)).foregroundStyle(Look.onAccent).frame(width: 46, height: 46).background(Look.accent, in: .circle)
        }
        .accessibilityLabel(label)
    }

    private func send() {
        let text = words
        words = ""
        Task {
            // Words that did not go out come back, unless something new was typed.
            if await !model.send(text), words.isEmpty { words = text }
        }
    }
}

/// Earlier conversations, the newest first.
struct HistoryView: View {
    let model: PhoneModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(model.conversations) { chat in
                Button {
                    dismiss()
                    Task { await model.open(chat.id) }
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(chat.title.isEmpty ? "New conversation" : chat.title).foregroundStyle(Look.ink).lineLimit(2)
                        Text(Date(timeIntervalSince1970: chat.updatedAt), format: .relative(presentation: .named)).font(.footnote).foregroundStyle(Look.ink2)
                    }
                }
            }
            .overlay { if model.conversations.isEmpty { ContentUnavailableView("No conversations yet", systemImage: "bubble.left") } }
            .navigationTitle("Conversations").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}
#endif
