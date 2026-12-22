import SwiftUI
import WebKit
import HeronCore

/// What the office page may ask the app to do. Nothing else it posts is acted on.
enum OfficeRequest: Equatable {
    case open(session: String, isTeam: Bool)
    case talk(agent: String)

    init?(_ body: Any) {
        guard let body = body as? [String: Any] else { return nil }
        if let session = body["open"] as? String, !session.isEmpty {
            self = .open(session: session, isTeam: body["team"] as? Bool ?? false)
        } else if let agent = body["talk"] as? String, !agent.isEmpty {
            self = .talk(agent: agent)
        } else {
            return nil
        }
    }
}

/// Where the office page lives: the core's own web page, showing only the office.
struct OfficePage: Equatable {
    let port: Int
    let token: String

    /// Nil until the core has answered with its port.
    init?(_ endpoint: CoreEndpoint) {
        guard endpoint.port > 0, !endpoint.token.isEmpty else { return nil }
        port = endpoint.port
        token = endpoint.token
    }

    var url: URL { URL(string: "http://127.0.0.1:\(port)/?view=office")! }

    /// Hands the page its token before it runs, so the token is never part of an address.
    var tokenScript: String {
        let quoted = (try? JSONEncoder().encode(token)).flatMap { String(data: $0, encoding: .utf8) } ?? "\"\""
        return "if (location.origin === 'http://127.0.0.1:\(port)') sessionStorage.setItem('heron-token', \(quoted));"
    }

    /// The view never leaves the core's own page.
    func allows(_ url: URL?) -> Bool {
        url?.scheme == "http" && url?.host() == "127.0.0.1" && url?.port == port
    }
}

/// The agents' 3D office. The web view exists only while this is on screen, so the office costs nothing otherwise.
struct OfficeView: View {
    let model: AppModel

    var body: some View {
        if case .stopped = model.coreStatus {
            empty
        } else if model.coreStatus != .starting, let page = OfficePage(model.client.endpoint) {
            OfficeWebView(page: page) { request in Task { await model.answerOffice(request) } }
                .id("\(page.port)")
                .accessibilityLabel("The office, where your agents work")
        } else {
            empty
        }
    }

    private var empty: some View {
        EmptyStateView(title: "The office is closed for now", text: "It opens once Heron is running.")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct OfficeWebView: NSViewRepresentable {
    let page: OfficePage
    let onRequest: (OfficeRequest) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(page: page, onRequest: onRequest) }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        // Nothing the page keeps outlives the view, the token included.
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.addUserScript(
            WKUserScript(source: page.tokenScript, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        configuration.userContentController.add(context.coordinator, name: Coordinator.handler)
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.load(URLRequest(url: page.url))
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) { context.coordinator.onRequest = onRequest }

    /// The controller keeps its handler alive, so it is taken out here and the page is stopped.
    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        view.configuration.userContentController.removeAllScriptMessageHandlers()
        view.configuration.userContentController.removeAllUserScripts()
        view.navigationDelegate = nil
        view.stopLoading()
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        static let handler = "heron"
        let page: OfficePage
        var onRequest: (OfficeRequest) -> Void
        private var reloads = 0

        init(page: OfficePage, onRequest: @escaping (OfficeRequest) -> Void) {
            self.page = page
            self.onRequest = onRequest
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, let request = OfficeRequest(message.body) else { return }
            onRequest(request)
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
            page.allows(navigationAction.request.url) ? .allow : .cancel
        }

        /// macOS may end the page's process to save memory. Bring it back, but not for ever.
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            guard reloads < 3 else { return }
            reloads += 1
            webView.load(URLRequest(url: page.url))
        }
    }
}
