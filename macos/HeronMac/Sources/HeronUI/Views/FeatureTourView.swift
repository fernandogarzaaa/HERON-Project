import SwiftUI

extension AppModel {
    var canShowHelp: Bool {
        hasBootstrapped && !showsSetup && !showsWayAround && !showsFeatureTour && !practice.isActive &&
        !showsRiskNoticeSheet && chat.liveApproval == nil
    }
}

extension TourLink {
    @MainActor
    func actionTitle(in model: AppModel) -> String {
        if case .page = self, model.showsSetup { return "Finish setup and open \(title)" }
        return "Open \(title)"
    }

    @MainActor
    func unavailableReason(in model: AppModel) -> String? {
        if model.chat.liveApproval != nil { return "Review the waiting request first." }
        if model.showsRiskNoticeSheet { return "Review the safety notice first." }
        guard case .page = self else { return nil }
        if self == .page(.sessions) {
            if model.link.isLocked { return "Unlock this Mac before opening AI sessions." }
            if model.inherit.busy { return "Wait for the current session action to finish." }
        }
        if model.showsSetup && model.firstRun.step != .next {
            return "Finish setup before opening this page."
        }
        if model.practice.isActive { return "Finish practice before switching pages." }
        if model.recap.isOpen { return "Close the recap before switching pages." }
        if model.call.isConnecting { return "Wait for the call to connect." }
        if model.call.isOn && !model.call.isMinimized { return "Minimize the call before switching pages." }
        return nil
    }

    @MainActor
    func open(on model: AppModel, settings: () -> Void, window: (String) -> Void) {
        guard unavailableReason(in: model) == nil else { return }
        switch self {
        case .settings(let tab):
            model.openSettings(tab)
            settings()
        case .page(let page):
            SettingsMainAction.tour(page).perform(on: model, open: window)
        }
    }
}

struct FeatureTourButton: View {
    let model: AppModel
    @State private var showing = false

    var body: some View {
        Button { showing = true } label: {
            Label("Feature tour", systemImage: "map")
        }
        .buttonStyle(HButtonStyle(.secondary))
        .help("Choose what to turn on or leave off. The tour changes no settings.")
        .disabled(model.chat.liveApproval != nil || model.showsRiskNoticeSheet || model.showsFeatureTour)
        .modifier(FeatureTourSheet(model: model, showing: $showing))
    }
}

struct FeatureTourSheet: ViewModifier {
    let model: AppModel
    @Binding var showing: Bool
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow
    @State private var target: TourLink?

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $showing, onDismiss: openTarget) {
                FeatureTourView(model: model) { link in
                    target = link
                    showing = false
                }
            }
            .onChange(of: model.chat.liveApproval != nil || model.showsRiskNoticeSheet) { _, needsReview in
                if needsReview {
                    target = nil
                    showing = false
                }
            }
    }

    private func openTarget() {
        guard let target else { return }
        self.target = nil
        target.open(on: model, settings: { openSettings() }, window: { openWindow(id: $0) })
    }
}

struct FeatureTourView: View {
    let model: AppModel
    let close: (TourLink?) -> Void
    @State private var goal: TourGoal
    @Environment(\.heronTheme) private var theme

    init(model: AppModel, start: TourGoal = .ask, close: @escaping (TourLink?) -> Void) {
        self.model = model
        self.close = close
        _goal = State(initialValue: start)
    }

