import SwiftUI
import AppKit
import HeronCore
import HeronText

/// Every conversation, by day, beside the open one.
struct ChatHistory: View {
    @Bindable var model: AppModel
    @Environment(\.heronTheme) private var theme
    @State private var renaming: SessionSummary?
    @State private var renameDraft = ""
    @State private var deleting: SessionSummary?
    @State private var confirmingBulkDelete = false

    private var chat: ChatStore { model.chat }

    var body: some View {
        VStack(spacing: 0) {
            header
            list
            if chat.isSelecting { BulkDeleteBar(chat: chat, confirming: $confirmingBulkDelete) }
        }
        .background(theme.window)
        .alert("Rename conversation", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $renameDraft)
            Button("Rename") {
                if let s = renaming { Task { await chat.rename(s.id, to: renameDraft) } }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
        .confirmationDialog(deleting.map { "Delete “\(Self.title($0))”?" } ?? "Delete conversation?",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if let s = deleting { Task { await chat.delete(s.id) } }
                deleting = nil
            }
            Button("Cancel", role: .cancel) { deleting = nil }
        } message: {
            Text("This deletes the conversation and everything in it. It can't be undone.")
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            HStack {
                Text(Place.chat.title).font(HeronFont.title2).foregroundStyle(theme.ink).accessibilityAddTraits(.isHeader)
                Spacer()
                Button { model.newConversation() } label: { Image(systemName: "plus").frame(width: 14, height: 14) }
                    .buttonStyle(HButtonStyle(.secondary)).help("New conversation (⌘N)").accessibilityLabel("New conversation")
            }
            HSegmentBar(options: Place.chat.segments, title: \.segmentTitle, isOn: { $0 == model.selection }, pick: { model.go($0) })
        }
        .padding(.horizontal, Spacing.s4).padding(.top, Spacing.s4).padding(.bottom, Spacing.s2)
    }

    private var list: some View {
        HScroll {
            LazyVStack(alignment: .leading, spacing: 1) {
                if !chat.showsConversations && chat.heardAtDesk.isEmpty {
                    Text("Your conversations are kept here.").font(HeronFont.callout).foregroundStyle(theme.ink3).padding(Spacing.s2)
                }
                ForEach(ChatDays.groups(chat.sidebarConversations)) { group in
                    heading(group.title)
                    ForEach(group.sessions) { row($0) }
                }
                if chat.showsConversations { rest }
                // Talk and hands-free sessions are outside content. They sit apart so they never read as the owner's own work.
                if !chat.heardAtDesk.isEmpty {
                    heading(Self.heardAtDeskTitle)
                    ForEach(chat.sidebarDeskConversations) { row($0) }
                    showAll(chat.heardAtDesk.count, isOn: chat.showsAllDesk) { chat.showsAllDesk.toggle() }
                }
            }
            .padding(.horizontal, Spacing.s2).padding(.bottom, Spacing.s4)
        }
    }

