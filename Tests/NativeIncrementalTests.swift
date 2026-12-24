import AppKit

@main @MainActor struct NativeIncrementalTests {
    static func main() throws {
        _ = NSApplication.shared
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let project = try Files.create(root, title: "增量编辑回归", intent: "")
        let table = "| 甲 | 乙 |\n| --- | --- |\n| a | b |"
        let paragraphs = String(repeating: "报告正文。**重点**与[链接](https://example.org)。\n\n", count: 500)
        let original = "首😀段\n\n" + paragraphs + table + "\n\n末段"
        let entry = Entry(kind: .concepts, title: "分段", body: original)
        try Data(entry.encoded().utf8).write(to: project.url.appendingPathComponent(entry.path))
        let model = Workspace(initialRoot: root)
        model.open(project, at: .entry(entry.id))
        let reader = NativeReaderView(model: model)
        model.noteReader = reader
        defer { reader.detach() }
        reader.present(path: entry.path, body: original, editable: true)
        precondition(reader.ensureDraft() && reader.blocks.count == 1)
        let grid = reader.blocks[0]
        reader.focusText(at: 3)
        // A full Markdown pass would erase this unrelated custom attribute,
        // even if the existing table view happened to be mounted again.
        let marker = NSAttributedString.Key("TestUnrelatedParagraph")
        reader.storage.addAttribute(marker, value: true, range: reader.source.range(of: "末段"))
        func untouched() -> Bool {
            reader.storage.attribute(marker, at: reader.storage.length-1, effectiveRange: nil) != nil &&
            reader.blocks.first === grid && grid.range == reader.source.range(of: table)
        }
        func edit(_ offset: Int, _ length: Int, _ value: String) {
            reader.replace(NSRange(location: offset, length: length), with: value)
        }
        var samples = [Double]()
        for _ in 0..<12 {
            let start = ProcessInfo.processInfo.systemUptime
            edit(3, 0, "\n")
            edit(3, 1, "")
            samples.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
        }
        print(String(format: "500 段和 1 张表，回车及合并一组操作中位数 %.3f ms（不含屏幕合成）", samples.sorted()[6]))
        precondition(reader.text.string == original && reader.draft?.text == original && untouched())
        let text = reader.text
        text.insertNewline(nil)
        precondition(text.string.hasPrefix("首😀\n段") && untouched())
        text.deleteBackward(nil)
        precondition(text.string == original && untouched())
        text.setMarkedText("zhong", selectedRange: NSRange(location: 5, length: 0), replacementRange: text.selectedRange())
        precondition(text.hasMarkedText())
        text.setMarkedText("zhongwen", selectedRange: NSRange(location: 8, length: 0), replacementRange: text.markedRange())
        text.insertText("中文", replacementRange: text.markedRange())
        precondition(!text.hasMarkedText() && text.string.hasPrefix("首😀中文段") && untouched())
        edit(3, 2, "")
        precondition(text.string == original && reader.draft?.text == original)
        reader.edits.removeAllActions()
        edit(3, 0, "\n")
        precondition(reader.text.string.hasPrefix("首😀\n段") && untouched())
        reader.undoEdit(redo: false)
        precondition(reader.text.string == original && untouched())
        reader.undoEdit(redo: true)
        precondition(reader.text.string.hasPrefix("首😀\n段") && untouched())
        edit(3, 1, "\r\n中文\u{2028}后续\n")
        precondition(reader.text.string.hasPrefix("首😀\r\n中文\u{2028}后续\n段") && untouched())
        precondition(reader.draft?.text == reader.text.string)

        func reset(_ string: String) {
            reader.replace(reader.documentRange, with: string)
            precondition(reader.text.string == string)
            reader.edits.removeAllActions()
        }
        // Compare the edited rows with a fresh rendering of the same source.
        func compare() {
            let expected = NSTextStorage(string: reader.text.string)
            NativeMarkdown.style(expected, range: reader.documentRange, active: reader.activeLine, path: entry.path)
            NativeInlineMath.style(expected, range: reader.documentRange, active: reader.activeLine)
            let keys: [NSAttributedString.Key] = [.paragraphStyle, .font, .link, .strikethroughStyle, NativeMarkdown.headingKey,
                                                 NativeMarkdown.hiddenKey, NativeMarkdown.syntaxKey, NativeMarkdown.codeKey]
            for key in keys {
                for i in 0..<expected.length {
                    let actual = reader.storage.attribute(key, at: i, effectiveRange: nil) as? NSObject
                    let reference = expected.attribute(key, at: i, effectiveRange: nil) as? NSObject
                    precondition(actual == reference, "属性 \(key) 于 \(i) 不一致 \(reader.text.string.debugDescription)")
                }
            }
        }
        reset("首\n\n正文# 标题\n\n\n尾")
        edit(reader.source.range(of: "#").location, 0, "\n")
        compare()
        edit(reader.source.range(of: "#").location - 1, 1, "")
        compare()
        reset("首\n\n\n\n")
        reader.focusText(at: reader.storage.length)
        edit(reader.storage.length-1, 1, "")
        compare()
        reset("**重点**\n正文\n末尾")
        reader.focusText(at: 2)
        reader.storage.addAttribute(marker, value: true, range: reader.source.range(of: "末尾"))
        edit(2, 0, "字")
        precondition(reader.storage.attribute(marker, at: reader.storage.length-1, effectiveRange: nil) != nil)
        compare()
        reset("加粗\n跨行\n末尾**")
        edit(0, 0, "**")
        compare()
        reset("前文\n\n**加粗\n中段\n末段**\n\n后文")
        reader.focusText(at: reader.source.range(of: "中段").location)
        edit(reader.source.range(of: "中段").location, 0, "新")
        compare()
        edit(reader.source.range(of: "中段").location, 0, "\n\n")
        compare()
        edit(reader.source.range(of: "中段").location-2, 2, "")
        compare()
        edit(reader.source.range(of: "**").location, 2, "")
        compare()
        reset("[报告][r]\n\n[r]: https://a.example\n\n正文")
        edit(reader.source.range(of: "a.example").location, 1, "b")
        compare()
        reset("```swift\n# 源码\n```\n\n正文")
        edit(0, 1, "")
        compare()
        reset("前文\n\n甲 | 乙\n-- + --\n\n尾")
        edit(reader.source.range(of: "+").location, 1, "|")
        precondition(reader.blocks.count == 1 && reader.blocks.first?.kind == .table)
        reader.undoEdit(redo: false)
        precondition(reader.blocks.isEmpty)
        print("通过增量换行、合并、粘贴、中文组合输入、撤销重做、UTF-16、跨段强调、引用、围栏及表格回归")
    }
}
