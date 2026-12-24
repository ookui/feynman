import Foundation

@main struct NativeSearchIndexTests {
    static func check(_ value: Bool, _ message: String) throws {
        if !value { throw Failure(message) }
    }

    static func main() throws {
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let report = "reports/base.md"
        let url = root.appendingPathComponent(report)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let prefix = "---\ntitle: \"季报\"\n---\n"
        try Data((prefix + "🚀甲乙硅光模块，丙").utf8).write(to: url)
        let mtime = try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate!

        var a = Entry(kind: .concepts, title: "AI", body: "é🚀出处。產能 開支")
        a.anchors = [Anchor(report: report, section: "供应", quote: "硅光模块")]
        var b = Entry(kind: .questions, title: "资本开支", body: "ＡＩ 資本開支。𠀀")
        b.anchors = a.anchors
        let c = Entry(kind: .events, title: "远期", body: "Open-AI 资本开支 存量")
        var snapshot = Snapshot()
        snapshot.all = [a, b, c]
        snapshot.reports = [report]
        let first = ProjectSearchIndex(snapshot: snapshot, root: root, previous: .init())
        let same = ProjectSearchIndex(snapshot: snapshot, root: root, previous: first)

        // Check all compact/ICU paths against original spellings, not against
        // the filter. In particular the raw and folded tests must be independent.
        let initial = same.results("硅光模块", document: report)
        try check(initial.map(\.item.target) == [.entry(a.id), .entry(b.id), .document(report)] &&
                  initial.allSatisfy { $0.occurrences.first?.start == 4 && $0.occurrences.first?.path == report },
                  "引文和原报告保留同一 UTF-16 偏移及顺序")
        try check(same.results("资本开支").map(\.item.target) == [.entry(b.id), .entry(c.id)], "简繁与标题优先")
        try check(same.results("AI 产能").first?.item.target == .entry(a.id), "标题与正文分别命中")
        try check(same.results("资开支").contains { $0.item.target == .entry(c.id) }, "省略汉字的模糊命中")
        try check(same.results("开支 产能").first?.item.target == .entry(a.id), "倒序关键词")
        try check(same.results("𠀀").first?.occurrences.first?.length == 2, "非 BMP 汉字偏移")
        var options = ProjectSearchOptions()
        options.field = .body
        options.exact = true
        for query in ["資本開支", "资本开支", "產能", "Open-AI", "𠀀", "不存在"] {
            let regex = options.matcher(query)!
            let expected = snapshot.entries.compactMap { item -> [NSRange]? in
                let matches = regex.matches(in: item.body, range: NSRange(item.body.startIndex..., in: item.body))
                return matches.isEmpty ? nil : matches.map(\.range)
            }
            let actual = same.results(query, entriesOnly: true, options: options).map {
                $0.occurrences.map { NSRange(location: $0.start, length: $0.length) }
            }
            try check(actual == expected, "严格检索与 ICU 对照失败，关键词 " + query)
        }
        options.isRegex = true
        try check(same.results("不存在|存量", options: options).first?.item.target == .entry(c.id), "正则分支不预筛")

        try Data((prefix + "🚀甲硅光模块，乙丙").utf8).write(to: url)
        try fm.setAttributes([.modificationDate: mtime], ofItemAtPath: url.path)
        a.body = "e\u{301}🚀出处。產能 開支"
        a.path = "concepts/moved.md"
        b.title = "新标题"
        snapshot.all = [b, a]
        let changed = ProjectSearchIndex(snapshot: snapshot, root: root, previous: same)
        let moved = changed.results("硅光模块", document: report)
        try check(moved.map(\.item.target) == [.entry(b.id), .entry(a.id), .document(report)] &&
                  moved.allSatisfy { $0.occurrences.first?.start == 3 }, "同尺寸、同时间报告更新后引文偏移与排序")
        let location = changed.results("出处").first?.occurrences.first
        try check(location?.start == 4 && location?.path == a.path, "条目移动和原文偏移")
        try check(changed.results("存量").isEmpty && changed.results("新标题").first?.titleMatch == true,
                  "删除与更名同步")
        a.body = "é🚀出处。產能 開支"
        snapshot.all = [a, b]
        let equivalent = ProjectSearchIndex(snapshot: snapshot, root: root, previous: changed)
        try check(equivalent.results("出处").first?.occurrences.first?.start == 3,
                  "同路径规范等价但长度不同的正文不能复用旧偏移")
        snapshot.reports = []
        try fm.removeItem(at: url)
        let missing = ProjectSearchIndex(snapshot: snapshot, root: root, previous: equivalent)
        try check(missing.results("硅光模块", document: report).isEmpty &&
                  missing.results("供应").map(\.item.target) == [.entry(a.id), .entry(b.id)], "失效引文回退到条目原文")
        let file = root.appendingPathComponent("original.txt")
        let link = root.appendingPathComponent("linked.txt")
        try Data("附件甲".utf8).write(to: file)
        try fm.createSymbolicLink(at: link, withDestinationURL: file)
        snapshot.unlistedMaterials = ["project:original.txt", "project:linked.txt"]
        let attached = ProjectSearchIndex(snapshot: snapshot, root: root, previous: missing)
        for path in ["original.txt", "linked.txt"] {
            let found = attached.results("附件甲", document: path)
            try check(found.map(\.item.target) == [.material("project:" + path)] && found.first?.occurrences.first?.path == path,
                      "同一实际文件的不同项目路径应分别定位")
        }
        try Data("附件已更新".utf8).write(to: file)
        let updated = ProjectSearchIndex(snapshot: snapshot, root: root, previous: attached)
        try check(updated.results("附件甲").isEmpty && updated.results("附件已更新").count == 2, "附件更新使两个路径的缓存失效")
        print("PASS 增量索引、简繁预筛与 ICU 对照、引文更新、附件路径和 UTF-16 偏移")
    }
}
