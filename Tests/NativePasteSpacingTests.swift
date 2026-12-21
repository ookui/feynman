import AppKit

@main @MainActor struct NativePasteSpacingTests {
    static func main() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let note = fm.temporaryDirectory.appendingPathComponent("paste-\(UUID().uuidString).md")
        func check(_ actual: String?, _ expected: String, _ label: String) throws {
            guard actual == expected else {
                throw Failure("\(label) 得到 \(String(describing: actual))，应为 \(expected.debugDescription)")
            }
        }
        func html(_ markup: String, _ expected: String, _ label: String) throws {
            let body = "<html><head><meta charset='utf-8'></head><body>" + markup + "</body></html>"
            try check(NotePaste.markdown(from: board, beside: note, htmlFallback: body), expected, label)
        }
        try html("<p>甲</p><p>乙</p>", "甲\n\n乙", "相邻段落")
        try html("""
            <div>
              <h2>图示</h2>
              <div><p><img alt="分布" src="https://example.org/p.png"></p></div>
              <p>下一段</p>
            </div>
            """, "## 图示\n\n![分布](https://example.org/p.png)\n\n下一段", "缩进的图文")
        try html("<p>前</p><table><tr><td>列</td></tr><tr><td>值</td></tr></table><p>后</p>",
                 "前\n\n| 列 |\n| --- |\n| 值 |\n\n后", "网页表格")
        try html("<blockquote><p>甲</p><p>乙</p></blockquote><ol start='9'><li>父<ul><li>子</li></ul></li><li>末</li></ol>",
                 "> 甲\n> \n> 乙\n\n9. 父\n   - 子\n10. 末", "引用和嵌套列表")
        try html("<pre>let x = 1\n\n\n  f(x)\n</pre><p>甲<br><br><br>乙 <b>丙</b> <i>丁</i></p>",
                 "```\nlet x = 1\n\n\n  f(x)\n```\n\n甲\n\n\n乙 **丙** *丁*", "代码、手工换行和行内空格")
        try html("<pre><code>run()\n\n</code></pre><br><br><p>后文</p>",
                 "```\nrun()\n\n```\n\n后文", "代码中的空行和段间换行")
        let plain = "甲\n\n\n\n乙\n\n"
        try check(NotePaste.markdown(from: board, beside: note, plainFallback: plain), plain, "纯文本")
        let markdown = "# 标题\n\n![图](assets/file.png)\n\n\n\n说明"
        try check(NotePaste.markdown(from: board, beside: note, plainFallback: markdown), markdown, "原始 Markdown")

        let rich = NSMutableAttributedString(string: "甲\n\n\n乙\n")
        for title in ["列一", "列二"] {
            let style = NSMutableParagraphStyle()
            style.textBlocks = [NSTextTableBlock(table: NSTextTable(), startingRow: 0, rowSpan: 1,
                                                 startingColumn: 0, columnSpan: 1)]
            rich.append(NSAttributedString(string: title + "\n", attributes: [.paragraphStyle: style]))
        }
        rich.append(NSAttributedString(string: "后文\n"))
        try check(NotePaste.richTable(rich), "甲\n\n\n乙\n\n| 列一 |\n| --- |\n\n| 列二 |\n| --- |\n\n后文", "富文本连续表格")
        print("通过网页图文、表格、引用、嵌套列表、代码、手工换行、原文和富文本间距测试")
    }
}
