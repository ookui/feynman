import SwiftUI
import WebKit
import JavaScriptCore

@main struct PageLinkTests {
    @MainActor static func main() async throws {
        let root = fm.temporaryDirectory.appendingPathComponent("feynman-links-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let folder = root.appendingPathComponent("Library")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data().write(to: root.appendingPathComponent("AGENTS.md"))
        let name = "HBM [专题] 100% #1(终).md"
        let asset = folder.appendingPathComponent(name)
        try Data("# 库内文件".utf8).write(to: asset)
        let project = try Files.create(root, title: "链接测试", intent: "")
        let entry = Entry(kind: .references, title: "来源 [甲]")
        try Data(entry.encoded().utf8).write(to: Files.child(project.url, entry.path))
        let path = "memo.md"
        let note = try Files.child(project.url, path)
        let original = "前半后半"
        try Data(original.utf8).write(to: note)
        let m = Workspace(initialRoot: root)
        m.open(project, at: .doc(path))
        let files = PageLink.files(workspace: root, project: project.url, lakehouse: root, excluding: Set(m.snapshot.all.map(\.path)))
        let matches = files.filter { $0.title == name }
        guard matches.count == 1, let link = matches.first, link.href.contains("%23"), link.href.contains("%25"),
              files.allSatisfy({ $0.detail != entry.path }) else { throw Failure("库内文件、去重或路径编码错误") }
        let page = PageLink.page(entry.title, .entry(entry.id), in: project)
        m.follow(page.href, from: path)
        guard m.place == .entry(entry.id) else { throw Failure("References 目标错误") }
        m.follow(link.href, from: path)
        guard m.place == .doc("library:Library/" + name) else { throw Failure("文件打开错误 " + m.place.key + " / " + link.href + " / " + (m.error ?? "")) }
        m.follow(PageLink.page("网页链接", .webLinks, in: project).href, from: path)
        guard m.place == .webLinks else { throw Failure("页面地址未能回到目标") }
        let js = JSContext()!
        for name in ["marked.umd", "page-links"] {
            js.evaluateScript(try String(contentsOf: URL(fileURLWithPath: "Resources/" + name + ".js"), encoding: .utf8))
        }
        js.setObject(link.fields, forKeyedSubscript: "link" as NSString)
        guard js.evaluateScript("marked.lexer(markdownPageLink(link))[0].tokens[0].href === link.href && typedLink('#section').href === '#section'").toBool() else {
            throw Failure("Markdown 链接或网页地址解析错误")
        }
        print("PASS 页面、References、库内文件检索、特殊字符路径与链接解析")
        guard CommandLine.arguments.contains("--webkit") else { return }
        m.go(.doc(path))
        let window = NSWindow(contentRect: NSRect(x:0,y:0,width:800,height:500), styleMask: [.titled], backing: .buffered, defer:false)
        window.contentView = NSHostingView(rootView: ProjectDetail(m:m, p:project))
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        func wait(_ expression: String) async throws {
            for _ in 0..<160 {
                if let web = m.readerWeb, (try? await web.evaluateJavaScript(expression) as? Bool) == true { return }
                try await Task.sleep(for: .milliseconds(50))
            }
            throw Failure("超时 " + expression + " " + (m.error ?? ""))
        }
        func run(_ script: String, _ arguments: [String: Any] = [:]) async throws {
            guard let web = m.readerWeb else { throw Failure("阅读器未加载") }
            let _: Any? = try await web.callAsyncJavaScript(script, arguments: arguments, in:nil, contentWorld:.page)
        }
        try await wait("document.querySelector('#doc p')?.textContent === '前半后半' && typedLink('www.example.com').href === 'https://www.example.com/'")
        try await run("""
            const r = document.createRange(); r.setStart(article.querySelector('p').firstChild,2); r.collapse(true);
            const box = r.getBoundingClientRect(); return dropPageLink(file,link,box.left,box.top+box.height/2);
            """, ["link":page.fields])
        try await wait("typeof editor !== 'undefined' && editor.getText().startsWith('前半[') && editor.getText().endsWith('后半')")
        try await run("editor.action('edit.undo'); editor.locate(0,2)")
        m.editorCommand("edit.link")
        try await wait("document.querySelector('#page-link-picker').open")
        try await run("""
            const input = document.querySelector('#page-link-picker input');
            input.value = 'HBM'; input.dispatchEvent(new Event('input'));
            """)
        try await wait("document.querySelector('#page-link-results strong')?.textContent.includes('HBM')")
        try await run("document.querySelector('#page-link-results [role=option]').click()")
        try await wait("editor.getText().startsWith('[前半](feynman:') && editor.getText().endsWith(')后半')")
        try await run("dropPageLink(session.file,link,20,innerHeight-1)", ["link":page.fields])
        try await wait("editor.getText().includes('feynman:')")
        guard m.finishInlineNote() else { throw Failure("正文保存失败") }
        try await wait("document.querySelectorAll('#doc a').length === 2")
        guard let copied = m.snapshot.entries.first(where: { $0.title == name }), let source = copied.assets.first,
              source.hasPrefix("project:references/files/"), m.snapshot.citations[copied.id]?.contains(path) == true,
              try Data(contentsOf: m.assetURL(source)) == Data(contentsOf: asset) else { throw Failure("库内附件导入或关联失败") }
        try await run("article.querySelector('a[href=' + JSON.stringify(href) + ']').click()", ["href":"feynman:" + copied.id])
        for _ in 0..<100 where m.place != .entry(copied.id) { try await Task.sleep(for: .milliseconds(50)) }
        guard m.place == .entry(copied.id) else { throw Failure("附件链接未打开 References") }
        print("PASS WebKit 阅读与编辑视图按位置插入、撤销、菜单搜索选中、保留选区、保存及点击跳转")
    }
}