    var body: some View {
        let page = FeatureTour(model: model).page(goal)
        VStack(spacing: 0) {
            HStack(spacing: Spacing.s4) {
                VStack(alignment: .leading, spacing: Spacing.s1) {
                    Text("What would you like to do?").font(HeronFont.title).accessibilityAddTraits(.isHeader)
                    Text("Pick a goal or follow the tour. You decide what to switch on in the controls.")
                        .font(HeronFont.callout).foregroundStyle(theme.ink2)
                }
                Spacer()
                Button("Skip tour") { close(nil) }
                    .buttonStyle(HButtonStyle(.link)).keyboardShortcut(.cancelAction)
            }
            .padding(Spacing.s4)
            Divider()
            HStack(spacing: 0) {
                topics.frame(width: 224).background(theme.sidebar)
                Divider()
                VStack(spacing: 0) {
                    HScroll {
                        detail(page).padding(Spacing.s5)
                    }
                    .id(goal)
                    Divider()
                    destinations(page)
                        .padding(.horizontal, Spacing.s5)
                        .padding(.vertical, Spacing.s3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .background(theme.surface)
            }
            Divider()
            controls.padding(.horizontal, Spacing.s5).padding(.vertical, Spacing.s3)
        }
        .frame(width: 744, height: 510)
        .foregroundStyle(theme.ink)
        .background(theme.window)
    }

    private var topics: some View {
        ScrollViewReader { proxy in
            HScroll {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(TourGoal.allCases) { item in
                        if let section = item.section {
                            SectionLabel(section).padding(.leading, Spacing.s2)
                                .padding(.top, Spacing.s2).padding(.bottom, Spacing.s1)
                        }
                        Button {
                            goal = item
                        } label: {
                            HStack(spacing: Spacing.s2) {
                                Image(systemName: item.symbol).foregroundStyle(goal == item ? theme.onAccent : theme.accent)
                                    .frame(width: 20).accessibilityHidden(true)
                                Text(item.title).font(goal == item ? HeronFont.body.weight(.semibold) : HeronFont.body)
                                    .multilineTextAlignment(.leading)
                            }
                            .padding(.horizontal, Spacing.s2)
                            .padding(.vertical, 6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .foregroundStyle(goal == item ? theme.onAccent : theme.ink)
                            .background(RoundedRectangle(cornerRadius: Radius.control).fill(goal == item ? theme.accent : Color.clear))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(goal == item ? .isSelected : [])
                        .id(item)
                    }
                }
                .padding(Spacing.s2)
            }
            .onChange(of: goal, initial: true) { _, item in proxy.scrollTo(item, anchor: .center) }
        }
    }

    private func detail(_ page: TourPage) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            HStack(spacing: Spacing.s3) {
                Image(systemName: goal.symbol)
                    .font(HeronFont.plain(.title2)).foregroundStyle(theme.accent)
                    .frame(width: 40, height: 40).background(Circle().fill(theme.accentSoft))
                    .accessibilityHidden(true)
                Text(page.heading).font(HeronFont.title2).accessibilityAddTraits(.isHeader)
            }
            Text(page.choice).fixedSize(horizontal: false, vertical: true)
            Text(page.boundary).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: Spacing.s2) {
                SectionLabel("Last known on this Mac").accessibilityAddTraits(.isHeader)
                ForEach(page.readings, id: \.label) { item in
                    HStack(alignment: .firstTextBaseline) {
                        Text(item.label)
                        Spacer()
                        Text(item.value ?? "Unknown").font(HeronFont.subLabel)
                            .foregroundStyle(item.value == nil ? theme.ink2 : theme.ink)
                    }
                    .accessibilityElement(children: .combine)
                }
                if page.readings.contains(where: { $0.value == nil }) {
                    Text("Open the controls to check anything marked Unknown.").font(HeronFont.callout).foregroundStyle(theme.ink2)
                }
            }
            .padding(Spacing.s3)
            .background(RoundedRectangle(cornerRadius: Radius.card).fill(theme.window))
        }
    }

    private func destinations(_ page: TourPage) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Spacing.s4) { links(page) }.fixedSize()
                VStack(alignment: .leading, spacing: Spacing.s2) { links(page) }
            }
            if let reason = page.links.compactMap({ $0.unavailableReason(in: model) }).first {
                Text(reason).font(HeronFont.callout).foregroundStyle(theme.ink2)
            }
        }
    }

    private func links(_ page: TourPage) -> some View {
        ForEach(page.links, id: \.self) { link in
            Button { close(link) } label: {
                Label(link.actionTitle(in: model), systemImage: "arrow.up.right.square")
            }
            .buttonStyle(HButtonStyle(.link)).disabled(link.unavailableReason(in: model) != nil)
        }
    }

    private var controls: some View {
        HStack(spacing: Spacing.s3) {
            Text("Step \(goal.rawValue + 1) of \(TourGoal.allCases.count)").monospacedDigit()
            ProgressView(value: Double(goal.rawValue + 1), total: Double(TourGoal.allCases.count))
                .progressViewStyle(.linear).frame(width: 140).tint(theme.accent).accessibilityHidden(true)
            Spacer()
            Button("Back") {
                if let previous = goal.previous { goal = previous }
            }
            .buttonStyle(HButtonStyle(.secondary)).disabled(goal.previous == nil)
            Button(goal.next == nil ? "Done" : "Next") {
                if let next = goal.next { goal = next } else { close(nil) }
            }
            .buttonStyle(HButtonStyle(.primary)).keyboardShortcut(.defaultAction)
        }
    }
}
