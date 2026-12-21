import AppKit
import WebKit

// Serve a local report without granting its scripts file: access to the notebook.
// WebKit only sees this report's private origin and supported companion resources.
private final class ReportFiles: NSObject, WKURLSchemeHandler {
    let folder: URL
    let entry: URL
    private let origin = UUID().uuidString.lowercased()
    private var requests: [ObjectIdentifier: Task<Void, Never>] = [:]
    var onMissing: (@MainActor (String) -> Void)?
    static let scheme = "feynman-report"
    static let pages: Set<String> = ["html", "htm"]
    private static let companions: [String:String] = [
        "js":"text/javascript", "mjs":"text/javascript", "css":"text/css",
        "svg":"image/svg+xml", "png":"image/png", "jpg":"image/jpeg", "jpeg":"image/jpeg",
        "webp":"image/webp", "gif":"image/gif", "avif":"image/avif", "ico":"image/x-icon",
        "woff":"font/woff", "woff2":"font/woff2", "ttf":"font/ttf", "otf":"font/otf",
        "mp4":"video/mp4", "webm":"video/webm", "mp3":"audio/mpeg", "wav":"audio/wav",
        "wasm":"application/wasm"
    ]

    init(file: URL, fragment: String) {
        let local = file.standardizedFileURL.resolvingSymlinksInPath()
        folder = local.deletingLastPathComponent()
        var url = URLComponents()
        url.scheme = Self.scheme
        url.host = origin
        url.path = "/" + local.lastPathComponent
        url.fragment = fragment.isEmpty ? nil : fragment
        entry = url.url!
        super.init()
    }

    func resource(_ url: URL) -> (URL, String)? {
        guard url.scheme == Self.scheme, url.host == origin, url.user == nil, url.port == nil,
              let encoded = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath,
              let path = encoded.removingPercentEncoding, !path.contains("\0"), path.hasPrefix("/") else { return nil }
        let parts = path.split(separator:"/")
        guard !parts.isEmpty, !parts.contains(where: { $0.hasPrefix(".") }) else { return nil }
        let file = folder.appendingPathComponent(String(path.dropFirst())).standardizedFileURL.resolvingSymlinksInPath()
        guard file.path.hasPrefix(folder.path + "/") else { return nil }
        let ext = file.pathExtension.lowercased()
        if Self.pages.contains(ext) { return (file, "text/html") }
        guard let type = Self.companions[ext] else { return nil }
        return (file,type)
    }

    @MainActor func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url, let (file, type) = resource(url) else {
            task.didFailWithError(URLError(.noPermissionsToReadFile))
            return
        }
        let key = ObjectIdentifier(task)
        requests[key] = Task { [weak self] in
            let work = Task.detached(priority: .userInitiated) {
                guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                    throw URLError(.fileDoesNotExist)
                }
                return try Data(contentsOf: file, options: [.mappedIfSafe])
            }
            let result = await work.result
            guard !Task.isCancelled, let self, self.requests[key] != nil else { return }
            defer { self.requests[key] = nil }
            switch result {
            case .success(let data):
                // A prefix can end in the middle of a Chinese character.
                // Honour explicit page encodings, default to UTF-8 for local reports.
                let header = type.hasPrefix("text/") ? String(decoding:data.prefix(4096),as:UTF8.self).lowercased() : ""
                let encoding = type.hasPrefix("text/") && !header.contains("charset=") ? "utf-8" : nil
                task.didReceive(URLResponse(url: url, mimeType: type, expectedContentLength: data.count, textEncodingName: encoding))
                guard self.requests[key] != nil else { return }
                task.didReceive(data)
                if self.requests[key] != nil { task.didFinish() }
            case .failure(let error):
                if type != "text/html" { self.onMissing?(file.lastPathComponent) }
                task.didFailWithError(error)
            }
        }
    }

    @MainActor func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {
        requests.removeValue(forKey: ObjectIdentifier(task))?.cancel()
    }
}

