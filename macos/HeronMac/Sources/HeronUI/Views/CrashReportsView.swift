import SwiftUI
import AppKit
import HeronCore

/// Settings › General › Crash reports.
struct CrashReportsView: View {
    let store: CrashReportsStore
    @Environment(\.heronTheme) private var theme
    @State private var looking: CrashReport?

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            SectionLabel("Crash reports")
            Toggle("Keep a report when Heron crashes", isOn: Binding(get: { store.isOn }, set: { on in Task { await store.setOn(on) } }))
                .disabled(store.found == nil)
            Text(CrashReportsStore.about).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            if let error = store.error {
                Text(error).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
            }
            if !store.reports.isEmpty {
                RowGroup {
                    ForEach(Array(store.reports.enumerated()), id: \.element.id) { index, report in
                        if index > 0 { RowDivider() }
                        row(report)
                    }
                }
                Button("Delete all") { Task { await store.deleteAll() } }.buttonStyle(HButtonStyle(.link))
            } else if store.isOn {
                Text("No reports.").font(HeronFont.callout).foregroundStyle(theme.ink2)
            }
        }
        .task { await store.load() }
        .sheet(item: $looking) { report in
            CrashReportSheet(store: store, report: report, onClose: { looking = nil })
        }
    }

    private func row(_ report: CrashReport) -> some View {
        HStack(alignment: .top, spacing: Spacing.s3) {
            Text(report.title).foregroundStyle(theme.ink).lineLimit(2)
            Spacer(minLength: Spacing.s2)
            Button("Look at report") { looking = report }.buttonStyle(HButtonStyle(.secondary))
                .accessibilityLabel("Look at report: \(report.title)")
        }
        .padding(.horizontal, Spacing.s4).padding(.vertical, 10)
        .accessibilityElement(children: .contain)
    }
}

/// The whole report, and what can be done with it.
private struct CrashReportSheet: View {
    let store: CrashReportsStore
    let report: CrashReport
    let onClose: () -> Void
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s3) {
            Text("Crash report").font(HeronFont.title2).foregroundStyle(theme.ink)
                .accessibilityAddTraits(.isHeader)
            Text("This is everything in it.").foregroundStyle(theme.ink2)
            ScrollView {
                Text(report.text).font(.system(.callout, design: .monospaced)).foregroundStyle(theme.ink).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(Spacing.s3)
            }
            .frame(height: 300)
            .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(theme.raised))
            if let error = store.error {
                Text(error).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
            }
            if store.canSend {
                Text(store.sent.contains(report.id) ? "Sent. Thank you." : "Sending it helps fix the crash. The people who make Heron get exactly this text, and delete it after 90 days.")
                    .font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: Spacing.s2) {
                Button("Delete") {
                    Task { await store.delete(report) }
                    onClose()
                }.buttonStyle(HButtonStyle(.danger))
                Spacer()
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(report.text, forType: .string)
                }.buttonStyle(HButtonStyle(.secondary))
                Button("Save…") { save() }.buttonStyle(HButtonStyle(.secondary))
                if store.canSend, !store.sent.contains(report.id) {
                    Button(store.sending == report.id ? "Sending…" : "Send report") { Task { await store.send(report) } }
                        .buttonStyle(HButtonStyle(.secondary)).disabled(store.sending != nil)
                }
                Button("Done", action: onClose).buttonStyle(HButtonStyle(.primary)).keyboardShortcut(.defaultAction)
            }
        }
        .padding(Spacing.s6)
        .frame(width: 560)
        .background(theme.surface)
    }

    private func save() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "heron-crash-\(report.id).json"
        if panel.runModal() == .OK, let file = panel.url { store.save(report, to: file) }
    }
}
