import AppKit

@main struct PageLinkTests {
    @MainActor static func main() async throws {
        _ = NSApplication.shared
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
        guard PageLink.typed("www.example.com")?.href == "https://www.example.com/",
              PageLink.typed("https://example.com/a b")?.href == "https://example.com/a%20b",
              PageLink.typed("#section")?.href == "#section",
              PageLink.typed("../relative.md")?.href == "../relative.md",
              PageLink.typed("https://") == nil,
              PageLink.typed("javascript:alert(1)") == nil else { throw Failure("手工链接解析错误") }
        let exact = PageLink(title: "HBM", href: "feynman:hbm", detail: "专题")
        let catalog = [link, exact, link, page]
        guard PageLink.results(for: "ｈｂｍ", in: catalog) == [exact, link],
              PageLink.results(for: "HBM 100%", in: catalog) == [link],
              PageLink.results(for: "files/报告.pdf", in: catalog).first?.href == "files/报告.pdf",
              PageLink.results(for: "www.example.com", in: catalog).first?.href == "https://www.example.com/"
        else { throw Failure("页面与文件搜索排序、去重或手工地址错误") }
        let rendered = NSTextStorage(string: link.markdown(label: ""))
        NativeMarkdown.style(rendered, range: NSRange(location: 0, length: rendered.length), active: nil, path: path)
        guard rendered.attribute(.link, at: 1, effectiveRange: nil) as? String == link.href,
              page.markdown(label: "") == #"[来源 \[甲\]](<feynman:\#(entry.id)>)"# else {
            throw Failure("特殊字符转义或链接目标错误")
        }
        print("通过页面、References、库内文件检索、特殊字符路径与原生链接解析")

        m.go(.doc(path))
        let view = NativeReaderView(model: m)
        m.noteReader = view
        defer { view.detach() }
        let middle = NSRange(location: 2, length: 0)
        view.present(path: path, body: original, editable: false)
        guard !view.insertLink(page, range: middle), m.inlineNote == nil else { throw Failure("只读页插入了链接") }
        view.present(path: path, body: original, editable: true)
        guard !view.insertLink(page, range: NSRange(location: NSNotFound, length: 0)),
              view.insertLink(page, range: middle),
              view.text.string == "前半" + page.markdown(label: "") + "后半" else { throw Failure("正文位置插入错误") }
        view.undoEdit(redo: false)
        guard view.text.string == original else { throw Failure("链接插入无法撤销") }
        guard view.insertLink(link, range: NSRange(location: 0, length: 2)),
              view.text.string.hasPrefix("[前半](feynman:"), view.text.string.hasSuffix(")后半"),
              view.insertLink(page, range: NSRange(location: view.storage.length, length: 0)),
              m.finishInlineNote() else { throw Failure("保留选区或保存失败") }
        guard let copied = m.snapshot.entries.first(where: { $0.title == name }), let source = copied.assets.first,
              source.hasPrefix("project:references/files/"), m.snapshot.citations[copied.id]?.contains(path) == true,
              try Data(contentsOf: m.assetURL(source)) == Data(contentsOf: asset),
              try Files.contents(note) == view.text.string else { throw Failure("库内附件导入或关联失败") }
        m.follow("feynman:" + copied.id, from: path)
        guard m.place == .entry(copied.id) else { throw Failure("附件链接未打开 References") }
        print("通过原生阅读与编辑按位置插入、撤销、保留选区、保存及点击跳转")
    }
}
