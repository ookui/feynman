import SwiftUI
import WebKit

struct HTMLAttachmentView: NSViewRepresentable {
    let url: URL

    static func supports(_ url: URL) -> Bool {
        ["htm", "html"].contains(url.pathExtension.lowercased())
    }

    // Attachments run their own scripts, with no access to the editor's native message handlers.
    final class Coordinator: NSObject, WKNavigationDelegate {
        let directory: URL
        init(file: URL) { directory = file.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let target = action.request.url else { decisionHandler(.cancel); return }
            if target.isFileURL, target.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(directory.path + "/"),
               action.targetFrame != nil {
                decisionHandler(.allow)
            } else if action.targetFrame?.isMainFrame == false, ["about", "blob", "data", "https", "http"].contains(target.scheme) {
                decisionHandler(.allow)
            } else {
                decisionHandler(.cancel)
                if action.navigationType == .linkActivated, ["https", "http"].contains(target.scheme) {
                    NSWorkspace.shared.open(target)
                }
            }
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(file: url) }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: .zero, configuration: configuration)
        web.navigationDelegate = context.coordinator
        web.loadFileURL(url, allowingReadAccessTo: context.coordinator.directory)
        return web
    }
    func updateNSView(_ web: WKWebView, context: Context) {}
}
