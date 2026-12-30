import NightKit
import SwiftUI
import WebKit

/// Your Night Shift, full screen. It is the same page that the Windows app shows.
struct WebView: UIViewRepresentable {
    let server: URL
    let page: URL
    let model: Model

    func makeCoordinator() -> Coordinator { Coordinator(server: server, model: model) }

    func makeUIView(context: Context) -> WKWebView {
        let setup = WKWebViewConfiguration()
        setup.allowsInlineMediaPlayback = true
        setup.mediaTypesRequiringUserActionForPlayback = []
        // The page knows by this name that it is inside the app.
        setup.applicationNameForUserAgent = "Mobile/15E148 Safari/604.1 NightShiftApp"
        let web = WKWebView(frame: .zero, configuration: setup)
        web.navigationDelegate = context.coordinator
        web.uiDelegate = context.coordinator
        web.isOpaque = false
        web.backgroundColor = UIColor(named: "Launch")
        web.scrollView.backgroundColor = UIColor(named: "Launch")
        web.scrollView.bounces = false
        web.scrollView.contentInsetAdjustmentBehavior = .never
        context.coordinator.follow(web)
        web.load(URLRequest(url: page))
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
        private let server: URL
        private let model: Model
        private var colour: NSKeyValueObservation?
        private var saved: URL?

        init(server: URL, model: Model) {
            self.server = server
            self.model = model
        }

        /// The clock and battery follow the colour of the page.
        func follow(_ web: WKWebView) {
            colour = web.observe(\.themeColor) { [weak self] web, _ in
                Task { @MainActor in
                    var white: CGFloat = 0
                    guard let self, let colour = web.themeColor, colour.getWhite(&white, alpha: nil) else { return }
                    self.model.look = white < 0.5 ? .dark : .light
                }
            }
        }

        // MARK: Pages

        func webView(_ web: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = action.request.url, let scheme = url.scheme?.lowercased() else { return .cancel }
            if action.shouldPerformDownload { return .download }
            // Previews inside the page may show other things.
            if action.targetFrame?.isMainFrame == false { return .allow }
            if ["about", "blob", "data"].contains(scheme) || ServerLink.same(url, server) { return .allow }
            outside(url)
            return .cancel
        }

        func webView(_ web: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
            let http = response.response as? HTTPURLResponse
            if response.isForMainFrame, let status = http?.statusCode, status >= 500 {
                model.unreachable = true
                return .cancel
            }
            let file = http?.value(forHTTPHeaderField: "Content-Disposition")?.lowercased().hasPrefix("attachment") == true
            return file || !response.canShowMIMEType ? .download : .allow
        }

        func webView(_ web: WKWebView, didFinish navigation: WKNavigation!) {
            model.loaded()
        }

        func webView(_ web: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            let problem = error as NSError
            // A page that was left, or turned into a download, is not a problem.
            if problem.code == NSURLErrorCancelled || (problem.domain == "WebKitErrorDomain" && problem.code == 102) { return }
            model.unreachable = true
        }

        /// iOS stops a page that was away for long. Load it again.
        func webViewWebContentProcessDidTerminate(_ web: WKWebView) {
            web.reload()
        }

        /// A link that wants a new window, such as an advert: in Safari.
        func webView(_ web: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if let url = action.request.url {
                if ServerLink.same(url, server) { web.load(action.request) } else { outside(url) }
            }
            return nil
        }

        private func outside(_ url: URL) {
            guard ["https", "http", "mailto", "tel"].contains(url.scheme?.lowercased() ?? "") else { return }
            UIApplication.shared.open(url)
        }

        // MARK: Microphone and camera

        func webView(_ web: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin,
                     initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision {
            origin.host.lowercased() == server.host()?.lowercased() ? .grant : .deny
        }

        // MARK: Questions from the page

        func webView(_ web: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                     initiatedByFrame frame: WKFrameInfo) async {
            await withCheckedContinuation { done in
                let box = UIAlertController(title: nil, message: message, preferredStyle: .alert)
                box.addAction(UIAlertAction(title: "OK", style: .default) { _ in done.resume() })
                if !present(box) { done.resume() }
            }
        }

        func webView(_ web: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                     initiatedByFrame frame: WKFrameInfo) async -> Bool {
            await withCheckedContinuation { done in
                let box = UIAlertController(title: nil, message: message, preferredStyle: .alert)
                box.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in done.resume(returning: false) })
                box.addAction(UIAlertAction(title: "OK", style: .default) { _ in done.resume(returning: true) })
                if !present(box) { done.resume(returning: false) }
            }
        }

        func webView(_ web: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                     initiatedByFrame frame: WKFrameInfo) async -> String? {
            await withCheckedContinuation { done in
                let box = UIAlertController(title: nil, message: prompt, preferredStyle: .alert)
                box.addTextField { $0.text = defaultText }
                box.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in done.resume(returning: nil) })
                box.addAction(UIAlertAction(title: "OK", style: .default) { [weak box] _ in
                    done.resume(returning: box?.textFields?.first?.text ?? "")
                })
                if !present(box) { done.resume(returning: nil) }
            }
        }

        @discardableResult
        private func present(_ box: UIViewController) -> Bool {
            let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
            var top = scene?.keyWindow?.rootViewController
            while let next = top?.presentedViewController { top = next }
            guard let top else { return false }
            if let popover = box.popoverPresentationController { popover.sourceView = top.view }
            top.present(box, animated: true)
            return true
        }

        // MARK: Files

        func webView(_ web: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
            download.delegate = self
        }

        func webView(_ web: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
            download.delegate = self
        }

        func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                      suggestedFilename: String) async -> URL? {
            let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            saved = folder.appending(path: (suggestedFilename as NSString).lastPathComponent)
            return saved
        }

        func downloadDidFinish(_ download: WKDownload) {
            guard let saved else { return }
            present(UIActivityViewController(activityItems: [saved], applicationActivities: nil))
        }
    }
}
