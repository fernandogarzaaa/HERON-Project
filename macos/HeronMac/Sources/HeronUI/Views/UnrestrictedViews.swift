import SwiftUI
import HeronCore

/// The words for unrestricted mode, in Settings, in its banner and in the toolbar. Public so tests check them directly.
public enum UnrestrictedCopy {
    public static let title = "Unrestricted"
    public static let banner = "Unrestricted mode is on. Heron acts almost always without asking, and its commands run without the sandbox."

    /// Whether the window's red line is shown.
    public static func showsBanner(unrestricted: Bool?) -> Bool { unrestricted == true }

    /// The banner's words. Remaining time is shown only when the computer said when the mode ends.
    public static func bannerText(until: Date? = nil, now: Date = .now) -> String {
        guard let until else { return banner }
        let left = until.timeIntervalSince(now)
        if left <= 0 { return banner }
        return "\(banner) \(remaining(left)) left."
    }

    static func remaining(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded(.down))
        let hours = total / 3600, minutes = (total % 3600) / 60
        if hours > 0 { return minutes > 0 ? "\(hours) h \(minutes) min" : "\(hours) h" }
        if minutes > 0 { return "\(minutes) min" }
        return "less than a minute"
    }
    public static let off = "Heron does what a task needs without asking you, except paying and signing in with a saved login. Its commands run without the sandbox. Only for conversations you type on this Mac."
    /// Under the permission modes, which still show the one chosen before.
    public static func underneath(_ mode: String) -> String {
        "Unrestricted mode is on, so “\(mode)” counts only for your phone, chat apps, scheduled jobs and spoken requests. Choose a mode to end unrestricted mode."
    }
    public static let on = "On since you turned it on here. In conversations you type on this Mac, Heron asks only before paying, signing in with a saved login and a few other things, and commands run without the sandbox. Choosing a permission mode above ends it."

    static let unconfirmed = "Couldn't confirm that unrestricted mode ended."

    static func status(_ text: String, window: UnrestrictedMode?) -> String {
        guard let end = window?.activeUntil else { return text }
        return "\(text) Scheduled to end \(end.formatted(date: .abbreviated, time: .standard))."
    }

    /// What the owner reads before turning it on.
    public static let changes = [
        "Commands can read, change and delete everything your Mac account can, and reach any address. That includes keys and passwords in files, and Heron's own data and settings.",
        "Heron sends, publishes, installs and deletes without asking you first.",
        "A web page or an email that Heron reads could trick it into doing harm, and nothing would stop to ask you. This is the biggest risk.",
        "Undo covers files Heron changed with its own tools and in your working folder. It can't bring back everything a command changed, or anything that was sent.",
        "Turning the mode off doesn't undo what commands changed while it was on, such as settings or programs that start by themselves.",
    ]

    /// What stays, so nobody expects more or less than the mode gives.
    public static let stays = [
        "macOS still asks for its own permissions, such as the camera, your calendar or another app.",
        "Wiping a disk or your home folder stays blocked, and your “never” and “ask me first” rules still count.",
        "Heron still asks before it presses a buy or pay button it recognizes, or signs in with a login you saved.",
        "Heron still asks before it looks through the camera, or changes its own character or its limits.",
        "Your phone, chat apps, scheduled jobs, spoken requests and bots with their own limits keep the usual rules.",
        "The activity log records everything as before.",
    ]
    public static let understood = "I understand, and I have a backup of what matters"
    public static let reason = "turn on unrestricted mode"
}

struct UnrestrictedSection: View {
    @Bindable var model: AppModel
    @State private var showsExplanation = false
    @Environment(\.heronTheme) private var theme

    var body: some View {
        let store = model.settings
        VStack(alignment: .leading, spacing: Spacing.s2) {
            SectionLabel("Unrestricted mode")
            HStack(alignment: .top, spacing: Spacing.s3) {
                Image(systemName: store.unrestricted ? "exclamationmark.shield.fill" : "shield.slash")
                    .foregroundStyle(store.unrestricted ? theme.danger : theme.ink2)
                Text(store.unrestricted ? UnrestrictedCopy.status(UnrestrictedCopy.on, window: store.unrestrictedMode) : UnrestrictedCopy.off)
                    .foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: Spacing.s3)
                if store.unrestricted {
                    Button("Turn off") { Task { await model.endUnrestricted() } }.buttonStyle(HButtonStyle(.primary))
                        .accessibilityLabel("Turn off unrestricted mode")
                } else {
                    Button("Turn on…") { showsExplanation = true }.buttonStyle(HButtonStyle(.secondary))
                        .disabled(store.settings == nil).accessibilityLabel("Turn on unrestricted mode")
                }
            }
            .padding(Spacing.s3).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(store.unrestricted ? theme.dangerSoft : theme.raised))
            if model.unrestrictedCheckFailed {
                HStack {
                    Text(UnrestrictedCopy.unconfirmed).font(HeronFont.callout).foregroundStyle(theme.danger)
                    Button("Retry") { Task { await model.refreshState() } }.buttonStyle(HButtonStyle(.link))
                }
            }
            if let message = store.unrestrictedError {
                Text(message).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
            }
        }
        .sheet(isPresented: $showsExplanation) {
            UnrestrictedConfirmView(onCancel: { showsExplanation = false }, onConfirm: {
                showsExplanation = false
                Task {
                    await store.turnOnUnrestricted()
                    await model.refreshState()
                }
            })
        }
    }
}

/// What "Turn on…" opens. It changes nothing until the owner ticks the box, presses the button and then confirms with
/// Touch ID or the Mac's password. Esc cancels, and Return does nothing.
struct UnrestrictedConfirmView: View {
    let onCancel: () -> Void
    let onConfirm: () -> Void
    @State private var understood = false
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            Text("Turn on unrestricted mode?").font(HeronFont.title2).foregroundStyle(theme.ink).accessibilityAddTraits(.isHeader)
            list("What changes", UnrestrictedCopy.changes, symbol: "exclamationmark.triangle", tint: theme.danger)
            list("What stays", UnrestrictedCopy.stays, symbol: "checkmark", tint: theme.ok)
            Toggle(UnrestrictedCopy.understood, isOn: $understood).toggleStyle(.checkbox)
            HStack {
                Spacer()
                Button("Cancel", action: onCancel).buttonStyle(HButtonStyle(.secondary)).keyboardShortcut(.cancelAction)
                Button("Turn on unrestricted mode", action: onConfirm).buttonStyle(HButtonStyle(.danger)).disabled(!understood)
            }
        }
        .padding(Spacing.s5).frame(width: 540)
        .background(theme.surface)
    }

    private func list(_ title: String, _ lines: [String], symbol: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            SectionLabel(title)
            ForEach(lines, id: \.self) { line in
                HStack(alignment: .firstTextBaseline, spacing: Spacing.s2) {
                    Image(systemName: symbol).foregroundStyle(tint).accessibilityHidden(true)
                    Text(line).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}
