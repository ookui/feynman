import AppKit

// Build with -D FEYNMAN_TESTS and all application sources. No NSWindow or
// real user notebook is required. Use -O when collecting input timings.
@main @MainActor struct NativeReaderTests {
    static func main() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Feynman-Native-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let project = try Files.create(root, title: "原生编辑回归", intent: "")
        let quote = "> 前缀 **光模块** 与 😀光源。\n> 第二行继续。"
        let table = "| 公司 | 进度 |\n| --- | --- |\n| 甲 | 计划 |"
        let original = "甲😀乙\n\n" + quote + "\n\n" + table + "\n\n表格后正文。"
        let entry = Entry(kind: .concepts, title: "原位编辑", body: original)
        try Files.write(entry, in: project.url)
        let images = (0..<16).map { n in
            "<svg xmlns='http://www.w3.org/2000/svg' width='280' height='100'><title>图\(n)</title><circle cx='50' cy='50' r='40'/></svg>"
        }
        let paragraphs = (0..<500).map { "第\($0)段正文。**重点**与[链接](https://example.org)。" }
        let content = (["开始"] + paragraphs + images + [table]).joined(separator: "\n\n")
        let large = Entry(kind: .concepts, title: "输入性能", body: content)
        try Files.write(large, in: project.url)
        let model = Workspace(initialRoot: root)
        model.open(project, at: .entry(entry.id))
        let view = NativeReaderView(model: model)
        model.noteReader = view
        defer { view.detach() }
        let text = view.text
        func verify(_ condition: Bool, _ label: String) throws {
            guard condition else { throw Failure(label + " " + (model.error ?? model.inlineNote?.status ?? "")) }
        }
        func layout() {
            view.layoutSubtreeIfNeeded()
            if let container = text.textContainer { text.layoutManager?.ensureLayout(for: container) }
            view.positionBlocks()
        }
        func publish(_ editable: Bool) {
            view.present(path: entry.path, body: original, editable: editable, extract: true)
            layout()
        }
        func tableView() throws -> NativeTableView {
            guard let grid = view.blocks.compactMap({ $0.view as? NativeTableView }).first else {
                throw Failure("未生成原生表格")
            }
            return grid
        }
        func disk(_ e: Entry) throws -> String? { try model.text(e.path).map { Document($0).body } }
        publish(false)
        try verify(!text.isEditable && !view.ensureDraft() && model.inlineNote == nil, "只读页错误开启草稿")
        let grid = try tableView()
        try verify(!grid.isEditable && !grid.perform(command: "rowBelow"), "只读表格允许修改")
        try verify(NativeMarkdown.projection(view.storage).locate(quote: "光模块", prefix: "前缀 ", suffix: " 与") ==
                   (original as NSString).range(of: "光模块"), "引用的显示文字无法定位到原 Markdown")
        for term in ["第二行", "计划"] {
            let span = (original as NSString).range(of: term)
            model.searchLanding = SearchOccurrence(path: entry.path, start: span.location, length: span.length, page: nil,
                                                   before: "", match: term, after: "")
            model.searchNavigation = UUID()
            publish(false)
            try verify(view.lastHit?.start == span.location && view.searchRange == span, "项目搜索定位错误 " + term)
        }
        model.searchLanding = nil
        model.searchNavigation = nil
        publish(true)
        try verify(text.isEditable && view.ensureDraft(), "无法开始原位编辑")
        view.focusText(at: 1)

        // Exercise NSTextInputClient directly, including the uncommitted interval.
        text.insertText("😁", replacementRange: NSRange(location: 1, length: 2))
        text.setMarkedText("zhong", selectedRange: NSRange(location: 5, length: 0),
                           replacementRange: NSRange(location: 3, length: 0))
        try verify(text.hasMarkedText(), "输入法组合状态丢失")
        publish(true)
        try verify(text.hasMarkedText() && (try disk(entry)) == original, "组合输入被刷新或提前保存")
        try verify(!model.finishInlineNote() && model.inlineNote != nil, "组合输入中提前结束草稿")
        text.insertText("中文", replacementRange: text.markedRange())
        var expected = original.replacingOccurrences(of: "甲😀乙", with: "甲😁中文乙")
        try verify(text.string == expected && model.inlineNote?.text == expected, "中文提交或表情 UTF-16 位置错误")

        let span = (expected as NSString).range(of: "光模块")
        view.focusText(at: span.location)
        text.breakUndoCoalescing()
        view.edits.removeAllActions()
        view.replace(span, with: "激光器")
        let revised = expected.replacingOccurrences(of: "光模块", with: "激光器")
        try verify(text.string == revised && model.inlineNote?.text == revised, "引用段替换偏移")
        view.undoEdit(redo: false)
        try verify(text.string == expected && model.inlineNote?.text == expected, "撤销未同步草稿")
        view.undoEdit(redo: true)
        try verify(text.string == revised && model.inlineNote?.text == revised, "重做未同步草稿")
        expected = revised

