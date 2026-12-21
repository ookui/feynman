import AppKit
import SwiftUI
import WebKit

// Run with the signed HTMLReport.bundle in PlugIns next to this test binary.
// The hosting window is never ordered on screen. Every URL is a local fixture.
@main @MainActor struct NativeInteractiveTests {
    private static func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        if let found = view as? T { return found }
        for child in view.subviews {
            if let found = find(type, in: child) { return found }
        }
        return nil
    }

    static func main() async throws {
        _ = NSApplication.shared
        let root = fm.temporaryDirectory.appendingPathComponent("FeynmanInteractive-" + UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let project = try Files.create(root, title: "交互网页回归", intent: "")
        let dir = try Files.child(project.url, "references/files")
        func write(_ name: String, _ text: String) throws {
            try Data(text.utf8).write(to: dir.appendingPathComponent(name))
        }
        let page = "演示 页面.HTML"
        let url = dir.appendingPathComponent(page)
        let html = """
        <!doctype html><html><head><meta charset="utf-8"><title>演示</title></head>
        <body>
        <button id="play">播放</button>
        <input id="seek" type="range" min="0" max="1000" value="0">
        <svg id="scene" width="150" height="40"><circle cx="10" cy="20" r="8"/></svg>
        <img id="logo" src="pixel.png">
        <img src="missing.png" alt="缺图">
        <a id="next" href="more.htm#details" target="_blank">下一页</a>
        <a id="note" href="private.md">普通文档</a>
        <a id="outside" href="escape.html">越界网页</a>
        <script>window.blocked = 0</script>
        <script src="controls.js"></script>
        <script src="private.md" onerror="blocked++"></script>
        <script src="escape.js" onerror="blocked++"></script>
        <div style="height:1400px"></div><h2 id="section">指定章节</h2>
        </body></html>
        """
        try write(page, html)
        try write("controls.js", """
        const slider = document.querySelector('#seek');
        const dot = document.querySelector('#scene circle');
        const play = document.querySelector('#play');
        let playing = false;
        function paint(n) { slider.value = n; dot.setAttribute('cx', String(10+n/10)); }
        play.onclick = () => {
            playing = !playing;
            play.dataset.state = playing ? 'playing' : 'paused';
            if (playing) paint(200);
        };
        slider.oninput = () => paint(Number(slider.value));
        window.controlsReady = true;
        """)
        let image = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMB/ahVM1kAAAAASUVORK5CYII="
        try Data(base64Encoded: image)!.write(to: dir.appendingPathComponent("pixel.png"))
        try write("private.md", "window.leaked = true")
        try write("more.htm", "<!doctype html><meta charset='utf-8'><h1 id='details'>第二页</h1>")
        for ext in ["html", "js"] {
            let file = project.url.appendingPathComponent("other." + ext)
            try Data("window.leaked = true".utf8).write(to: file)
            try fm.createSymbolicLink(at: dir.appendingPathComponent("escape." + ext), withDestinationURL: file)
        }

        let model = Workspace(initialRoot: root)
        model.open(project, at: .doc("memo.md"))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 920, height: 660),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: ProjectDetail(m: model, p: project))
        window.contentView = host
        defer { window.contentView = nil }
        func wait(_ label: String, until test: () async throws -> Bool) async throws {
            for _ in 0..<160 {
                host.layoutSubtreeIfNeeded()
                if try await test() { return }
                try await Task.sleep(for: .milliseconds(60))
            }
            let current = find(WKWebView.self, in: host)?.url?.absoluteString ?? "无网页视图"
            throw Failure(label + "，当前页面 " + current + " " + (model.error ?? ""))
        }
        try await wait("普通文档未使用原生阅读器") {
            find(NativeReaderView.self, in: host) != nil && find(WKWebView.self, in: host) == nil
        }
        try model.openAsset(url, fragment: "section")
        try await wait("未加载本地 HTML 组件") {
            guard let web = find(WKWebView.self, in: host) else { return false }
            return web.url?.scheme == "feynman-report" && web.url?.fragment == "section" && !web.isLoading
        }
        guard let web = find(WKWebView.self, in: host), !web.configuration.websiteDataStore.isPersistent else {
            throw Failure("未使用隔离的临时网页环境")
        }
        func check(_ script: String, _ label: String) async throws {
            guard try await web.evaluateJavaScript(script) as? Bool == true else { throw Failure(label) }
        }
        try await wait("同目录脚本、图片或锚点未加载") {
            try await web.evaluateJavaScript("""
                document.readyState === 'complete' && window.controlsReady === true &&
                document.querySelector('#logo').naturalWidth === 1 && location.hash === '#section' && scrollY > 0
            """) as? Bool == true
        }
        try await check("window.blocked === 2 && !window.leaked && !window.webkit?.messageHandlers?.reader",
                        "普通文档或越界脚本被读取，或网页获得了笔记接口")
        func hasWarning(_ view: NSView) -> Bool {
            if let button = view as? NSButton, !button.isHidden, button.toolTip?.contains("missing.png") == true { return true }
            return view.subviews.contains { hasWarning($0) }
        }
        guard hasWarning(host), HTMLReportHost.focusSearch(in:host) else { throw Failure("缺少资源提示或页内查找入口") }
        try await check("""
            (() => {
                const button = document.querySelector('#play'), circle = document.querySelector('#scene circle');
                const seek = document.querySelector('#seek');
                const start = circle.getAttribute('cx');
                button.click();
                if (start === circle.getAttribute('cx') || button.dataset.state !== 'playing') return false;
                button.click();
                if (button.dataset.state !== 'paused') return false;
                seek.value = '900';
                seek.dispatchEvent(new Event('input'));
                window.keptState = 'still-here';
                return circle.getAttribute('cx') === '100';
            })()
        """, "播放、暂停、SVG 更新或滑块跳转失败")
        model.refresh()
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(250))
        guard find(WKWebView.self, in: host) === web else { throw Failure("资料刷新重建了交互页") }
        try await check("window.keptState === 'still-here' && document.querySelector('#seek').value === '900'",
                        "资料刷新后交互状态丢失")
        for id in ["note", "outside"] {
            _ = try await web.evaluateJavaScript("document.getElementById('\(id)').click(); true")
            try await Task.sleep(for: .milliseconds(200))
            try await check("window.keptState === 'still-here' && location.hash === '#section'", "越权导航 " + id)
        }
        _ = try await web.evaluateJavaScript("document.getElementById('next').click(); true")
        try await wait("新窗口链接没有在原页面打开") {
            guard find(WKWebView.self, in: host) === web, web.url?.lastPathComponent == "more.htm",
                  web.url?.fragment == "details", !web.isLoading else { return false }
            return try await web.evaluateJavaScript("document.querySelector('#details')?.textContent === '第二页'") as? Bool == true
        }
        model.go(.doc("memo.md"))
        try await wait("切回普通文档后仍有网页视图") {
            find(WKWebView.self, in: host) == nil && find(NativeReaderView.self, in: host) != nil
        }
        let registered = try model.registerMaterial("project:references/files/" + page)
        model.go(.entry(registered.id))
        try await wait("已登记 HTML 不能在原页面交互") {
            guard let report = find(WKWebView.self, in:host), !report.isLoading else { return false }
            return try await report.evaluateJavaScript("window.controlsReady === true") as? Bool == true
        }
        guard try Data(contentsOf: url) == Data(html.utf8) else { throw Failure("原始网页被修改") }
        print("通过原生阅读器与交互网页切换、同目录脚本和图片、SVG 播放与跳转、锚点、刷新保留状态、页内链接及文件隔离")
    }
}