/// Loaded on demand only by the HTML attachment page. No script message handlers,
/// editor objects, user credentials or persistent browser state are shared.
@objc(FeynmanHTMLReport) final class ReportController: NSViewController, WKNavigationDelegate, NSSearchFieldDelegate {
    private var files: ReportFiles?
    private var web: WKWebView?
    private let back = NSButton()
    private let forward = NSButton()
    private let search = NSSearchField()
    private let warning = NSButton()
    private var missing: [String] = []
    private let message = NSTextField(labelWithString: "")
    private let status = NSTextField(wrappingLabelWithString: "")
    private var initialSearch = ""
    private var initialNavigation: WKNavigation?

    override func loadView() { view = NSView() }
    override var representedObject: Any? {
        didSet {
            web?.stopLoading()
            web?.navigationDelegate = nil
            view.subviews.forEach { $0.removeFromSuperview() }
            web = nil
            files = nil
            guard let info = representedObject as? [String:Any], let url = info["file"] as? URL,
                  url.isFileURL, ReportFiles.pages.contains(url.pathExtension.lowercased()),
                  let reader = info["reader"] as? NSButton else { return }
            let files = ReportFiles(file:url, fragment:info["fragment"] as? String ?? "")
            self.files = files
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .nonPersistent()
            config.preferences.javaScriptCanOpenWindowsAutomatically = false
            config.setURLSchemeHandler(files, forURLScheme:ReportFiles.scheme)
            let web = WKWebView(frame:.zero, configuration:config)
            web.navigationDelegate = self
            web.allowsMagnification = true
            self.web = web
            func setup(_ button:NSButton, _ symbol:String, _ label:String, _ action:Selector) {
                button.image = NSImage(systemSymbolName:symbol,accessibilityDescription:label)
                button.title = ""
                button.imagePosition = .imageOnly
                button.isBordered = false
                button.toolTip = label
                button.target = self
                button.action = action
                button.widthAnchor.constraint(equalToConstant:23).isActive = true
            }
            setup(back,"chevron.left","后退",#selector(previousPage))
            setup(forward,"chevron.right","前进",#selector(nextPage))
            let refresh = NSButton(), up = NSButton(), down = NSButton()
            setup(refresh,"arrow.clockwise","重新加载",#selector(reloadReport))
            setup(up,"chevron.up","上一处",#selector(findPrevious))
            setup(down,"chevron.down","下一处",#selector(findNext))
            setup(warning,"exclamationmark.triangle.fill","缺少配套文件",#selector(showMissing))
            warning.contentTintColor = .systemOrange
            warning.isHidden = true
            files.onMissing = { [weak self] name in
                guard let self, self.missing.count < 12, !self.missing.contains(name) else { return }
                self.missing.append(name)
                self.warning.isHidden = false
                self.warning.toolTip = "缺少配套文件，点按查看详情\n" + self.missing.joined(separator:"\n")
            }
            message.textColor = .secondaryLabelColor
            message.font = .systemFont(ofSize:11)
            message.lineBreakMode = .byTruncatingTail
            message.setContentHuggingPriority(.defaultLow, for:.horizontal)
            message.setContentCompressionResistancePriority(.defaultLow, for:.horizontal)
            initialSearch = info["match"] as? String ?? ""
            search.stringValue = initialSearch
            search.placeholderString = "页内查找"
            search.identifier = NSUserInterfaceItemIdentifier("FeynmanHTMLFind")
            search.delegate = self
            search.target = self; search.action = #selector(findNext)
            search.sendsWholeSearchString = true
            search.controlSize = .small
            let width = search.widthAnchor.constraint(equalToConstant:150)
            width.priority = .init(700)
            width.isActive = true
            let bar = NSStackView(views:[back,forward,refresh,warning,message,search,up,down,reader])
            bar.spacing = 5
            let divider = NSBox()
            divider.boxType = .separator
            status.isHidden = true
            status.alignment = .center
            status.textColor = .secondaryLabelColor
            for v in [bar,divider,web,status] as [NSView] {
                v.translatesAutoresizingMaskIntoConstraints = false
                view.addSubview(v)
            }
            NSLayoutConstraint.activate([
                bar.topAnchor.constraint(equalTo:view.topAnchor,constant:5),
                bar.leadingAnchor.constraint(equalTo:view.leadingAnchor,constant:10),
                bar.trailingAnchor.constraint(equalTo:view.trailingAnchor,constant:-10),
                divider.topAnchor.constraint(equalTo:bar.bottomAnchor,constant:5),
                divider.leadingAnchor.constraint(equalTo:view.leadingAnchor),
                divider.trailingAnchor.constraint(equalTo:view.trailingAnchor),
                web.topAnchor.constraint(equalTo:divider.bottomAnchor),
                web.bottomAnchor.constraint(equalTo:view.bottomAnchor),
                web.leadingAnchor.constraint(equalTo:view.leadingAnchor),
                web.trailingAnchor.constraint(equalTo:view.trailingAnchor),
                status.centerYAnchor.constraint(equalTo:web.centerYAnchor),
                status.leadingAnchor.constraint(equalTo:view.leadingAnchor,constant:12),
                status.trailingAnchor.constraint(equalTo:view.trailingAnchor,constant:-12)
            ])
            refreshButtons()
            initialNavigation = web.load(URLRequest(url: files.entry))
        }
    }
    private func refreshButtons() {
        back.isEnabled = web?.canGoBack == true
        forward.isEnabled = web?.canGoForward == true
    }
    @objc private func previousPage() { web?.goBack() }
    @objc private func nextPage() { web?.goForward() }
    @objc private func showMissing() {
        guard let window = view.window, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = "部分网页资源未能读取"
        alert.informativeText = "图片、样式或交互可能不完整。请将配套文件放回 HTML 引用的相对路径后重新加载，或使用已内嵌资源的 HTML。\n\n" + missing.joined(separator:"\n")
        alert.beginSheetModal(for:window)
    }
    @objc private func reloadReport() {
        guard let files, let web else { return }
        if web.url == nil { initialNavigation = web.load(URLRequest(url:files.entry)) }
        else { web.reloadFromOrigin() }
    }
    @objc private func findNext() { find(backward:false) }
    @objc private func findPrevious() { find(backward:true) }
    private func find(backward:Bool) {
        let configuration = WKFindConfiguration()
        configuration.wraps = true
        configuration.backwards = backward
        let needle = search.stringValue
        web?.find(needle,configuration:configuration) { [weak self] result in
            if self?.search.stringValue == needle {
                self?.message.stringValue = result.matchFound || needle.isEmpty ? "" : "未找到"
            }
        }
    }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url else { decisionHandler(.cancel); return }
        if let (_, type) = files?.resource(url), type == "text/html" {
            if action.targetFrame != nil { decisionHandler(.allow) }
            else {
                decisionHandler(.cancel)
                if action.navigationType == .linkActivated { webView.load(action.request) }
            }
            return
        }
        if action.targetFrame?.isMainFrame == false, ["about","data","blob","https","http"].contains(url.scheme ?? "") {
            decisionHandler(.allow)
            return
        }
        decisionHandler(.cancel)
        if action.navigationType == .linkActivated, ["https","http"].contains(url.scheme ?? "") {
            NSWorkspace.shared.open(url)
        }
    }
    func webView(_ webView:WKWebView, didStartProvisionalNavigation navigation:WKNavigation!) {
        warning.isHidden = true
        missing.removeAll()
        status.isHidden = true
        message.stringValue = "正在加载…"
    }
    func webView(_ webView:WKWebView, didFinish navigation:WKNavigation!) {
        refreshButtons()
        message.stringValue = ""
        if navigation === initialNavigation, !initialSearch.isEmpty {
            initialSearch = ""
            findNext()
        }
    }
    func webView(_ webView:WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error:Error) {
        if (error as NSError).code != NSURLErrorCancelled { failed() }
    }
    func webView(_ webView:WKWebView, didFail navigation:WKNavigation!, withError error:Error) {
        if (error as NSError).code != NSURLErrorCancelled { failed() }
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { failed() }
    private func failed() {
        refreshButtons()
        message.stringValue = ""
        status.stringValue = "页面未能载入，请重新加载或切换到静态阅读。"
        status.isHidden = false
    }
}
