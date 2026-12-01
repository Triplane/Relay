import AppKit
import Observation
import SwiftUI
import WebKit

/// Owns the Help window's web view: what it shows and its back and forward history, which WebKit
/// keeps. Pages have no JavaScript and no network access, and other links open in the browser.
@Observable
final class HelpWebController: NSObject, WKNavigationDelegate {
    @ObservationIgnored let webView: WKWebView
    private(set) var currentPageID: String?
    private(set) var canGoBack = false
    private(set) var canGoForward = false

    @ObservationIgnored private let schemeHandler: HelpSchemeHandler
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []

    init(library: HelpLibrary, stylesheet: Data? = HelpDocument.bundledStylesheet) {
        let schemeHandler = HelpSchemeHandler(library: library, stylesheet: stylesheet)
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(schemeHandler, forURLScheme: HelpDocument.scheme)
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        webView = HelpPageWebView(frame: .zero, configuration: configuration)
        webView.allowsBackForwardNavigationGestures = true
        webView.setAccessibilityIdentifier("help-content")
        self.schemeHandler = schemeHandler
        super.init()
        webView.navigationDelegate = self
        observeWebView()
    }

    /// KVO rather than the navigation delegate, which isn't told about links within a page.
    private func observeWebView() {
        observations = [
            webView.observe(\.canGoBack, options: [.initial, .new]) { [weak self] webView, _ in
                MainActor.assumeIsolated { self?.canGoBack = webView.canGoBack }
            },
            webView.observe(\.canGoForward, options: [.initial, .new]) { [weak self] webView, _ in
                MainActor.assumeIsolated { self?.canGoForward = webView.canGoForward }
            },
            webView.observe(\.url, options: [.new]) { [weak self] webView, _ in
                MainActor.assumeIsolated {
                    guard let url = webView.url, let id = HelpDocument.pageID(from: url) else { return }
                    self?.currentPageID = id
                }
            },
        ]
    }

    func show(page id: String) {
        guard id != currentPageID, let url = HelpDocument.url(forPage: id) else { return }
        // Set now, so the selection following this page doesn't load it a second time.
        currentPageID = id
        webView.load(URLRequest(url: url))
    }

    func goBack() {
        webView.goBack()
    }

    func goForward() {
        webView.goForward()
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction
    ) async -> WKNavigationActionPolicy {
        guard let url = navigationAction.request.url else { return .cancel }
        if url.scheme == HelpDocument.scheme { return .allow }
        if navigationAction.navigationType == .linkActivated {
            NSWorkspace.shared.open(url)
        }
        return .cancel
    }
}

/// Keeps what shows when scrolling past a page's edge the same color as the page. WebKit stores this
/// color fixed rather than dynamic, so it has to be set again when the appearance changes, which
/// follows the window's and so Relay's appearance setting, not the system's.
private final class HelpPageWebView: WKWebView {
    override init(frame: CGRect, configuration: WKWebViewConfiguration) {
        super.init(frame: frame, configuration: configuration)
        updateUnderPageBackground()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        updateUnderPageBackground()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateUnderPageBackground()
    }

    private func updateUnderPageBackground() {
        underPageBackgroundColor = HelpDocument.pageBackground(isDark: effectiveAppearance.isDark)
    }
}

private extension NSAppearance {
    var isDark: Bool {
        bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }
}

/// Serves `relay-help://` from memory.
private final class HelpSchemeHandler: NSObject, WKURLSchemeHandler {
    private let library: HelpLibrary
    private let stylesheet: Data?

    init(library: HelpLibrary, stylesheet: Data?) {
        self.library = library
        self.stylesheet = stylesheet
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url,
              let resource = HelpDocument.resource(for: url, in: library, stylesheet: stylesheet) else {
            urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        urlSchemeTask.didReceive(URLResponse(
            url: url,
            mimeType: resource.mimeType,
            expectedContentLength: resource.data.count,
            textEncodingName: "utf-8"
        ))
        urlSchemeTask.didReceive(resource.data)
        urlSchemeTask.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
        // Everything is answered synchronously in `start`, so there's nothing to stop.
    }
}

struct HelpWebView: NSViewRepresentable {
    let controller: HelpWebController

    func makeNSView(context: Context) -> WKWebView {
        controller.webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {}
}
