import SwiftUI
import WebKit

// The one place that shows HTML, in the Mac app and, through a link to this file, in the iPhone app. A bot wrote the page, so it gets a web view that can draw and
// nothing else: no code, no network, no storage, no navigation. No other file may make a web view.

/// The rule list every page is shown under: refuse each load, except pictures written into the page itself.
enum ArtifactPageRules {
    static let json = #"[{"trigger":{"url-filter":".*"},"action":{"type":"block"}},{"trigger":{"url-filter":"^data:"},"action":{"type":"ignore-previous-rules"}}]"#

    @MainActor
    static func load() async -> WKContentRuleList? {
        await withCheckedContinuation { done in
            guard let store = WKContentRuleListStore.default() else { return done.resume(returning: nil) }
            store.compileContentRuleList(forIdentifier: "heron-artifact-page", encodedContentRuleList: json) { list, _ in done.resume(returning: list) }
        }
    }
}

/// A web view with nothing to drop on, and only Copy in its menu on the Mac and no menu on the iPhone.
final class ArtifactWebView: WKWebView {
    @MainActor
    static func make(rules: WKContentRuleList) -> ArtifactWebView {
        let c = WKWebViewConfiguration()
        c.websiteDataStore = .nonPersistent()
        c.defaultWebpagePreferences.allowsContentJavaScript = false
        c.preferences.javaScriptCanOpenWindowsAutomatically = false
        c.preferences.isElementFullscreenEnabled = false
        c.mediaTypesRequiringUserActionForPlayback = .all
        c.allowsAirPlayForMediaPlayback = false
        #if os(iOS)
        c.allowsPictureInPictureMediaPlayback = false
        c.dataDetectorTypes = []
        // No selecting, so no menu that looks words up or shares them.
        c.preferences.isTextInteractionEnabled = false
        #endif
        c.userContentController.add(rules)
        let view = ArtifactWebView(frame: .zero, configuration: c)
        view.allowsLinkPreview = false
        view.allowsBackForwardNavigationGestures = false
        view.isInspectable = false
        #if os(macOS)
        view.unregisterDraggedTypes()
        #endif
        return view
    }

    #if os(macOS)
    override func registerForDraggedTypes(_ newTypes: [NSPasteboard.PasteboardType]) {}
    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { [] }
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool { false }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        // No Services.
        menu.allowsContextMenuPlugIns = false
        menu.items = menu.items.filter { $0.identifier?.rawValue == "WKMenuItemIdentifierCopy" }
    }
    #else
    /// Nothing can be dragged out of a page or dropped on it. WebKit adds these when the page is on screen.
    override func layoutSubviews() {
        super.layoutSubviews()
        for part in ([self, scrollView] as [UIView]) + scrollView.subviews {
            for one in part.interactions where one is UIDragInteraction || one is UIDropInteraction { part.removeInteraction(one) }
        }
    }
    #endif
}

/// Allows the one load the app starts. A click on a link is told to the app, and everything else is refused.
@MainActor
final class ArtifactPageGuard: NSObject, WKNavigationDelegate, WKUIDelegate {
    private var hasLoaded = false
    var onLink: (Int) -> Void
    var onStopped: () -> Void

    init(onLink: @escaping (Int) -> Void, onStopped: @escaping () -> Void) {
        self.onLink = onLink
        self.onStopped = onStopped
    }

    enum Answer: Equatable { case load, ask(link: Int), refuse }

    static func answer(to url: URL?, clicked: Bool, isMainFrame: Bool, hasLoaded: Bool) -> Answer {
        let address = url?.absoluteString ?? ""
        if !hasLoaded { return address == "about:blank" && isMainFrame && !clicked ? .load : .refuse }
        let prefix = "about:blank#link-"
        if clicked, address.hasPrefix(prefix), let link = Int(address.dropFirst(prefix.count)), link >= 0 { return .ask(link: link) }
        return .refuse
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, preferences: WKWebpagePreferences) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
        preferences.allowsContentJavaScript = false
        switch Self.answer(to: navigationAction.request.url, clicked: navigationAction.navigationType == .linkActivated,
                           isMainFrame: navigationAction.targetFrame?.isMainFrame ?? false, hasLoaded: hasLoaded) {
        case .load:
            hasLoaded = true
            return (.allow, preferences)
        case .ask(let link):
            onLink(link)
            return (.cancel, preferences)
        case .refuse:
            return (.cancel, preferences)
        }
    }

    /// Loading again could go round for ever, so the owner is asked.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { onStopped() }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? { nil }

    func webView(_ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin, initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision { .deny }

    #if os(iOS)
    /// No menu and no preview for a link or a picture that is held.
    func webView(_ webView: WKWebView, contextMenuConfigurationForElement elementInfo: WKContextMenuElementInfo, completionHandler: @escaping @MainActor (UIContextMenuConfiguration?) -> Void) { completionHandler(nil) }
    #endif
}

struct ArtifactWeb {
    let html: String
    let rules: WKContentRuleList
    let onLink: (Int) -> Void
    let onStopped: () -> Void

    @MainActor
    func makeCoordinator() -> ArtifactPageGuard { ArtifactPageGuard(onLink: onLink, onStopped: onStopped) }

    @MainActor
    private func make(_ policy: ArtifactPageGuard) -> ArtifactWebView {
        let view = ArtifactWebView.make(rules: rules)
        view.navigationDelegate = policy
        view.uiDelegate = policy
        view.loadHTMLString(html, baseURL: nil)
        return view
    }

    /// Other content is another view: whoever shows this gives each its own identity.
    @MainActor
    private func follow(_ policy: ArtifactPageGuard) {
        policy.onLink = onLink
        policy.onStopped = onStopped
    }
}

#if os(macOS)
extension ArtifactWeb: NSViewRepresentable {
    func makeNSView(context: Context) -> ArtifactWebView { make(context.coordinator) }
    func updateNSView(_ view: ArtifactWebView, context: Context) { follow(context.coordinator) }
}
#else
extension ArtifactWeb: UIViewRepresentable {
    func makeUIView(context: Context) -> ArtifactWebView { make(context.coordinator) }
    func updateUIView(_ view: ArtifactWebView, context: Context) { follow(context.coordinator) }
}
#endif

// The Mac app's frame around it. The iPhone app has its own.
#if canImport(HeronCore)
/// A page a bot made. `html` is the core's safe document, never the bot's own text.
struct ArtifactPageView: View {
    let html: String
    let onLink: (Int) -> Void
    private enum Phase { case preparing, ready(WKContentRuleList), unprotected, stopped }
    @State private var phase = Phase.preparing
    @State private var attempt = 0
    @Environment(\.heronTheme) private var theme

    var body: some View {
        Group {
            switch phase {
            case .preparing:
                Color.clear
            case .ready(let rules):
                ArtifactWeb(html: html, rules: rules, onLink: onLink, onStopped: { phase = .stopped }).id(attempt)
                    // Pages are written for a white sheet, in dark mode too.
                    .background(Color.white)
            case .unprotected:
                EmptyStateView(title: "This page can't be shown", text: "Heron could not set up the protection it shows pages under.",
                               actionTitle: "Try again") { again() }
            case .stopped:
                EmptyStateView(title: "This page stopped", text: "It may be too heavy to draw.", actionTitle: "Show it again") { again() }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: attempt) { phase = await ArtifactPageRules.load().map(Phase.ready) ?? .unprotected }
    }

    private func again() { phase = .preparing; attempt += 1 }
}
#endif
