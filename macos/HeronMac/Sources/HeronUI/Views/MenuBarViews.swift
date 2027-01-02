import SwiftUI
import HeronText
import AppKit
import HeronCore

/// The menu bar icon: a template image of the `ripple` avatar, drawn in code. While something waits for
/// you it gets a small dot at the top right. While Agent Link runs it gets a state dot at the bottom right: a ring while
/// the camera is watching, filled while Heron listens or speaks, none while it is paused or the screen is locked.
/// While Heron watches the apps or the screen of this Mac there is a dot at the bottom left. While you show Heron a task it is a
/// filled disc with a square cut out. It never animates.
public enum MenuBarIcon {
    public static func image(waiting: Bool, link: AgentLinkStore.Status = .off, watching: Bool = false, showing: Bool = false, agentName: String = "Heron") -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor.black.setStroke()
            NSColor.black.setFill()
            let c = NSPoint(x: rect.midX, y: rect.midY)
            for (r, w) in [(7.6, 1.1), (5.0, 1.3)] as [(CGFloat, CGFloat)] {
                let ring = NSBezierPath(ovalIn: NSRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
                ring.lineWidth = w
                ring.stroke()
            }
            NSBezierPath(ovalIn: NSRect(x: c.x - 2.3, y: c.y - 2.3, width: 4.6, height: 4.6)).fill()
            if showing {
                NSBezierPath(ovalIn: NSRect(x: c.x - 8, y: c.y - 8, width: 16, height: 16)).fill()
                NSGraphicsContext.current?.compositingOperation = .clear
                NSBezierPath(rect: NSRect(x: c.x - 2.8, y: c.y - 2.8, width: 5.6, height: 5.6)).fill()
                NSGraphicsContext.current?.compositingOperation = .sourceOver
            }
            if waiting {
                let dot = NSRect(x: rect.maxX - 6, y: rect.maxY - 6, width: 6, height: 6)
                // Knock out a ring around the dot so it reads against the rings behind it.
                NSGraphicsContext.current?.compositingOperation = .clear
                NSBezierPath(ovalIn: dot.insetBy(dx: -1.4, dy: -1.4)).fill()
                NSGraphicsContext.current?.compositingOperation = .sourceOver
                NSBezierPath(ovalIn: dot).fill()
            }
            if link == .watching || link == .listening || link == .speaking {
                let dot = NSRect(x: rect.maxX - 6, y: rect.minY, width: 6, height: 6)
                NSGraphicsContext.current?.compositingOperation = .clear
                NSBezierPath(ovalIn: dot.insetBy(dx: -1.4, dy: -1.4)).fill()
                NSGraphicsContext.current?.compositingOperation = .sourceOver
                if link == .watching {
                    let ring = NSBezierPath(ovalIn: dot.insetBy(dx: 0.6, dy: 0.6))
                    ring.lineWidth = 1.2
                    ring.stroke()
                } else {
                    NSBezierPath(ovalIn: dot).fill()
                }
            }
            if watching {
                let dot = NSRect(x: rect.minX, y: rect.minY, width: 5, height: 5)
                NSGraphicsContext.current?.compositingOperation = .clear
                NSBezierPath(ovalIn: dot.insetBy(dx: -1.4, dy: -1.4)).fill()
                NSGraphicsContext.current?.compositingOperation = .sourceOver
                NSBezierPath(ovalIn: dot).fill()
            }
            return true
        }
        image.isTemplate = true
        let linkWords: String
        switch link {
        case .watching: linkWords = ", Agent Link watching"
        case .listening: linkWords = ", Agent Link listening"
        case .speaking: linkWords = ", Agent Link speaking"
        case .off, .paused, .locked, .steppingAside: linkWords = ""
        }
        image.accessibilityDescription = agentName + (waiting ? ", waiting for you" : "") + linkWords + (watching ? ", watching this Mac" : "") + (showing ? ", recording the task you show" : "")
        return image
    }
}

