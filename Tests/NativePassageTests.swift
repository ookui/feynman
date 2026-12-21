import AppKit

@main @MainActor struct NativePassageTests {
    static func main() throws {
        _ = NSApplication.shared
        let root = fm.temporaryDirectory.appendingPathComponent("NativePassages-" + UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let project = try Files.create(root, title: "引文", intent: "")
        let body = "# 成本与利润\n\n> 😀 **合约** 增长\n> 后续。\n\n## AI 硬件\n\n先例，**合约**确认。\n\n| 企业 | 交付 |\n| --- | --- |\n| 甲 | 计划 |"
        let ns = body as NSString
        let entry = Entry(kind: .concepts, title: "研究", body: body)
        try Data(entry.encoded().utf8).write(to: Files.child(project.url, entry.path))
        let m = Workspace(initialRoot: root)
        m.open(project, at: .entry(entry.id))
        let reader = NativeReaderView(model: m)
        defer { reader.detach() }
        reader.present(path: entry.path, body: body, editable: false, extract: true)
        let first = ns.range(of: "合约")
        let second = ns.range(of: "合约", options: .backwards)
        let table = ns.range(of: "计划")
        guard let a = reader.extractionAnchor(for: second), a.quote == "合约", a.section == "AI 硬件",
              let b = reader.extractionAnchor(for: table), b.quote == "计划" else { throw Failure("引文提取失败") }
        reader.marks = [a,b].map { Mark(id: entry.id, kind: "concepts", title: "测试", anchor: $0) }
        reader.refreshPassages()
        guard reader.passages.map({ $0.0 }).contains(second), !reader.passages.map({ $0.0 }).contains(first),
              reader.passages.map({ $0.0 }).contains(table) else { throw Failure("重复引文和表格引文位置错误") }
        let menu = NSMenu()
        reader.addExtractionItems(to: menu, selection: first)
        guard menu.items.map({ $0.title }) == ["概念","实体","事件","问题"] else { throw Failure("划选菜单缺项") }
        m.headingFragment = "ai-硬件"
        guard reader.destination()?.location == ns.range(of: "## AI").location else { throw Failure("标题定位失败") }
        reader.showSearch(SearchOccurrence(path: entry.path, start: table.location, length: table.length, page: nil, before:"", match:"计划", after:""))
        guard reader.destination() == table else { throw Failure("单元格搜索失败") }
        reader.shiftPassages(NSRange(location: 0, length: 0), by: 2)
        guard reader.searchRange?.location == table.location + 2 else { throw Failure("编辑位置追踪失败") }
        print("PASS 原生引文、唯一定位、表格、标题导航、搜索和划选菜单")
    }
}
