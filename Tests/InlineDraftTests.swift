import Foundation

@main @MainActor struct InlineDraftTests {
    static func draft(_ raw: String?, append: String = "", offset: Int = 0) -> InlineNoteDraft {
        let root = FileManager.default.temporaryDirectory
        let project = ProjectAt(info: Project(title: "输入测试", intent: ""), url: root)
        return InlineNoteDraft(path: "memo.md", url: root.appendingPathComponent("memo.md"), project: project,
                               entry: nil, original: raw, append: append, offset: offset, mode: .rich, cloudCopies: [])
    }

    static func main() throws {
        let note = draft("---\r\ntitle: 草稿\r\n---\r\n甲🙂乙\r\n尾", offset: .max)
        guard note.text == "甲🙂乙\n尾", note.caret == 6,
              draft(nil, offset: -1).caret == 0,
              draft("末尾", append: "🙂").caret == 7,
              draft(nil, append: "中文").text == "中文\n" else { throw Failure("正文或光标初始化错误") }
        let before = note.text
        guard note.replaceText(start: 1, length: 2, with: "😃"),
              note.replaceText(start: 3, length: 1, with: "汉字"),
              note.replaceText(start: 7, length: 0, with: "段"),
              note.replaceText(start: 0, length: 1, with: ""),
              note.text == "😃汉字\n尾段", before == "甲🙂乙\n尾" else { throw Failure("中文、表情或段尾修改出错") }
        let saved = note.text
        for (start, length) in [(-1, 0), (0, -1), (0, 1), (1, 1), (1, 0), (7, 1), (8, 0), (Int.max, 1), (3, Int.max)] {
            guard !note.replaceText(start: start, length: length, with: "错"), note.text == saved else {
                throw Failure("接受了越界或截断表情的修改")
            }
        }
        note.text = "e\u{301}字"
        guard note.replaceText(start: 1, length: 1, with: ""), note.text == "e字",
              saved == "😃汉字\n尾段" else { throw Failure("赋值、组合字符编辑或历史快照出错") }
        note.text += "🙂"
        guard note.replaceText(start: 0, length: 4, with: ""), note.text.isEmpty else { throw Failure("整篇替换错误") }
        print("PASS 草稿初始化、UTF-16 范围更新、越界保护、组合字符、独立快照和整篇赋值")
        if CommandLine.arguments.contains("--benchmark") { try benchmark() }
    }

    // Compare just the bridge's draft update, without WebKit or disk writes.
    static func benchmark() throws {
        let svg = "<svg xmlns=\"http://www.w3.org/2000/svg\">" +
            String(repeating: "<path d=\"M0 1L9 4\"/>", count: 1000) + "</svg>\n\n"
        let half = String(repeating: "图文页面\n\n" + svg, count: 32)
        let source = half + "正文" + half
        let note = draft(source)
        let at = half.utf16.count
        let iterations = 100
        var original = source
        let start = CFAbsoluteTimeGetCurrent()
        for index in 0..<iterations {
            original = (original as NSString).replacingCharacters(in: NSRange(location: at + index, length: 0), with: "字")
        }
        let middle = CFAbsoluteTimeGetCurrent()
        for index in 0..<iterations {
            guard note.replaceText(start: at + index, length: 0, with: "字") else { throw Failure("连续编辑失败") }
        }
        let result = note.text
        let end = CFAbsoluteTimeGetCurrent()
        guard original == result, result == half + String(repeating: "字", count: iterations) + "正文" + half else {
            throw Failure("连续编辑修改了 SVG 或丢失文字")
        }
        print(String(format: "%d bytes, %d inserts, ms/edit (including final snapshot)  old %.4f  new %.4f",
                     source.utf8.count, iterations, (middle - start) * 1000 / Double(iterations), (end - middle) * 1000 / Double(iterations)))
    }
}