/// The menu bar panel, 320 pt wide (`.menuBarExtraStyle(.window)`): status, what waits for you, the next
/// event, actions, and the quit line.
public struct MenuBarContent: View {
    @Bindable var model: AppModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    public init(model: AppModel) { self.model = model }

    public var body: some View {
        HeronThemed(preferences: model.preferences) { Panel(model: model, openMain: openMain, openSettings: { openSettings() }) }
            .modifier(AsksBeforeOpeningLinks(opener: model.urlOpener))
            .environment(\.agentFaces, model.looks.shown)
    }

    private func openMain() {
        NSApp.activate(ignoringOtherApps: true)
        openWindow(id: "main")
    }
}

enum MenuBarWords {
    /// The header as one sentence for VoiceOver: the lines the panel shows, not only the avatar's state.
    @MainActor static func header(_ model: AppModel) -> String {
        var lines = [AvatarLook.accessibilityLabel(name: model.agentName, state: model.avatar.state), status(model)]
        if let line = model.voice.outsideLine { lines.append(line) }
        if model.keepWorking.isHoldingAwake { lines.append(awake) }
        if model.link.isOn {
            lines.append(link(model))
            if let muted = model.link.mutedLine { lines.append(muted) }
        }
        return lines.joined(separator: ". ")
    }

    @MainActor static func status(_ model: AppModel) -> String {
        model.voice.microphoneIsOn ? "\(model.statusLine) · Microphone on" : model.statusLine
    }
    @MainActor static func link(_ model: AppModel) -> String { "Agent Link · \(model.link.statusText)" }
    static let awake = "Keeping this Mac awake"
}

private struct Panel: View {
    @Bindable var model: AppModel
    let openMain: () -> Void
    let openSettings: () -> Void
    @Environment(\.heronTheme) private var theme

    private var waiting: [(id: String, title: String, open: () -> Void)] {
        let parked = model.approvals.parked.map { p in (id: "p\(p.id)", title: p.summary, open: { model.review(parked: p.id); openMain() }) }
        // The open conversation's question is kept there, not in the feed.
        let here = model.chat.liveApproval.map { r in [(id: r.id, title: r.summary, open: { model.go(.chat); openMain() })] } ?? []
        let live = model.approvals.live.map { r in (id: r.id, title: r.summary, open: { model.review(live: r); openMain() }) }
        return Array((here + live + parked).prefix(3))
    }

    /// The core serves only events in the next day, so one whose time isn't a date ("tomorrow 10:00") is still ahead.
    private var nextEvent: CalendarEvent? { model.today.summary?.events.first { ($0.start ?? .distantFuture) >= Date() } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Spacing.s3) {
                AvatarView(style: model.preferences.avatarStyle, state: model.avatar.state, name: model.agentName, size: 36,
                           image: model.preferences.avatarStyle == .image ? DisplayPreferences.avatarImage() : nil)
                VStack(alignment: .leading, spacing: 1) {
                    Text(model.agentName).font(HeronFont.title3).foregroundStyle(theme.ink)
                    Text(MenuBarWords.status(model))
                        .font(HeronFont.sub).foregroundStyle(model.voice.microphoneIsOn ? theme.danger : theme.ink2)
                    if let line = model.voice.outsideLine {
                        Text(line).font(HeronFont.sub).foregroundStyle(theme.outside)
                    }
                    if model.keepWorking.isHoldingAwake {
                        Text(MenuBarWords.awake).font(HeronFont.sub).foregroundStyle(theme.ink2)
                    }
                    if model.link.isOn {
                        Text(MenuBarWords.link(model)).font(HeronFont.sub).foregroundStyle(theme.ink2)
                        if let muted = model.link.mutedLine {
                            Text(muted).font(HeronFont.sub).foregroundStyle(theme.ink3)
                        }
                    }
                }
                Spacer()
            }
            .padding(Spacing.s4)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(MenuBarWords.header(model))

