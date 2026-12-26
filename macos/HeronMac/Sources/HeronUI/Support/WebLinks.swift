import AppKit
import SwiftUI

/// Which links in a text may open, and what the owner is told first. The words of a link are the
/// writer's, so they say nothing about where it goes.
public enum WebLink {
    /// The site a link leads to, in plain letters (`xn--` for a name that only looks like another), or
    /// nil when it is not a web page: a file or another app's link never opens from a text.
    public static func site(_ url: URL) -> String? {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: true), let scheme = parts.scheme?.lowercased(),
              scheme == "https" || scheme == "http", let host = parts.encodedHost, !host.isEmpty else { return nil }
        return host.lowercased()
    }

    /// The whole address, shortened in the middle when it is too long for a dialog.
    public static func shown(_ url: URL) -> String {
        let text = url.absoluteString
        return text.count <= 300 ? text : "\(text.prefix(200)) … \(text.suffix(80))"
    }

    @MainActor static func ask(_ url: URL, opener: URLOpener) {
        guard let alert = question(url) else {
            let alert = NSAlert()
            alert.messageText = "Heron didn't open this link."
            alert.informativeText = "It isn't a web page: \(shown(url))"
            alert.runModal()
            return
        }
        if alert.runModal() == .alertFirstButtonReturn { opener.open(url) }
    }

    /// Asks before a web page opens; nil for any other link. Return, meant for the message box, opens nothing.
    @MainActor static func question(_ url: URL) -> NSAlert? {
        guard let site = site(url) else { return nil }
        let alert = NSAlert()
        alert.messageText = "Open \(site) in your browser?"
        alert.informativeText = shown(url)
        alert.addButton(withTitle: "Open").keyEquivalent = ""
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        return alert
    }
}

/// Every link in a text asks with its site before it opens. An app-wide dialog, because a link can be in
/// a sheet, where the window behind can't show one.
struct AsksBeforeOpeningLinks: ViewModifier {
    let opener: URLOpener

    func body(content: Content) -> some View {
        content.environment(\.openURL, OpenURLAction { url in
            Task { @MainActor in WebLink.ask(url, opener: opener) }
            return .handled
        })
    }
}
