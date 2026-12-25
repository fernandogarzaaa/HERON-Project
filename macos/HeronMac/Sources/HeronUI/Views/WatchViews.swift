import SwiftUI
import HeronCore

/// Settings › Connections: what Heron may watch on this Mac.
struct WatchSettingsView: View {
    @Bindable var watch: WatchStore
    /// Whether Heron looks for work to offer.
    let offersOn: Bool
    @Environment(\.heronTheme) private var theme
    @Environment(\.heronURLOpener) private var urlOpener
    @State private var confirmsForget = false
    @State private var newApp = ""

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            SectionLabel("What Heron watches on this Mac")
            toggle(.apps, detail: "Which app and window is in front, and for how long.")
            toggle(.screen, detail: "The words in the window in front, read on this Mac every 30 seconds.")
            toggle(.keys, detail: "The text you type, except in password fields, terminals and remote desktops.")
            if watch.isOn {
                if !offersOn {
                    Text("Turn on “Bring me tasks to approve” above to get offers from this.").font(HeronFont.callout).foregroundStyle(theme.ink)
                }
                if watch.missingTitles {
                    permission("Heron can't read window titles until you allow it under Accessibility.", pane: "Privacy_Accessibility")
                }
                if watch.missingScreen {
                    permission("Heron can't read the screen until you allow it under Screen Recording. You may need to reopen Heron.", pane: "Privacy_ScreenCapture")
                }
                if watch.missingKeys {
                    permission("Heron can't hear the keyboard until you allow it under Input Monitoring. You may need to reopen Heron.", pane: "Privacy_ListenEvent")
                }
                HStack(spacing: Spacing.s3) {
                    if watch.isPaused {
                        Button("Resume watching") { Task { await watch.pause(.resume) } }.buttonStyle(HButtonStyle(.secondary))
                        Text("Paused").foregroundStyle(theme.ink2)
                    } else {
                        Button("Pause for an hour") { Task { await watch.pause(.minutes(60)) } }.buttonStyle(HButtonStyle(.secondary))
                        Button("Pause until I resume") { Task { await watch.pause(.untilResumed) } }.buttonStyle(HButtonStyle(.link))
                    }
                }
                excluded
            }
            if watch.isOn || (watch.settings?.held ?? 0) > 0 {
                Button("Forget everything watched…") { confirmsForget = true }.buttonStyle(HButtonStyle(.danger))
            }
            if let error = watch.error { Text(error).font(HeronFont.callout).foregroundStyle(theme.danger) }
        }
        .task { await watch.load() }
        .sheet(item: Binding(get: { watch.asking }, set: { if $0 == nil { watch.cancel() } })) { which in
            WatchConsentView(which: which, onCancel: { watch.cancel() }, onContinue: { Task { await watch.confirm() } })
        }
        .confirmationDialog("Forget everything Heron watched?", isPresented: $confirmsForget) {
            Button("Forget everything", role: .destructive) { Task { await watch.forget() } }
        } message: {
            Text("This deletes the notes and the offers made from them, and turns watching off. Conversations you started from an offer stay.")
        }
    }

    private func toggle(_ which: WatchStore.Switch, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Toggle(WatchStore.title(which), isOn: Binding(get: { watch.isOn(which) },
                                                          set: { on in Task { await watch.set(which, on) } }))
                .disabled(watch.settings == nil)
            Text(detail).font(HeronFont.callout).foregroundStyle(theme.ink2)
        }
    }

    private func permission(_ text: String, pane: String) -> some View {
        HStack(spacing: Spacing.s3) {
            Text(text).font(HeronFont.callout).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
            Button("Open System Settings") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") { urlOpener.open(url) }
            }.buttonStyle(HButtonStyle(.link))
        }
    }

    private var excluded: some View {
        let list = watch.settings?.exclude ?? []
        return VStack(alignment: .leading, spacing: Spacing.s1) {
            Text("Never watched: password managers, private browser windows, banking and health windows, and the apps you add.")
                .font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            ForEach(list, id: \.self) { id in
                HStack {
                    Text(id).foregroundStyle(theme.ink)
                    Button("Remove") { Task { await watch.setExcluded(list.filter { $0 != id }) } }.buttonStyle(HButtonStyle(.link))
                        .accessibilityLabel("Remove \(id)")
                }
            }
            HStack {
                TextField("App to leave out, by its id (com.example.app)", text: $newApp).textFieldStyle(.roundedBorder).frame(maxWidth: 320)
                Button("Add") {
                    let id = newApp.trimmingCharacters(in: .whitespaces)
                    newApp = ""
                    Task { await watch.setExcluded(list + [id]) }
                }
                .buttonStyle(HButtonStyle(.secondary)).disabled(newApp.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }
}

/// Shown each time a switch is turned on.
struct WatchConsentView: View {
    let which: WatchStore.Switch
    let onCancel: () -> Void
    let onContinue: () -> Void
    @Environment(\.heronTheme) private var theme

    private var question: String {
        switch which {
        case .apps: "Let Heron see which apps and windows you use?"
        case .screen: "Let Heron read the words on your screen?"
        case .keys: "Let Heron record what you type?"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            Text(question)
                .font(HeronFont.title2).foregroundStyle(theme.ink)
            ForEach(WatchStore.consent(which), id: \.self) { line in
                Text(line).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel", action: onCancel).buttonStyle(HButtonStyle(.secondary)).keyboardShortcut(.cancelAction)
                Button("Turn on", action: onContinue).buttonStyle(HButtonStyle(.primary)).keyboardShortcut(.defaultAction)
            }
        }
        .padding(Spacing.s6)
        .frame(width: 460)
    }
}