            if !waiting.isEmpty {
                RowDivider()
                VStack(alignment: .leading, spacing: Spacing.s2) {
                    SectionLabel("Waiting for you")
                    ForEach(waiting, id: \.id) { item in
                        HStack {
                            Circle().fill(theme.waitingMark).frame(width: 8, height: 8).accessibilityHidden(true)
                            Text(item.title).lineLimit(1).foregroundStyle(theme.ink)
                            Spacer()
                            Button("Review", action: item.open).buttonStyle(HButtonStyle(.link))
                                .disabled(model.practice.isActive)
                        }
                    }
                }.padding(Spacing.s4)
            }
            if let next = nextEvent {
                RowDivider()
                VStack(alignment: .leading, spacing: Spacing.s1) {
                    SectionLabel("Next")
                    Text("\(Fmt.time(of: next))  \(next.title)").foregroundStyle(theme.ink).monospacedDigit()
                }.padding(Spacing.s4)
            }
            RowDivider()
            VStack(alignment: .leading, spacing: Spacing.s1) {
                if model.show.isShowing {
                    action("Stop showing (\(model.show.clockText))", symbol: "stop.circle") { Task { await model.show.stop() }; model.go(.shown); openMain() }
                }
                if model.link.isOn { agentLinkActions }
                if model.practice.isActive {
                    Text("Finish practice to start another conversation.")
                        .font(HeronFont.foot).foregroundStyle(theme.ink2)
                } else {
                    action("Prep my day", symbol: "sun.max") { Task { await model.prepMyDay() }; openMain() }
                    action("New conversation", symbol: "square.and.pencil", shortcut: "⌘N") { model.newConversation(); openMain() }
                    if !model.show.isShowing { action("Show \(model.agentName) a task", symbol: "hand.point.up.left") { model.go(.shown); openMain() } }
                }
                action("Open Heron", symbol: "macwindow") { openMain() }
                action(model.paused ? "Resume Heron" : "Pause Heron", symbol: "pause.circle") { Task { await model.setPaused(!model.paused) } }
            }.padding(Spacing.s2)
            RowDivider()
            VStack(alignment: .leading, spacing: Spacing.s1) {
                action("Settings…", symbol: "gearshape", shortcut: "⌘,") { openSettings() }
                action("Quit Heron", symbol: "power", shortcut: "⌘Q") { NSApp.terminate(nil) }
                Text("Quitting stops schedules and the phone connection.").font(HeronFont.foot).foregroundStyle(theme.ink3).padding(.horizontal, Spacing.s3)
            }.padding(Spacing.s2)
        }
        .frame(width: HeronText.room(340))
        .background(theme.surface)
        .task { await model.today.load(); await model.approvals.load() }
    }

    /// Pause Agent Link and Not now: the first lines of the actions while Agent Link is on.
    @ViewBuilder private var agentLinkActions: some View {
        let link = model.link
        action(link.isPaused ? "Resume Agent Link" : "Pause Agent Link", symbol: link.isPaused ? "play.circle" : "eye.slash") {
            Task { await link.setPaused(!link.isPaused) }
        }
        if let error = link.pauseError {
            Text(error).font(HeronFont.foot).foregroundStyle(theme.danger)
            action("Retry pause sync", symbol: "arrow.clockwise") { Task { await link.tellCoreAboutPause() } }
        }
        if let error = link.muteError {
            Text(error).font(HeronFont.foot).foregroundStyle(theme.danger)
        }
        if link.mutedLine == nil {
            action("Not now", symbol: "bell.slash") { Task { await link.notNow() } }
                .disabled(link.isUpdatingMute)
        } else {
            action("Unmute alerts", symbol: "bell") { Task { await link.clearNotNow() } }
                .disabled(link.isUpdatingMute)
        }
    }

    private func action(_ title: String, symbol: String, shortcut: String? = nil, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            HStack(spacing: Spacing.s2) {
                Image(systemName: symbol).foregroundStyle(theme.ink2).frame(width: 18)
                Text(title).foregroundStyle(theme.ink)
                Spacer()
                if let shortcut { Text(shortcut).font(HeronFont.sub).foregroundStyle(theme.ink3) }
            }
            .padding(.horizontal, Spacing.s3).padding(.vertical, 5).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
