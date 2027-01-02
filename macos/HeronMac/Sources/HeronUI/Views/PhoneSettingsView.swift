import AppKit
import HeronText
import CoreImage.CIFilterBuiltins
import HeronCore
import SwiftUI

/// Settings › iPhone: pair an iPhone with a code, remove one that is lost or no longer used, and connect Telegram.
struct PhoneTab: View {
    let store: PhonesStore
    /// Left out of the first-run guide, which pairs an iPhone.
    var telegram: TelegramStore?
    @State private var removing: PairedPhone?
    @Environment(\.heronTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            Text("With Heron on your iPhone you can talk to it, give this Mac jobs and answer what is waiting, wherever you are. From the phone you can allow notes and files in the working folder. For commands, email and the rest, switch on allowing with Face ID in the app on the iPhone, then type its six numbers here.")
                .foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            if let code = store.code { pairing(code) } else {
                Button("Pair a phone") { Task { await store.pair() } }.buttonStyle(HButtonStyle(.primary)).disabled(store.working)
            }
            if let phone = store.added { Label("\(phone.name) is paired.", systemImage: "checkmark.circle").foregroundStyle(theme.ok) }
            if let problem = store.error ?? store.listing?.problem {
                Text(problem).font(HeronFont.callout).foregroundStyle(theme.danger).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(store.listing?.phones ?? []) { phone in
                row(phone)
                if phone.approving == .waiting { PhoneNumbersField(store: store, phone: phone) }
            }
            if let note = store.listing?.awayNote {
                Text(note).font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
            if let telegram { TelegramSection(store: telegram).padding(.top, Spacing.s2) }
        }
        .task { await store.watch() }
        .confirmationDialog("Remove \(removing?.name ?? "this phone")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { phone in
            Button("Remove", role: .destructive) { Task { await store.remove(phone) } }
        } message: { _ in Text("It can no longer reach Heron. To use it again, pair it again.") }
    }

    private func pairing(_ code: PairingCode) -> some View {
        HStack(alignment: .top, spacing: Spacing.s5) {
            if let picture = Self.picture(of: code.link) {
                Image(nsImage: picture).interpolation(.none).resizable().frame(width: 200, height: 200)
                    .padding(Spacing.s3).background(Color.white, in: RoundedRectangle(cornerRadius: Radius.sheet))
                    .accessibilityLabel("Pairing code")
            }
            VStack(alignment: .leading, spacing: Spacing.s3) {
                Text("Open Heron on your iPhone and scan this code.").foregroundStyle(theme.ink)
                Text("It works once, for five minutes. Show it to nobody else: whoever scans it can talk to this Heron.")
                    .font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Copy the code") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(code.link, forType: .string)
                    }
                    .buttonStyle(HButtonStyle(.secondary))
                    Button("Cancel") { Task { await store.cancel() } }.buttonStyle(HButtonStyle(.link))
                }
            }
        }
        .task(id: code) { await store.waitForPhone() }
        // Closing Settings ends the code, so it is never left open behind a closed window.
        .onDisappear { if store.code != nil { Task { await store.cancel() } } }
    }

    private func row(_ phone: PairedPhone) -> some View {
        HStack {
            Image(systemName: "iphone").foregroundStyle(theme.ink2).accessibilityHidden(true)
            VStack(alignment: .leading) {
                Text(phone.name).foregroundStyle(theme.ink)
                if phone.approving == .on { Text("Can allow everything with Face ID").font(HeronFont.callout).foregroundStyle(theme.ink2) }
                if phone.notified == false {
                    Text("Gets no notifications. On the iPhone, open Heron › Settings › Notifications.").font(HeronFont.callout).foregroundStyle(theme.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("Last here \(Date(timeIntervalSince1970: phone.lastSeen).formatted(.relative(presentation: .named)))").font(HeronFont.callout).foregroundStyle(theme.ink2)
            }
            Spacer()
            if phone.approving == .on {
                Button("Switch off Face ID") { Task { await store.stopApproving(phone) } }.buttonStyle(HButtonStyle(.secondary))
                    .help("This phone can then allow only notes and files in the working folder")
            }
            Button("Remove…") { removing = phone }.buttonStyle(HButtonStyle(.secondary))
        }
    }

    /// The code as a picture, one point to a square.
    static func picture(of text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let image = filter.outputImage else { return nil }
        let rep = NSCIImageRep(ciImage: image)
        let picture = NSImage(size: rep.size)
        picture.addRepresentation(rep)
        return picture
    }
}

/// Where the owner types the numbers a phone shows for its new key, so a key that isn't theirs is never taken.
private struct PhoneNumbersField: View {
    let store: PhonesStore
    let phone: PairedPhone
    @State private var digits = ""
    @Environment(\.heronTheme) private var theme

    private var ready: Bool { digits.filter(\.isNumber).count == 6 && !store.working }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s2) {
            Text("Type the six numbers on your iPhone").foregroundStyle(theme.ink)
            HStack {
                TextField("Six numbers", text: $digits).textFieldStyle(.roundedBorder).monospacedDigit().frame(width: HeronText.room(120))
                    .accessibilityLabel("The six numbers on \(phone.name)").onSubmit(confirm)
                Button("Confirm", action: confirm).buttonStyle(HButtonStyle(.primary)).disabled(!ready)
            }
            Text("Then \(phone.name) can allow everything you can allow here, with Face ID each time. If you did not ask for this on your iPhone, don't type anything.")
                .font(HeronFont.callout).foregroundStyle(theme.ink2).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func confirm() {
        guard ready else { return }
        Task { if await !store.confirm(phone, digits: digits) { digits = "" } }
    }
}
