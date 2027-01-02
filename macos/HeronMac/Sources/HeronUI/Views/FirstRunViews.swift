import SwiftUI
import AppKit
import HeronCore
import HeronText

// MARK: Chrome

/// How far the guide is: one mark a step, and the step's name. A re-run from Settings adds "Close setup".
struct FirstRunStepBar: View {
    let current: FirstRunStore.Step
    var onClose: (() -> Void)?
    @Environment(\.heronTheme) private var theme

    var body: some View {
        let steps = FirstRunStore.Step.allCases
        HStack(spacing: Spacing.s2) {
            HStack(spacing: Spacing.s2) {
                ForEach(steps, id: \.rawValue) { step in
                    Capsule().fill(step.rawValue <= current.rawValue ? theme.accent : theme.hairline).frame(width: 24, height: 7)
                }
                Text(current.title).font(HeronFont.callout).foregroundStyle(theme.ink2).padding(.leading, Spacing.s1)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Step \(current.rawValue + 1) of \(steps.count): \(current.title)")
            Spacer(minLength: Spacing.s2)
            if let onClose { Button("Close setup", action: onClose).buttonStyle(HButtonStyle(.link)) }
        }
        .padding(.horizontal, Spacing.s6).padding(.top, Spacing.s5)
    }
}

// MARK: The risk notice

/// The sandbox status card above the risk text: green on, red off (heron-mac-visual.md, D8).
struct SandboxStatusCard: View {
    let on: Bool
    @Environment(\.heronTheme) private var theme

