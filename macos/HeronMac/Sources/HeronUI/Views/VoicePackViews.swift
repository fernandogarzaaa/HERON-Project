import SwiftUI
import HeronText
import HeronCore

/// Settings › Voice: every accent with its Download button, and Download all.
struct VoicePackList: View {
    let store: VoicePackStore
    @Environment(\.heronTheme) private var theme

    var body: some View {
        if let listing = store.listing, !listing.engines.filter(\.available).isEmpty { CloningEngines(store: store, engines: listing.engines.filter(\.available)) }
        if let listing = store.listing, listing.available {
            VStack(alignment: .leading, spacing: Spacing.s3) {
                HStack(spacing: Spacing.s2) {
                    Text("Voice packs").font(HeronFont.subLabel).foregroundStyle(theme.ink3)
                    Spacer(minLength: Spacing.s2)
                    if listing.missing > 0 || store.download(of: .all)?.state == .running {
                        VoiceDownloadControl(store: store, want: .all, title: "Download all", name: "all voices", bytes: listing.bytes)
                    }
                }
                Text(listing.missing > 0
                    ? "Heron comes with its most used voices. Download more here: they stay on this Mac and speak without the internet."
                    : "Every voice is on this Mac.")
                    .font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                VStack(spacing: 0) {
                    ForEach(listing.packs) { pack in
                        if pack.id != listing.packs.first?.id { Divider() }
                        row(pack)
                    }
                }
                if let line = store.error ?? failure(.all) { VoiceDownloadError(line: line) }
            }
        }
    }

    private func row(_ pack: VoicePack) -> some View {
        let want = VoiceWant.pack(pack.id)
        return VStack(alignment: .leading, spacing: Spacing.s1) {
            HStack(spacing: Spacing.s3) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(pack.title).font(HeronFont.body).foregroundStyle(theme.ink)
                    Text(Self.count(pack)).font(HeronFont.callout).foregroundStyle(theme.ink3)
                }
                Spacer(minLength: Spacing.s2)
                if pack.missing == 0 && store.download(of: want)?.state != .running {
                    Label("Installed", systemImage: "checkmark").font(HeronFont.callout).foregroundStyle(theme.ink2)
                } else {
                    VoiceDownloadControl(store: store, want: want, title: "Download", name: pack.title, bytes: pack.bytes)
                }
            }
            if let line = failure(want) { VoiceDownloadError(line: line) }
        }
        .padding(.vertical, Spacing.s2)
        .contextMenu { if pack.removable > 0 { Button("Remove \(pack.title)") { Task { await store.remove(want) } } } }
    }

    private func failure(_ want: VoiceWant) -> String? {
        guard let download = store.download(of: want), download.state == .failed else { return nil }
        return download.error
    }

    static func count(_ pack: VoicePack) -> String {
        let voices = pack.voices == 1 ? "1 voice" : "\(pack.voices) voices"
        guard pack.missing > 0, pack.missing < pack.voices else { return voices }
        return "\(voices), \(pack.voices - pack.missing) on this Mac"
    }
}

/// What copies a person's voice. The copying itself is done on the iPhone, where the person reads aloud.
private struct CloningEngines: View {
    let store: VoicePackStore
    let engines: [CloningEngine]
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            Text("To clone a voice").font(HeronFont.subLabel).foregroundStyle(theme.ink3)
            ForEach(engines) { engine in
                let want = VoiceWant.engine(engine.id)
                VStack(alignment: .leading, spacing: Spacing.s1) {
                    HStack(spacing: Spacing.s3) {
                        Text(engine.title).font(HeronFont.body).foregroundStyle(theme.ink)
                        Spacer(minLength: Spacing.s2)
                        if engine.installed {
                            Button("Remove") { Task { await store.remove(want) } }
                                .buttonStyle(HButtonStyle(.secondary)).disabled(store.isBusy).accessibilityLabel("Remove \(engine.title)")
                        } else { VoiceDownloadControl(store: store, want: want, title: "Download", name: engine.title, bytes: engine.bytes) }
                    }
                    Text("\(engine.about) \(engine.languages). Uses about \(engine.memory.formatted(.byteCount(style: .memory))) of memory while it speaks. \(engine.credit).")
                        .font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                    if let warning = engine.warning {
                        Label(warning, systemImage: "exclamationmark.triangle").font(HeronFont.callout).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
                    }
                    if let download = store.download(of: want), download.state == .failed, let line = download.error { VoiceDownloadError(line: line) }
                }
            }
            Text("Clone a voice in the iPhone app: open a bot, then Voice. The person reads three short texts aloud, and the first is their yes.")
                .font(HeronFont.callout).foregroundStyle(theme.ink3).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Download, then its progress with Cancel, then Try again if it failed.
struct VoiceDownloadControl: View {
    let store: VoicePackStore
    let want: VoiceWant
    let title: String
    /// What is downloaded, for VoiceOver.
    let name: String
    var bytes: Int64?
    @Environment(\.heronTheme) private var theme

    var body: some View {
        let download = store.download(of: want)
        if let download, download.state == .running {
            HStack(spacing: Spacing.s2) {
                ProgressView(value: download.fraction)
                    .frame(width: 110)
                    .accessibilityLabel("Downloading \(name)")
                Text(download.fraction, format: .percent.precision(.fractionLength(0)))
                    .font(HeronFont.callout).monospacedDigit().foregroundStyle(theme.ink2)
                    .frame(width: HeronText.room(46), alignment: .trailing)
                    .accessibilityHidden(true)
                Button("Cancel") { Task { await store.cancel() } }
                    .buttonStyle(HButtonStyle(.secondary))
                    .accessibilityLabel("Cancel downloading \(name)")
            }
        } else {
            HStack(spacing: Spacing.s2) {
                if let bytes, bytes > 0 {
                    Text(bytes, format: .byteCount(style: .file)).font(HeronFont.callout).foregroundStyle(theme.ink3)
                }
                Button { Task { await store.start(want) } } label: {
                    Label(download?.state == .failed ? "Try again" : title, systemImage: "arrow.down.circle")
                }
                .buttonStyle(HButtonStyle(.secondary))
                .disabled(store.isBusy)
                .accessibilityLabel(download?.state == .failed ? "Try again to download \(name)" : "\(title), \(name)")
            }
        }
    }
}

private struct VoiceDownloadError: View {
    let line: String
    @Environment(\.heronTheme) private var theme

    var body: some View {
        Text(line).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
    }
}

/// Under the voice picker, when the voice that is chosen is not on this Mac.
struct MissingVoiceNote: View {
    let missing: VoiceChoice
    /// Nil where nothing can be downloaded.
    let packs: VoicePackStore?
    @Environment(\.heronTheme) private var theme

    /// Only Kokoro's voices are downloaded in the app.
    private var canDownload: Bool { packs?.listing?.available == true && missing.engine == AgentVoice.kokoro }

    var body: some View {
        let want = VoiceWant.voice(missing.id)
        VStack(alignment: .leading, spacing: Spacing.s2) {
            Text("\(missing.name) is not on this Mac, so the Mac's voice speaks instead. \(canDownload ? "Download it, or choose another one." : "Choose another one.")")
                .font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            if canDownload, let packs {
                VoiceDownloadControl(store: packs, want: want, title: "Download this voice", name: missing.name)
                if let download = packs.download(of: want), download.state == .failed, let line = download.error {
                    VoiceDownloadError(line: line)
                } else if let line = packs.error {
                    VoiceDownloadError(line: line)
                }
            }
        }
    }
}
