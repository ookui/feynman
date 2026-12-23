import AppKit

@main struct NativeMarkdownTests {
    @MainActor static func main() {
        typealias MD = NativeMarkdown
        func render(_ source: String, active: NSRange? = nil) -> NSTextStorage {
            let storage = NSTextStorage(string: source)
            MD.style(storage, range: NSRange(location: 0, length: storage.length), active: active, path: "report.md")
            precondition(storage.string == source)
            return storage
        }
        func mark(_ source: String, _ selection: NSRange, _ color: String) -> String {
            let storage = render(source)
            guard let splice = MD.highlight(storage, range: selection, color: color) else { return source }
            return (source as NSString).replacingCharacters(in: splice.range, with: splice.value)
        }
        let sample = "# 研究\n\n> 😀 **合约** 和[链接](feynman:stock)\n> 后续。\n\n## 收入\n\n先例，**合约**确认。\n\n- [x] 完成\n  1. 第一项\n\n| 公司 | 增长率 |\n|:---|---:|\n| 甲 | 5% |"
        let storage = render(sample)
        let ns = sample as NSString
        let p = MD.projection(storage)
        precondition(p.text == "研究\n😀 合约 和链接\n后续。\n收入\n先例，合约确认。\n完成\n第一项\n公司\t增长率\n甲\t5%", p.text)
        let first = ns.range(of: "合约")
        let last = ns.range(of: "合约", options: .backwards)
        precondition(p.locate(quote: "合约", prefix: "", suffix: "") == nil)
        precondition(p.locate(quote: "合约", prefix: "😀 ", suffix: " 和") == first)
        precondition(p.locate(quote: "合约", prefix: "", suffix: "", section: "收入") == last)
        precondition(p.section(at: last.location) == "收入")
        precondition(p.sourceRange(p.visibleRange(first)) == first)
        precondition(p.sourceRange(p.visibleRange(last)) == last)
        precondition(ns.substring(with: p.sourceRange((p.text as NSString).range(of: "合约 和链接\n后续"))) == "合约** 和[链接](feynman:stock)\n> 后续")
        precondition(storage.attribute(.link, at: ns.range(of: "链接").location, effectiveRange: nil) as? String == "feynman:stock")
        precondition(storage.attribute(MD.hiddenKey, at: first.location-2, effectiveRange: nil) as? Bool == true)
        let para = ns.paragraphRange(for: first)
        MD.style(storage, range: para, active: NSRange(location: first.location, length: 0), path: "report.md")
        precondition(storage.attribute(MD.hiddenKey, at: first.location-2, effectiveRange: nil) == nil)
        precondition(storage.attribute(.link, at: ns.range(of: "链接").location, effectiveRange: nil) == nil)
        precondition(MD.projection(storage).text == p.text)
        MD.style(storage, range: para, active: nil, path: "report.md")
        precondition(storage.attribute(MD.hiddenKey, at: first.location-2, effectiveRange: nil) as? Bool == true)

        let test = "`**bold**` *斜体* ~~划线~~ ***粗斜*** &amp; \\*literal\\* <b>粗</b> https://example.org"
        let projected = MD.projection(render(test)).text
        precondition(projected == "**bold** 斜体 划线 粗斜 & *literal* 粗 https://example.org", projected)
        let code = "```swift\nlet s = \"**金额**\"\n```\n\n**金额**"
        let codeStore = render(code)
        let codeRange = (code as NSString).range(of: "金额")
        MD.style(codeStore, range: (code as NSString).lineRange(for: codeRange), active: nil, path: "")
        precondition(MD.projection(codeStore).text == "let s = \"**金额**\"\n金额")
        precondition(mark(code, codeRange, "org") == code)
        let original = "成本与利润。"
        for name in MD.colors.keys {
            let saved = mark(original, NSRange(location: 3, length: 2), name)
            precondition(saved == "成本与<mark data-hl=\"\(name)\">利润</mark>。", saved)
            let cleared = mark(saved, (saved as NSString).range(of:"利"), "clear")
            precondition(cleared == "成本与利<mark data-hl=\"\(name)\">润</mark>。", cleared)
            precondition(mark(saved, NSRange(location: 0, length: 500), "clear") == original)
        }
        let t = mark(original, NSRange(location: 0, length: 2), "toggle")
        precondition(mark(t, NSRange(location: 0, length: t.utf16.count), "toggle") != original)
        precondition(mark(t, (t as NSString).range(of: "成本"), "toggle") == original)
        let emphasis = "前 <mark data-hl=\"org\">12345</mark> 后"
        let recolor = mark(emphasis, (emphasis as NSString).range(of: "23"), "event")
        precondition(recolor == "前 <mark data-hl=\"org\">1</mark><mark data-hl=\"event\">23</mark><mark data-hl=\"org\">45</mark> 后", recolor)
        // Font substitution between Chinese and Latin text must not split a mark.
        let mixed = "竞争者分三类。第一类是 Acuitas、Genevant 等老牌 LNP 授权方，它们有专利（FDA approved）。"
        let phrase = "第一类是 Acuitas、Genevant 等老牌 LNP 授权方"
        let open = "<mark data-hl=\"person\">"
        let phraseRange = (mixed as NSString).range(of: phrase)
        let joined = mixed.replacingOccurrences(of: phrase, with: open + phrase + "</mark>")
        let split = NSTextStorage(string: mixed)
        MD.style(split, range: NSRange(location: 0, length: split.length), active: nil, path: "report.md")
        split.fixAttributes(in: NSRange(location: 0, length: split.length))
        var fontRuns = 0
        split.enumerateAttribute(.font, in: phraseRange) { _, _, _ in fontRuns += 1 }
        precondition(fontRuns > 1, "测试文字没有触发字体替换")
        let mixedSplice = MD.highlight(split, range: phraseRange, color: "person")!
        let mixedSaved = (mixed as NSString).replacingCharacters(in: mixedSplice.range, with: mixedSplice.value)
        precondition(mixedSaved == joined, mixedSaved)
        precondition(mark(joined, NSRange(location: 0, length: joined.utf16.count), "clear") == mixed)
        // Marks fragmented by earlier versions are cleared or rejoined as one.
        let pieces = ["第一类是", " Acuitas", "、", "Genevant ", "等老牌", " LNP ", "授权方"]
        let broken = mixed.replacingOccurrences(of: phrase, with: pieces.map { open + $0 + "</mark>" }.joined())
        let brokenStart = (broken as NSString).range(of: "第一类是").location
        let brokenEnd = NSMaxRange((broken as NSString).range(of: "授权方"))
        let brokenRange = NSRange(location: brokenStart, length: brokenEnd-brokenStart)
        precondition(mark(broken, brokenRange, "person") == joined, mark(broken, brokenRange, "person"))
        precondition(mark(broken, brokenRange, "toggle") == mixed)
        let legacy = "甲 ==乙 B== 丙"
        precondition(mark(legacy, (legacy as NSString).range(of: "乙 B"), "person") == legacy)
        let structural = "# 研究\r\n\r\n- [x] **成本**与[利润](feynman:profit)\r\n  - 下一级\r\n\r\n> 跨行 **加粗\r\n> 仍然加粗**。\r\n\r\n| 名称 | 数量 |\r\n| :--- | ---: |\r\n| 公司 | 3 |\r\n\r\n```js\r\nconst x = \"重点\";\r\n```\r\n\r\n[报告][r]\r\n\r\n[r]: https://example.com/report"
        let saved = mark(structural, NSRange(location: 0, length: structural.utf16.count), "project")
        precondition(saved.contains("- [x] **<mark data-hl=\"project\">成本</mark>**"), saved)
        precondition(saved.contains("[<mark data-hl=\"project\">利润</mark>](feynman:profit)"), saved)
        precondition(saved.contains("| <mark data-hl=\"project\">公司</mark> | <mark data-hl=\"project\">3</mark> |"), saved)
        precondition(saved.contains("**<mark data-hl=\"project\">加粗</mark>\r\n> <mark data-hl=\"project\">仍然加粗</mark>**"), saved)
        precondition(saved.contains("const x = \"重点\";"), saved)
        precondition(mark(saved, NSRange(location: 0, length: saved.utf16.count), "clear") == structural)
        print("PASS 原生 Markdown 样式、UTF-16 原文映射、跨段引文、表格、代码保护、八色高亮和局部换色")
        let long = String(repeating: "段落正文 **粗体** [链接](https://example.org) 。\n", count: 1500)
        let start = Date()
        let large = render(long)
        let initial = -start.timeIntervalSinceNow
        let line = (long as NSString).lineRange(for: NSRange(location: large.length-10, length: 0))
        let begin = Date()
        for _ in 0..<100 { MD.style(large, range: line, active: line, path: "test.md") }
        print(String(format: "1500 段首次应用样式 %.1f ms，单段重排平均 %.3f ms", initial*1000, -begin.timeIntervalSinceNow*10))
    }
}
