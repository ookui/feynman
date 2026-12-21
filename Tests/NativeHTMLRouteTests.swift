import Foundation

// This tests navigation and file ownership only. No browser, application window,
// network URL, or user project is opened.
@main @MainActor struct NativeHTMLRouteTests {
    static func main() throws {
        let root = fm.temporaryDirectory.appendingPathComponent("HTML-routes-" + UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let topic = try Files.create(root, title: "网页资料", intent: "")
        let stock = try Files.createStock(root, name: "测试公司", ticker: "EX", link: nil)
        let page = "<html><body><a id='section'>正文</a></body></html>"
        let files = ["演示 页面.HTML", "references/files/未登记.htm", "references/files/网页存档.MHT"]
        for path in files { try Files.save(Files.child(topic.url, path), page, expected: nil) }
        let library = try Files.child(root, "共享.html")
        try Files.save(library, page, expected: nil)
        let companyPage = "documents/股价演示.html"
        try Files.save(Files.child(stock.url, companyPage), page, expected: nil)
        try Files.save(Files.child(stock.url, "documents/模型.xlsx"), "", expected: nil)
        let model = Workspace(initialRoot: root)
        model.open(topic, at: .overview)
        func check(_ value: Bool, _ label: String) throws {
            guard value else { throw Failure(label + (model.error.map { " " + $0 } ?? "")) }
        }

        let before = model.snapshot.entries.map(\.id)
        for path in files + ["library:共享.html"] {
            let url = try model.documentURL(path)
            try model.openAsset(url, fragment: "section")
            try check(model.place == .doc(path) && model.valid(model.place) &&
                      model.headingFragment == "section", "工作区网页路由失败 " + path)
            model.beginInlineNote(path)
            try check(!model.canEditNote(path) && model.inlineNote == nil && model.displayedEntry == nil,
                      "裸网页不能新建草稿或产生登记 " + path)
            try check(try Files.contents(url) == page, "原件被改写 " + path)
        }
        model.navigate(.back)
        try check(model.place == .doc(files.last!), "网页返回历史丢失")
        model.navigate(.forward)
        try check(model.place == .doc("library:共享.html"), "网页前进历史丢失")
        model.openSearchItem(ProjectSearchItem(target: .material("project:" + files[1]), title: "未登记", kind: .references))
        try check(model.place == .doc(files[1]), "搜索打开网页错误")
        model.refresh()
        try check(model.snapshot.entries.map(\.id) == before, "只读查看网页意外创建了登记文件")

        let ref = try model.registerMaterial("project:" + files[1])
        try model.openAsset(model.documentURL(files[1]), fragment: "section")
        try check(model.displayedEntry?.id == ref.id && model.headingFragment == "section", "已登记资料页丢失")
        try check(model.snapshot.sources(for: ref).contains("project:" + files[1]), "资料页来源丢失")

        let evidence = PageLink.researchURL(projectID: stock.id, target: "file:" + companyPage, fragment: "section")
        try model.followEvidence(evidence.absoluteString)
        try check(model.project?.id == stock.id && model.place == .doc(companyPage) &&
                  model.headingFragment == "section", "跨项目打开公司网页未保留锚点")
        model.go(.overview)
        var external: [URL] = []
        model.openStockFile(companyPage) { external.append($0); return true }
        try check(external.isEmpty && model.place == .doc(companyPage), "公司网页使用了外部程序")
        model.openStockFile("documents/模型.xlsx") { external.append($0); return true }
        try check(external.map(\.lastPathComponent) == ["模型.xlsx"], "非网页公司文档的打开方式改变")

        try check(!model.valid(.doc("documents/../演示.html")), "允许相对路径越界")
        let outside = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".html")
        try Files.save(outside, page, expected: nil)
        defer { try? fm.removeItem(at: outside) }
        let symlink = stock.url.appendingPathComponent("documents/outside.html")
        try fm.createSymbolicLink(at: symlink, withDestinationURL: outside)
        try check(!model.valid(.doc("documents/outside.html")), "允许符号链接越界")
        let current = model.place
        var refused = false
        do { try model.openAsset(symlink) } catch { refused = true }
        try check(refused && model.place == current, "越界链接仍触发导航")
        let blocked = stock.url.appendingPathComponent("concepts")
        try fm.createDirectory(at: blocked, withIntermediateDirectories: true)
        try Files.save(Files.child(blocked, "hidden.html"), page, expected: nil)
        try check(!model.valid(.doc("concepts/hidden.html")), "公司项目允许打开已禁用的专题目录")
        print("通过 HTML/MHTML 只读路由、历史导航、搜索、已登记资料、跨项目公司文档及路径隔离")
    }
}
