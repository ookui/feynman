import AppKit

@main @MainActor struct NativeSpacingTests {
    static func main() throws {
        _ = NSApplication.shared
        func check(_ condition: Bool, _ reason: String) throws {
            if !condition { throw Failure(reason) }
        }
        let image = "![图](assets/a.svg)"
        let grid = NativeTableModel.create(rows: 2, columns: 2)
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let project = try Files.create(root, title: "空行回归", intent: "")
        let original = "前😀\n\n" + image + String(repeating: "\n", count: 24) + "中\n\n" +
            image + String(repeating: "\n", count: 15) + "后文\n\n\n\n结尾"
        let entry = Entry(kind: .entities, title: "图文", body: original)
        let url = project.url.appendingPathComponent(entry.path)
        let saved = try Data(entry.encoded().utf8)
        try saved.write(to: url)
        let assets = url.deletingLastPathComponent().appendingPathComponent("assets")
        try fm.createDirectory(at: assets, withIntermediateDirectories: true)
        let svg = "<svg xmlns='http://www.w3.org/2000/svg' width='280' height='100'><circle cx='50' cy='50' r='40'/></svg>"
        try Data(svg.utf8).write(to: assets.appendingPathComponent("a.svg"))
        let model = Workspace(initialRoot: root)
        model.open(project, at: .entry(entry.id))
        let reader = NativeReaderView(model: model)
        defer { reader.detach() }
        model.noteReader = reader
        let text = reader.text
        reader.present(path: entry.path, body: original, editable: true)
        try check(reader.ensureDraft() && reader.blocks.count == 2, "图片草稿未打开")
        func top(_ position: Int) -> CGFloat {
            let lm = text.layoutManager!
            lm.ensureLayout(for: text.textContainer!)
            reader.positionBlocks()
            let rect = lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: position), effectiveRange: nil)
            return rect.minY + text.textContainerOrigin.y
        }
        func gap(_ index: Int, _ next: String) -> CGFloat {
            let y = top(reader.source.range(of: next).location)
            return y - reader.blocks[index].view.frame.maxY
        }
        for (index, next) in ["中", "后文"].enumerated() {
            let distance = gap(index, next)
            try check((10...16).contains(distance), "连续空行未收紧，间距 \(distance)")
            let caret = NSMaxRange(reader.blocks[index].range) + 5
            reader.focusText(at: caret)
            try check(gap(index, next) > 100 && text.selectedRange().location == caret, "编辑时未展开空行或光标偏移")
            reader.focusText(at: 0)
            try check(abs(gap(index, next) - distance) < 1, "离开空行后间距未还原")
        }
        for index in 0..<10 {
            guard let media = reader.blocks.first?.view as? NativeMediaView else { throw Failure("图片丢失") }
            let updated = media.source.withLayout(width: CGFloat(200+index), alignment: index % 2 == 0 ? "left" : "right")
            media.onChange?(updated)
            let expected = (original as NSString).replacingCharacters(in: (original as NSString).range(of: image), with: updated)
            try check(text.string == expected && reader.draft?.text == expected, "重复调宽或对齐修改了换行")
        }
        (reader.blocks.first?.view as? NativeMediaView)?.onChange?(image)
        try check(text.string == original && model.finishInlineNote(), "原图恢复后正文发生变化")
        try check(try Data(contentsOf: url) == saved, "原文被重写")
        try check(reader.ensureDraft(), "重新进入失败")
        func reset(_ raw: String) throws {
            reader.replace(reader.documentRange, with: raw)
            try check(text.string == raw, "测试正文设置失败")
            reader.edits.removeAllActions()
        }
        let pair = "前😀\n\n后"
        try reset(pair)
        let middle = "前😀\n".utf16.count
        for _ in 0..<5 {
            reader.focusText(at: middle)
            reader.insertTable(grid)
            try check(text.string == "前😀\n\n" + grid + "\n\n后", "插表重复补行")
            guard let table = reader.blocks.first?.view as? NativeTableView else { throw Failure("缺少表格") }
            try check(table.perform(command: "deleteTable") && text.string == pair, "反复删除表格后空行累积")
        }
        try reset("前😀\n\n" + image + "\n\n后")
        text.setSelectedRange(reader.blocks[0].range)
        text.deleteBackward(nil)
        try check(text.string == pair, "删除选中图片留下重复分隔")
        reader.undoEdit(redo: false)
        try check(text.string == "前😀\n\n" + image + "\n\n后", "删除图片撤销后空行未还原")
        (reader.blocks.first?.view as? NativeMediaView)?.onChange?("")
        try check(text.string == pair, "图片菜单剪切后出现多余空行")
        try reset(image + "\n\n" + image + "\n")
        (reader.blocks.last?.view as? NativeMediaView)?.onChange?("")
        text.insertText("尾", replacementRange: text.selectedRange())
        try check(text.string == image + "\n尾", "删除最后一张图片后不能继续输入")
        try reset(grid)
        for _ in 0..<4 { reader.exit(reader.blocks[0], direction: 1) }
        try check(text.string == grid + "\n", "反复退出表格生成多余空行")
        for _ in 0..<4 { reader.exit(reader.blocks[0], direction: -1) }
        try check(text.string == "\n" + grid + "\n", "反复进入表格前行生成多余空行")
        try reset("首\n\n\n\n\n")
        let last = reader.storage.length - 1
        reader.focusText(at: reader.storage.length)
        let expanded = top(last)
        reader.focusText(at: 0)
        try check(expanded - top(last) > 15, "文末换行输入或失焦后间距错误")
        let code = "```swift\nfunc a() {}\n\n\n\nfunc b() {}\n```"
        try reset(code)
        reader.focusText(at: 0)
        try check(top(reader.source.range(of: "func b").location) - top(reader.source.range(of: "func a").location) > 60,
                  "代码块内空行被压缩")
        for paragraph in ["甲", "甲\n", "甲\n\n"] {
            try check(MarkdownSpacing.memo(paragraph, appending: "乙") == "甲\n\n乙\n", "Memo 追加未复用分隔")
        }
        try check(MarkdownSpacing.memo("甲\n\n\n", appending: "乙") == "甲\n\n\n乙\n", "追加误改已有空行")
        let caret = NSRange(location: 1, length: 0)
        try check(NotePaste.insertion(image, in: "甲乙", replacing: caret, media: false) == image, "普通源码被拆分")
        try check(NotePaste.insertion(image, in: "甲乙", replacing: caret, media: true) == "\n\n" + image + "\n\n", "图片粘连")
        try check(NotePaste.insertion(image, in: "甲\n\n乙", replacing: NSRange(location: 2, length: 0), media: true) == image,
                  "粘贴图片重复补换行")
        try check(NotePaste.insertion(grid, in: "甲\r\n\r\n乙", replacing: NSRange(location: 3, length: 0), media: false) == "\n" + grid + "\n",
                  "Windows 换行被重复计算")
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        if board.setString(image, forType: NotePaste.noteMarkdown) {
            try reset(pair)
            for _ in 0..<5 {
                reader.focusText(at: middle + 1)
                try check(text.pasteMarkdown(from: board) && text.string == "前😀\n\n" + image + "\n\n后", "粘贴后间距有误")
                (reader.blocks[0].view as? NativeMediaView)?.onChange?("")
                try check(text.string == pair, "反复粘贴和移除图片导致空行累积")
            }
            try reset(code)
            let offset = reader.source.range(of: "a()").location
            reader.focusText(at: offset)
            try check(text.pasteMarkdown(from: board) && text.string == code.replacingOccurrences(of: "a()", with: image + "a()"),
                      "代码块中粘贴图片写法增加了分隔")
            print("通过专用剪贴板的图片反复粘贴、移除和代码块粘贴测试")
        } else {
            print("系统剪贴板不可用，跳过专用剪贴板交互测试")
        }
        print("通过图片下方 23/14 行显示、原文保护、连续编辑、表格和图片增删、撤销、文末输入、代码与粘贴间距测试")
    }
}
