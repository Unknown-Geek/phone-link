import AppKit
import PhoneLinkKit
import SwiftUI
import UniformTypeIdentifiers
import WebKit

private let log = AppLog(category: "messages-web")

/// Hosts an isolated optional web messaging tab (`Google Messages for Web` or `WhatsApp Web`).
/// Each provider uses its own deterministic `WKWebsiteDataStore(forIdentifier:)`, never `.default()`
/// and never the `.nonPersistent()` store used by Microsoft MSA sign-in.
struct WebMessagingTabView: NSViewRepresentable {
    let tab: WebMessagingTab

    func makeCoordinator() -> Coordinator {
        Coordinator(tab: tab)
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        if let store = WebMessagingSettings.makeWebsiteDataStore(for: tab) {
            config.websiteDataStore = store
        }
        config.preferences.isElementFullscreenEnabled = true

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.customUserAgent = WebMessagingSettings.safariUserAgent
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true

        if let url = tab.url {
            webView.load(URLRequest(url: url))
        }
        return webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
        private let tab: WebMessagingTab

        init(tab: WebMessagingTab) {
            self.tab = tab
        }

        // MARK: - Navigation & Downloads

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            if navigationAction.shouldPerformDownload {
                decisionHandler(.download)
                return
            }

            guard let url = navigationAction.request.url else {
                decisionHandler(.allow)
                return
            }

            if navigationAction.targetFrame == nil, Self.isSafeExternalURL(url) {
                NSWorkspace.shared.open(url)
                decisionHandler(.cancel)
                return
            }

            guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
                if Self.isSafeExternalURL(url) {
                    NSWorkspace.shared.open(url)
                    decisionHandler(.cancel)
                } else {
                    decisionHandler(.allow)
                }
                return
            }

            if navigationAction.targetFrame?.isMainFrame == true, !tab.allowsInAppNavigation(host: url.host) {
                NSWorkspace.shared.open(url)
                decisionHandler(.cancel)
                return
            }

            decisionHandler(.allow)
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationResponse: WKNavigationResponse,
            decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
        ) {
            if !navigationResponse.canShowMIMEType {
                decisionHandler(.download)
            } else {
                decisionHandler(.allow)
            }
        }

        func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
            download.delegate = self
        }

        func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
            download.delegate = self
        }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if let url = navigationAction.request.url, Self.isSafeExternalURL(url) {
                NSWorkspace.shared.open(url)
            }
            return nil
        }

        // MARK: - File Uploads

        func webView(
            _ webView: WKWebView,
            runOpenPanelWith parameters: WKOpenPanelParameters,
            initiatedByFrame frame: WKFrameInfo,
            completionHandler: @escaping ([URL]?) -> Void
        ) {
            let panel = NSOpenPanel()
            panel.allowsMultipleSelection = parameters.allowsMultipleSelection
            panel.canChooseDirectories = parameters.allowsDirectories
            panel.canChooseFiles = true

            let done: (NSApplication.ModalResponse) -> Void = { response in
                completionHandler(response == .OK ? panel.urls : nil)
            }
            if let window = webView.window {
                panel.beginSheetModal(for: window, completionHandler: done)
            } else {
                panel.begin(completionHandler: done)
            }
        }

        // MARK: - WKDownloadDelegate

        func download(
            _ download: WKDownload,
            decideDestinationUsing response: URLResponse,
            suggestedFilename: String,
            completionHandler: @escaping @MainActor @Sendable (URL?) -> Void
        ) {
            let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            guard let downloads else {
                completionHandler(nil)
                return
            }
            let safeName = URL(fileURLWithPath: suggestedFilename).lastPathComponent
            let baseName = safeName.isEmpty ? "download" : safeName
            completionHandler(Self.uniqueDestination(in: downloads, filename: baseName))
        }

        func download(_ download: WKDownload, didFailWithError error: any Error, resumeData: Data?) {
            log.notice("web messaging download failed: \(error: error)")
        }

        func downloadDidFinish(_ download: WKDownload) {
            log.debug("web messaging download finished")
        }

        private static func isSafeExternalURL(_ url: URL) -> Bool {
            guard let scheme = url.scheme?.lowercased() else { return false }
            return scheme == "http" || scheme == "https" || scheme == "mailto"
        }

        private static func uniqueDestination(in folder: URL, filename: String) -> URL {
            let fm = FileManager.default
            let candidate = folder.appendingPathComponent(filename)
            if !fm.fileExists(atPath: candidate.path) {
                return candidate
            }
            let stem = candidate.deletingPathExtension().lastPathComponent
            let ext = candidate.pathExtension
            for index in 1...1000 {
                let numbered = ext.isEmpty ? "\(stem) (\(index))" : "\(stem) (\(index)).\(ext)"
                let next = folder.appendingPathComponent(numbered)
                if !fm.fileExists(atPath: next.path) {
                    return next
                }
            }
            return folder.appendingPathComponent("\(UUID().uuidString)-\(filename)")
        }
    }
}
