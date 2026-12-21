import AppKit

@main struct NativeSelectionTests {
    @MainActor static func main() {
        func check(_ raw: String, _ selected: String, replacing: String = "", expected: String,
                   copy: String, caret: String? = nil) {
            let storage = NSTextStorage(string: raw)
            let all = NSRange(location: 0, length: storage.length)
            NativeMarkdown.style(storage, range: all, active: nil, path: "test.md")
            let selection = (raw as NSString).range(of: selected)
            guard let edit = NativeSelection.edit(storage, range: selection, replacing: replacing) else {
                preconditionFailure("未识别格式选区 \(selected) in \(raw)")
            }
            let output = (raw as NSString).replacingCharacters(in: edit.range, with: edit.value)
            precondition(expected == output, "期望 \(expected)，实际 \(output)")
            precondition(copy == edit.clipboard, "剪贴板期望 \(copy)，实际 \(edit.clipboard)")
            if let caret { precondition(edit.caret == caret.utf16.count, "光标 \(edit.caret) 错误") }
            precondition(storage.string == raw)
            NativeMarkdown.style(storage, range: all, active: all, path: "test.md")
            precondition(NativeSelection.edit(storage, range: selection, replacing: replacing) == nil)
        }
        check("**甲乙** 与 [丙丁](u)", "乙** 与 [丙", expected: "**甲**[丁](u)", copy: "**乙** 与 [丙](u)", caret: "**甲**")
        check("**甲乙** 与 [丙丁](u)", "乙** 与 [丙", replacing: "测😀", expected: "**甲**测😀[丁](u)", copy: "**乙** 与 [丙](u)", caret: "**甲**测😀")
        check("**甲乙** 与 [丙丁](u)", "甲乙** 与 [丙丁", expected: "", copy: "**甲乙** 与 [丙丁](u)")
        check("前 **甲乙** 后", "甲乙", expected: "前  后", copy: "**甲乙**")
        check("前 **甲乙** 后", "甲乙", replacing: "新", expected: "前 **新** 后", copy: "**甲乙**", caret: "前 **新")
        check("前 **甲乙** 后", "甲", expected: "前 **乙** 后", copy: "**甲**")
        check("> **甲乙**\n> [丙丁](u)", "乙**\n> [丙", expected: "> **甲**[丁](u)", copy: "> **乙**\n> [丙](u)")
        check("前[**甲乙**](u)中*丙丁*后", "乙**](u)中*丙", expected: "前[**甲**](u)*丁*后", copy: "[**乙**](u)中*丙*")
        check("==甲乙==\n\n~~丙丁~~", "乙==\n\n~~丙", expected: "==甲==~~丁~~", copy: "==乙==\n\n~~丙~~")
        check("前 <mark data-hl=\"org\">甲乙</mark> 后", "乙</mark> 后", expected: "前 <mark data-hl=\"org\">甲</mark>", copy: "<mark data-hl=\"org\">乙</mark> 后")
        check("😀 [甲乙](<a(b).md>) 后", "甲乙", expected:"😀  后", copy:"[甲乙](<a(b).md>)")
        check("`甲乙` 和 ***丙丁***", "乙` 和 ***丙", expected: "`甲`***丁***", copy:"`乙` 和 ***丙***")
        check("> **甲乙\n> 丙丁** 后", "丁** 后", expected: "> **甲乙\n> 丙**", copy: "**丁** 后")
        print("PASS 跨格式与跨段剪切、替换、复制、嵌套语法、中文和 emoji 光标")
    }
}
