import SwiftUI
import HeronCore

/// The License part of Settings › General. It is empty while Heron is not sold.
struct LicenseSection: View {
    @Bindable var store: LicenseStore
    @Environment(\.heronTheme) private var theme
    @Environment(\.heronURLOpener) private var opener
    @State private var removing = false

    var body: some View {
        if let license = store.license, license.isSold {
            VStack(alignment: .leading, spacing: Spacing.s2) {
                SectionLabel("License")
                Text(license.message).font(HeronFont.body).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
                if license.test {
                    Text("This is a test shop. Purchases here are pretend.").font(HeronFont.callout).foregroundStyle(theme.ink2)
                }
                if let page = license.buyPage {
                    Button("Buy \(license.name) for \(license.price)") { opener.open(page) }.buttonStyle(HButtonStyle(.primary))
                }
                if license.canBuy {
                    HStack {
                        TextField("License key", text: $store.key).textFieldStyle(.roundedBorder).frame(maxWidth: 320)
                            .accessibilityLabel("License key").onSubmit { Task { await store.add() } }
                        Button("Add key") { Task { await store.add() } }.buttonStyle(HButtonStyle(.secondary)).disabled(!store.canAdd)
                    }
                    Text("The key is in the email you got when you bought it.").font(HeronFont.callout).foregroundStyle(theme.ink2)
                }
                if let hint = license.keyHint {
                    HStack {
                        Text("Key \(hint)").font(HeronFont.mono).foregroundStyle(theme.ink)
                        Button("Remove from this Mac…") { removing = true }.buttonStyle(HButtonStyle(.secondary)).disabled(store.working)
                    }
                }
                if let error = store.error { Text(error).font(HeronFont.callout).foregroundStyle(theme.danger) }
            }
            .confirmationDialog("Remove the key from this Mac?", isPresented: $removing) {
                Button("Remove key") { Task { await store.remove() } }
            } message: {
                Text("You can then use it on another Mac. Everything you have here stays open to you.")
            }
        }
    }
}