    var body: some View {
        HStack(alignment: .top, spacing: Spacing.s3) {
            Image(systemName: on ? "lock.shield" : "exclamationmark.triangle")
                .font(HeronFont.plain(.title2)).foregroundStyle(on ? theme.ok : theme.danger).frame(width: 28)
            if on {
                (Text("Sandbox is on. ").fontWeight(.semibold) + Text("Commands and CLI models run inside the macOS sandbox. They can read your working folder, and nothing outside it unless you allow it."))
                    .foregroundStyle(theme.ink)
            } else {
                (Text("Sandbox is off. ").fontWeight(.semibold) + Text("The macOS sandbox didn't start, so Heron won't run shell commands or CLI models. You can still accept this notice. Settings › Permissions shows the cause."))
                    .foregroundStyle(theme.ink)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(Spacing.s4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(on ? theme.okSoft : theme.dangerSoft))
        .accessibilityElement(children: .combine)
    }
}

/// The risk notice (a page of the guide, and the sheet shown after an update). The text is shown exactly as served and
/// never rewritten.
public struct RiskNoticeScreen: View {
    public enum Style: Sendable { case firstRun, sheet }

    let notice: RiskNotice
    let sandboxOn: Bool
    let noticeUpdated: Bool
    /// Why the last Accept did not go through.
    let problem: String?
    @Binding var accepted: Bool
    let style: Style
    let avatarStyle: AvatarStyle
    let onAccept: () -> Void
    let onQuit: () -> Void
    var onClose: (() -> Void)?

    @Environment(\.heronTheme) private var theme

    /// The tallest the risk box gets before its text scrolls.
    static let riskBoxMaxHeight: CGFloat = 230

    public init(notice: RiskNotice, sandboxOn: Bool, noticeUpdated: Bool = false, problem: String? = nil, accepted: Binding<Bool>,
                style: Style = .firstRun, avatarStyle: AvatarStyle = .ripple,
                onAccept: @escaping () -> Void = {}, onQuit: @escaping () -> Void = {}, onClose: (() -> Void)? = nil) {
        self.notice = notice
        self.sandboxOn = sandboxOn
        self.noticeUpdated = noticeUpdated
        self.problem = problem
        self._accepted = accepted
        self.style = style
        self.avatarStyle = avatarStyle
        self.onAccept = onAccept
        self.onQuit = onQuit
        self.onClose = onClose
    }

    public var body: some View {
        VStack(spacing: 0) {
            if style == .firstRun { FirstRunStepBar(current: .risks, onClose: onClose) }
            VStack(alignment: .leading, spacing: Spacing.s4) {
                hero
                SandboxStatusCard(on: sandboxOn)
                if noticeUpdated {
                    Text("The risk notice was updated. Please read the new version.")
                        .foregroundStyle(theme.waiting).font(HeronFont.body.weight(.medium))
                        .padding(Spacing.s3).frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(theme.waitingSoft))
                }
                VStack(alignment: .leading, spacing: Spacing.s2) {
                    HStack(alignment: .firstTextBaseline) {
                        SectionLabel("Known risks")
                        Spacer()
                        Text("Version \(notice.version) · from the risk register built into this copy of Heron")
                            .font(HeronFont.sub).foregroundStyle(theme.ink3)
                    }
                    // As tall as the text, up to 230 pt, and a scroll view only when the text is taller (item 41b).
                    HScroll(maxHeight: Self.riskBoxMaxHeight) { MarkdownText(markdown: notice.text).padding(Spacing.s4) }
                        .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(theme.surface))
                        .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).stroke(theme.cardBorder, lineWidth: theme.cardBorderWidth))
                        .clipShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
                        .accessibilityLabel("Known risks, version \(notice.version)")
                }
                if let problem { Text(problem).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true) }
                HCheckbox(isOn: $accepted, label: "I've read these risks and accept them on this Mac")
                footer
            }
            .padding(.horizontal, style == .firstRun ? Spacing.s6 : Spacing.s8)
            .padding(.top, style == .firstRun ? Spacing.s4 : Spacing.s6)
            .padding(.bottom, Spacing.s5)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .background(theme.window)
    }

    private var hero: some View {
        HStack(alignment: .center, spacing: Spacing.s4) {
            // In the guide Heron itself stands beside the panel.
            if style == .sheet { AvatarView(style: avatarStyle, state: .idle, name: "Heron", size: 64) }
            VStack(alignment: .leading, spacing: Spacing.s1) {
                Text(style == .sheet ? "The risk notice has changed" : "Before you start")
                    .font(HeronFont.large).foregroundStyle(theme.ink).accessibilityAddTraits(.isHeader)
                Text("Heron is a research preview. It can read and change files in your folder, run commands, and use the accounts you connect. Read what that means for you, then accept to continue.")
                    .foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// No default button: Return must not accept the risks.
    private var footer: some View {
        HStack {
            Button("Quit Heron", action: onQuit).buttonStyle(HButtonStyle(.secondary))
            Spacer()
            Text("Research preview").font(HeronFont.sub).foregroundStyle(theme.ink3)
            Button("Accept and continue", action: onAccept)
                .buttonStyle(HButtonStyle(.primary)).disabled(!accepted)
        }
    }
}

// MARK: Connect an AI

struct ProviderRows: View {
    let providers: [ProviderStatus]
    let recommendedID: String?
    @Binding var selection: String?
    var onAcceptUntested: (ProviderStatus) -> Void = { _ in }
    let installer: InstallStore
    let signIn: ProviderSignInStore
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(providers.enumerated()), id: \.element.id) { index, p in
                if index > 0 { Divider().overlay(theme.hairline) }
                row(p)
            }
        }
        .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(theme.surface))
        .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).stroke(theme.cardBorder, lineWidth: theme.cardBorderWidth))
        .clipShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
    }

    private func row(_ p: ProviderStatus) -> some View {
        HStack(alignment: .top, spacing: Spacing.s3) {
            Button { if p.isSelectable { selection = p.id } } label: { HRadioMark(selected: selection == p.id).padding(.top, 2) }
                .buttonStyle(.plain).disabled(!p.isSelectable)
                .accessibilityLabel("Use \(p.displayName)")
                .accessibilityAddTraits(selection == p.id ? .isSelected : [])
            VStack(alignment: .leading, spacing: Spacing.s1) {
                HStack(spacing: Spacing.s2) {
                    Text(p.displayName).font(HeronFont.body.weight(.semibold)).foregroundStyle(theme.ink)
                    tag(p)
                    if p.id == recommendedID { HTag("Recommended", tone: .accent) }
                }
                Text(p.detailText).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                ProviderSignInSteps(provider: p, store: signIn).padding(.top, Spacing.s1)
            }
            Spacer(minLength: 0)
            action(p)
        }
        .padding(.horizontal, Spacing.s4).padding(.vertical, 10)
    }

    @ViewBuilder private func tag(_ p: ProviderStatus) -> some View {
        switch p.rowState {
        case .signedIn: HTag("Signed in", tone: .ok, symbol: "checkmark")
        case .signedOut: HTag("Signed out", tone: .danger)
        case .untested: HTag("Untested version", tone: .waiting, symbol: "hand.raised")
        case .notInstalled: EmptyView()
        }
    }

    @ViewBuilder private func action(_ p: ProviderStatus) -> some View {
        switch p.rowState {
        case .signedOut where p.signsInHere:
            ProviderSignInButton(provider: p, store: signIn)
        case .signedOut:
            Button("Copy command") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(p.loginCommand, forType: .string)
            }.buttonStyle(HButtonStyle(.secondary))
        case .untested:
            Button("Use anyway…") { onAcceptUntested(p) }.buttonStyle(HButtonStyle(.secondary))
        case .notInstalled:
            if p.install != .none {
                Button(installer.waitingForPage == p.id ? "Open page again" : "Install") { installer.begin(p) }
                    .buttonStyle(HButtonStyle(.secondary)).disabled(installer.isRunning)
                    .accessibilityLabel("Install \(p.displayName)")
            }
        case .signedIn:
            EmptyView()
        }
    }
}