        let editableGrid = try tableView()
        try verify(editableGrid.isEditable, "切换编辑后表格仍只读")
        view.applying = true
        editableGrid.pasteCells("禁止写入")
        let deleted = editableGrid.perform(command: "deleteTable")
        view.applying = false
        try verify(!deleted && editableGrid.markdown == table && text.string == expected, "草稿不可用时表格仍单独修改")
        editableGrid.focus(row: 1, column: 1)
        editableGrid.pasteCells("已完成")
        expected = expected.replacingOccurrences(of: "计划", with: "已完成")
        try verify(text.string == expected && model.inlineNote?.text == expected, "单元格更新未回写正文")
        view.focusText(at: text.string.utf16.count)
        text.insertText("末字", replacementRange: text.selectedRange())
        expected += "末字"
        try verify(model.finishInlineNote(), "保存失败")
        try verify(try disk(entry) == expected, "保存回读不一致")
        model.go(.doc("memo.md"))
        view.present(path: "memo.md", body: "", editable: true)
        model.go(.entry(entry.id))
        view.present(path: entry.path, body: model.snapshot.resolve(entry.id)?.body ?? "", editable: true)
        try verify(text.string == expected && (try tableView()).markdown.contains("已完成"), "切页后丢失正文或表格修改")
        print("通过原生只读、搜索、引用、中文组合输入、表情、撤销重做、表格回写与保存重开")

        model.go(.entry(large.id))
        let start = DispatchTime.now().uptimeNanoseconds
        view.present(path: large.path, body: content, editable: true)
        layout()
        let initial = DispatchTime.now().uptimeNanoseconds - start
        let media = view.blocks.filter { $0.view is NativeMediaView }
        try verify(media.count == images.count, "长文 SVG 数量不一致，实际 \(media.count)")
        let views = view.blocks.map { ObjectIdentifier($0.view) }
        try verify(view.ensureDraft(), "长文无法打开草稿")
        view.focusText(at: 0)
        let clock = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<100 { text.insertText("字", replacementRange: text.selectedRange()) }
        let input = DispatchTime.now().uptimeNanoseconds
        layout()
        let after = DispatchTime.now().uptimeNanoseconds
        try verify(view.blocks.map { ObjectIdentifier($0.view) } == views, "普通输入重建了 SVG 或表格视图")
        let typed = String(repeating: "字", count: 100) + content
        try verify(text.string == typed && model.inlineNote?.text == typed, "连续输入后草稿不一致")
        print(String(format: "长文 500 段、16 张 SVG、1 张表格。首次文本与模块布局 %.2f ms，连续插入 100 字 %.2f ms，末次布局 %.2f ms（不含屏幕绘制和异步图片解码）。",
                     Double(initial) / 1e6, Double(input - clock) / 1e6, Double(after - input) / 1e6))
        for _ in 0..<60 {
            if try disk(large) == typed { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        try verify(try disk(large) == typed, "停顿后未自动保存")
        var timings = [Double]()
        for _ in 0..<30 {
            let stamp = DispatchTime.now().uptimeNanoseconds
            text.insertText("文",replacementRange:text.selectedRange())
            layout()
            timings.append(Double(DispatchTime.now().uptimeNanoseconds - stamp)/1e6)
        }
        timings.sort()
        print(String(format:"逐字强制布局 30 次，中位数 %.2f ms，P95 %.2f ms（不含屏幕合成）。",timings[15],timings[28]))
        timings.removeAll()
        let initialFrame = media[0].view.frame
        for _ in 0..<30 {
            let stamp = DispatchTime.now().uptimeNanoseconds
            text.insertText("文", replacementRange: text.selectedRange())
            view.layoutSubtreeIfNeeded()
            view.positionBlocks(visibleOnly: true)
            timings.append(Double(DispatchTime.now().uptimeNanoseconds - stamp)/1e6)
        }
        timings.sort()
        print(String(format: "逐字可视区域布局 30 次，中位数 %.2f ms，P95 %.2f ms（不含屏幕合成）。",timings[15],timings[28]))
        try verify(initialFrame == media[0].view.frame, "屏幕外图片在输入时触发定位")
        view.contentView.scroll(to: NSPoint(x: 0, y: max(0, initialFrame.minY - 100)))
        view.positionBlocks(visibleOnly: true)
        let updatedFrame = media[0].view.frame
        layout()
        try verify(updatedFrame == media[0].view.frame && updatedFrame.minY > initialFrame.minY,
                   "滚动到图片后位置与全文布局不符")
        try verify(model.finishInlineNote(), "自动保存后无法结束编辑")
        print("通过长文输入复用视图及自动保存")
        model.go(.doc("memo.md"))
        let existing = try model.text("memo.md") ?? ""
        view.present(path:"memo.md",body:Document(existing).body,editable:true)
        try verify(view.ensureDraft(), "新建备忘录草稿失败")
        view.replace(view.documentRange, with:"草稿")
        try Files.save(Files.child(project.url,"memo.md"),"外部修改",expected:existing)
        try verify(!model.finishInlineNote() && model.inlineNote?.diskVersion == "外部修改" &&
                   model.inlineNote?.text == "草稿", "外部保存冲突没有拦截")
        try verify(try model.text("memo.md") == "外部修改", "外部修改被覆盖")
        print("通过并发修改保护")
    }
}