    @ViewBuilder private var rest: some View {
        showAll(chat.conversations.count, isOn: chat.showsAllConversations) { chat.showsAllConversations.toggle() }
        HStack {
            Button { Task { await chat.toggleArchived() } } label: {
                Label(chat.showsArchived ? "Hide archived" : "Archived", systemImage: chat.showsArchived ? "chevron.down" : "chevron.right")
            }
            Spacer()
            Button(chat.isSelecting ? "Done" : "Select") {
                confirmingBulkDelete = false
                if chat.isSelecting { chat.endSelecting() } else { chat.beginSelecting() }
            }
            .help("Choose several conversations to delete. ⌘-click or Shift-click a row does the same.")
        }
        .buttonStyle(.plain).font(HeronFont.sub).foregroundStyle(theme.ink2)
        .padding(.horizontal, Spacing.s2).padding(.top, Spacing.s3)
        if chat.showsArchived {
            if chat.archivedSessions.isEmpty { Text("Nothing archived").font(HeronFont.sub).foregroundStyle(theme.ink3).padding(.horizontal, Spacing.s2) }
            ForEach(chat.archivedSessions) { row($0) }
        }
        if let error = chat.sessionActionError ?? chat.sessionsError {
            Text(error).font(HeronFont.sub).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true).padding(Spacing.s2)
        }
        if let summary = chat.bulkDeleteSummary {
            Text(summary).font(HeronFont.sub).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true).padding(Spacing.s2)
        }
    }

    private func heading(_ title: String) -> some View { SectionLabel(title).padding(.horizontal, Spacing.s2).padding(.top, Spacing.s3).padding(.bottom, 2) }

    /// "Show all (52)" under a list that is cut short. Select mode already lists everything.
    @ViewBuilder private func showAll(_ count: Int, isOn: Bool, toggle: @escaping () -> Void) -> some View {
        if !chat.isSelecting, count > ChatStore.sidebarLimit {
            Button(action: toggle) { Label(isOn ? "Show fewer" : "Show all (\(count))", systemImage: isOn ? "chevron.down" : "chevron.right") }
                .buttonStyle(.plain).font(HeronFont.sub).foregroundStyle(theme.ink2).padding(.horizontal, Spacing.s2).padding(.top, Spacing.s1)
        }
    }

    static func title(_ s: SessionSummary) -> String { s.title.isEmpty ? "New conversation" : s.title }

    /// The group for what Talk and the desk microphone heard.
    static let heardAtDeskTitle = "Heard at the desk"

    private func waits(_ s: SessionSummary) -> Bool {
        model.approvals.live.contains { $0.sessionID == s.id } || (chat.currentSessionID == s.id && chat.liveApproval != nil)
    }

    /// One conversation: click opens it, right-click offers Pin, Rename, Archive and Delete.
    private func row(_ s: SessionSummary) -> some View {
        let selected = chat.selectedIDs.contains(s.id), isOpen = !chat.isSelecting && chat.currentSessionID == s.id
        return ChatHistoryRow(session: s, isOpen: isOpen, marked: chat.isSelecting ? selected : nil, waits: waits(s)) { clicked(s) }
            .accessibilityAddTraits(selected || isOpen ? .isSelected : [])
            .contextMenu {
                Button(s.pinned ? "Unpin" : "Pin") { Task { await chat.setPinned(s.id, !s.pinned) } }
                Button("Rename…") { renameDraft = s.title; renaming = s }
                Button(s.archived ? "Unarchive" : "Archive") { Task { await chat.setArchived(s.id, !s.archived) } }
                Divider()
                Button("Delete…", role: .destructive) { deleting = s }
            }
    }

    /// A plain click opens. In Select mode it toggles. ⌘-click toggles and Shift-click extends from the last click, in either mode.
    private func clicked(_ s: SessionSummary) {
        let flags = NSEvent.modifierFlags
        if flags.contains(.shift) { chat.select(s.id, extend: .range) }
        else if flags.contains(.command) || chat.isSelecting { chat.select(s.id, extend: .toggle) }
        else { Task { await model.openConversation(s.id) } }
    }
}

private struct ChatHistoryRow: View {
    let session: SessionSummary
    let isOpen: Bool
    /// In Select mode, whether it is chosen.
    let marked: Bool?
    let waits: Bool
    let action: () -> Void
    @Environment(\.heronTheme) private var theme
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.s2) {
                if let marked {
                    Image(systemName: marked ? "checkmark.circle.fill" : "circle").foregroundStyle(marked ? theme.accent : theme.ink3).accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: Spacing.s1) {
                        if session.isScheduledRun { Image(systemName: "clock").font(HeronFont.sub).foregroundStyle(theme.ink3).accessibilityLabel("Scheduled run") }
                        Text(ChatHistory.title(session)).font(HeronFont.body.weight(isOpen ? .medium : .regular)).foregroundStyle(session.archived ? theme.ink3 : theme.ink).lineLimit(1)
                    }
                    Text(waits ? "Waiting for your yes" : ChatDays.when(session.updatedAt)).font(HeronFont.sub).foregroundStyle(waits ? theme.waiting : theme.ink3).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Spacing.s2).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                .fill(isOpen || marked == true ? theme.accentSoft : theme.ink.opacity(hovering ? 0.05 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(Motion.fast, value: hovering)
    }
}

/// Conversations by the day they were last used, in the order they came.
enum ChatDays {
    struct Group: Identifiable, Equatable {
        let title: String
        var sessions: [SessionSummary]
        var id: String { title }
    }

    static func groups(_ sessions: [SessionSummary], now: Date = Date(), calendar: Calendar = .current) -> [Group] {
        var groups: [Group] = []
        for s in sessions {
            let title = s.pinned ? "Pinned" : day(s.updatedAt, now: now, calendar: calendar)
            if let at = groups.firstIndex(where: { $0.title == title }) { groups[at].sessions.append(s) } else { groups.append(Group(title: title, sessions: [s])) }
        }
        return groups
    }

    private static func day(_ date: Date, now: Date, calendar: Calendar) -> String {
        if calendar.isDate(date, inSameDayAs: now) || date > now { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) { return "Yesterday" }
        return "Earlier"
    }

    /// The time for today and yesterday, else the day.
    static func when(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if day(date, now: now, calendar: calendar) != "Earlier" { return Fmt.time(date) }
        return Fmt.format(calendar.isDate(date, equalTo: now, toGranularity: .year) ? "d MMMM" : "d MMM yyyy", date)
    }
}