/// Avatar style, theme and accent pickers (Settings › Look).
struct AppearancePickers: View {
    @Bindable var preferences: DisplayPreferences
    let agentName: String
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s5) {
            VStack(alignment: .leading, spacing: Spacing.s2) {
                SectionLabel("Avatar")
                HStack(spacing: Spacing.s3) {
                    ForEach(AvatarStyle.allCases) { style in
                        let selected = preferences.avatarStyle == style
                        Button { preferences.avatarStyle = style } label: {
                            VStack(spacing: Spacing.s2) {
                                let image = style == .image ? DisplayPreferences.avatarImage() : nil
                                if style == .image, image == nil {
                                    // No picture chosen yet. The avatar itself falls back to Ripple, which would look like two of the same.
                                    Image(systemName: "photo").font(HeronFont.title2).foregroundStyle(theme.ink2)
                                        .frame(width: 44, height: 44).background(Circle().fill(theme.raised)).accessibilityHidden(true)
                                } else {
                                    AvatarView(style: style, state: .idle, name: agentName.isEmpty ? "Heron" : agentName, size: 44, image: image)
                                }
                                Text(style.title).font(HeronFont.sub).foregroundStyle(theme.ink)
                            }
                            .padding(Spacing.s3).frame(width: HeronText.room(88))
                            .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(selected ? theme.accentSoft : theme.surface))
                            .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                                .stroke(selected ? theme.accent : theme.cardBorder, lineWidth: selected ? 2 : 1))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(style.title) avatar")
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }
            VStack(alignment: .leading, spacing: Spacing.s2) {
                SectionLabel("Theme")
                HStack(spacing: Spacing.s3) {
                    ForEach(ThemeName.allCases) { name in
                        let t = HeronTheme.resolve(theme: name, accent: preferences.accentColor, isDark: theme.isDark)
                        let selected = preferences.theme == name
                        Button { preferences.theme = name } label: {
                            VStack(spacing: Spacing.s2) {
                                HStack(spacing: 0) { t.sidebar; t.surface; t.raised }.frame(width: 72, height: 28)
                                    .clipShape(RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                                Text(name.title).font(HeronFont.sub).foregroundStyle(theme.ink)
                            }
                            .padding(Spacing.s3)
                            .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                                .stroke(selected ? theme.accent : theme.hairline, lineWidth: selected ? 2 : 1))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(name.title) theme")
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }
            VStack(alignment: .leading, spacing: Spacing.s2) {
                SectionLabel("Accent colour")
                HStack(spacing: Spacing.s3) {
                    ForEach(AccentName.allCases) { accent in
                        let c = HeronTheme.resolve(theme: preferences.theme, accent: accent, isDark: theme.isDark).accent
                        let selected = preferences.accentColor == accent
                        Button { preferences.accentColor = accent } label: {
                            Circle().fill(c).frame(width: 24, height: 24)
                                .overlay(Circle().stroke(theme.ink, lineWidth: selected ? 2 : 0).padding(-3))
                                .padding(4)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(accent == .system ? "System accent" : accent.title)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }
        }
    }
}
