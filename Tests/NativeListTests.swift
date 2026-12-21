import Foundation

@main struct NativeListTests {
    static func main() {
        var tests = 0
        // An exclamation inside braces denotes a caret. Two delimit the selection.
        func unpack(_ marked: String) -> (NSString, NSRange) {
            let parts = marked.components(separatedBy: "{!}")
            precondition(parts.count == 2 || parts.count == 3)
            return (parts.joined() as NSString, NSRange(location: parts[0].utf16.count, length: parts.count == 3 ? parts[1].utf16.count : 0))
        }
        func check(_ command: String, _ marked: String, _ expected: String?) {
            let (source, range) = unpack(marked)
            tests += 1
            guard let edit = NativeList.edit(source, selection: range, command: command) else {
                precondition(expected == nil, "missed \(command) in \(marked.debugDescription)")
                return
            }
            let result = source.replacingCharacters(in: edit.range, with: edit.value)
            guard let expected else { fatalError("unexpected edit \(command) \(result.debugDescription)") }
            let (body, caret) = unpack(expected)
            precondition(body == result as NSString && caret == edit.selection,
                         "\(command) \(marked.debugDescription) got \(result.debugDescription) \(edit.selection), expected \(body.debugDescription) \(caret)")
        }
        for mark in ["-", "*", "+", "1.", "1)", "9.", "99)", "999."] {
            let next = Int(mark.dropLast()).map { "\($0+1)\(mark.suffix(1))" } ?? mark
            let item = mark + " 一"
            let child = Int(mark.dropLast()) == nil ? mark : "1" + String(mark.suffix(1))
            let nested = item + "\n" + String(repeating: " ", count: mark.utf16.count+1) + child + " 二{!}"
            check("enter", item+"{!}", item+"\n"+next+" {!}")
            check("tab", item+"{!}", item+"{!}")
            check("tab", item+"\n"+next+" 二{!}", nested)
            check("shiftTab", nested, item+"\n"+next+" 二{!}")
        }
        check("enter", "说明\n\n8. 甲{!}\n9. 乙\n   - 孙\n10. 丙\n\n结论", "说明\n\n8. 甲\n9. {!}\n10. 乙\n    - 孙\n11. 丙\n\n结论")
        check("enter", "1. 甲{!}乙\n   - 子\n2. 丙", "1. 甲\n2. {!}乙\n   - 子\n3. 丙")
        check("enter", "1. 甲{!}乙{!}丙", "1. 甲\n2. {!}丙")
        check("enter", "1. 甲{!}\n   - 子\n2. 丙", "1. 甲\n   - 子\n2. {!}\n3. 丙")
        check("enter", "- A\n  * B\n  * {!}", "- A\n  * B\n- {!}")
        check("enter", "- A\n- {!}", "- A\n\n{!}")
        check("enter", "- [x] 完成{!}", "- [x] 完成\n- [ ] {!}")
        check("enter", "- [ ] {!}", "{!}")
        check("tab", "- 父\n- {!}子\n  9) 孙\n- 弟{!}", "- 父\n  - {!}子\n    9) 孙\n  - 弟{!}")
        check("tab", "1. 甲\n2. 乙{!}\n   接续\n3. 丙", "1. 甲\n   1. 乙{!}\n      接续\n2. 丙")
        check("shiftTab", "1. 甲\n   - 子{!}\n     + 孙\n   - 弟\n2. 乙", "1. 甲\n2. 子{!}\n   + 孙\n   - 弟\n3. 乙")
        check("shiftTab", "正文\n- [x] 已读{!}\n结论", "正文\n\n已读{!}\n\n结论")
        check("shiftEnter", "1. 内容{!}", "1. 内容  \n   {!}")
        check("enter", "1. 内容  \n   第二行{!}", "1. 内容  \n   第二行\n2. {!}")
        check("backspace", "1. A\n2. {!}B\n   - 子\n3. C", "1. A{!}B\n   - 子\n2. C")
        check("backspace", "1. A\n   - {!}B", "1. A\n2. {!}B")
        check("backspace", "- 甲{!}乙", nil)
        check("space", "1. 中芯国际\n2. 2.{!}", "1. 中芯国际\n2. {!}")
        check("shiftTab", "1. 中芯国际\n2. 2. 2. 华虹半导体{!}", "1. 中芯国际\n2. 2. 华虹半导体{!}")
        check("shiftTab", "1. 中芯国际\n2. 2. 华虹半导体{!}", "1. 中芯国际\n2. 华虹半导体{!}")
        check("space", "1. 甲\n2. -{!}", "1. 甲\n- {!}")
        check("space", "- -5%{!}", nil)
        check("space", "- 3.14{!}", nil)
        check("paragraph.ordered", "{!}甲\n乙{!}", "{!}1. 甲\n2. 乙{!}")
        check("paragraph.task", "- 待办{!}", "- [ ] 待办{!}")
        check("paragraph.bullet", "1. [x] 甲{!}", "- 甲{!}")
        check("paragraph.task", "{!}", "- [ ] {!}")
        check("enter", "段落\r\n\r\n1. 😀\r\n2. 🐉{!}", "段落\r\n\r\n1. 😀\r\n2. 🐉\r\n3. {!}")
        check("enter", "普通段落{!}", nil)
        check("enter", "    - 缩进代码{!}", nil)
        check("enter", "```swift\n1. 示例{!}\n```", nil)
        check("tab", "~~~\n- 示例\n- 代码{!}\n~~~", nil)
        check("enter", "````\n```\n- 示例{!}\n````", nil)
        check("enter", "```\n- 示例\n```\n1. 正文{!}", "```\n- 示例\n```\n1. 正文\n2. {!}")
        check("enter", "- - -{!}", nil)
        check("enter", "1. 甲{!}乙\n2. 子{!}丙\n3. 后", "1. 甲\n2. {!}丙\n3. 后")
        check("enter", "1. 甲{!}😀", "1. 甲\n2. {!}😀")
        check("tab", "- A\n- {!}B\n- C{!}\n- D", "- A\n  - {!}B\n  - C{!}\n- D")
        check("paragraph.ordered", "# 前缀\n\n{!}- 甲\n- 乙{!}\n\n尾", "# 前缀\n\n{!}1. 甲\n2. 乙{!}\n\n尾")
        check("paragraph.task", "1. [x] 甲{!}", "- [x] 甲{!}")
        check("paragraph.ordered", "```\n- 甲{!}\n```", nil)
        var body = "1. 第1项"
        for i in 2...110 {
            check("enter", body+"{!}", body+"\n\(i). {!}")
            body += "\n\(i). 第\(i)项"
        }
        // Reparse the written indentation after every move. The expected tree
        // below is maintained by item identity, independent of marker width.
        var seed: UInt32 = 131
        func random(_ n: Int) -> Int {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            return Int(seed) % n
        }
        for _ in 0..<12 {
            var parents = Array(repeating: -1, count: 18)
            var list = parents.indices.map { i in
                ["-", "+", "*", "\(i+1).", "\(i+1))"][random(5)] + " 项<\(i)>"
            }.joined(separator: "\n") as NSString
            for _ in 0..<60 {
                let item = random(18), parent = parents[item]
                let out = parent >= 0 && random(3) != 0
                if out {
                    parents[item] = parents[parent]
                    for i in (item+1)..<18 where parents[i] == parent { parents[i] = item }
                } else {
                    guard let previous = (0..<item).last(where: { parents[$0] == parent }) else { continue }
                    parents[item] = previous
                }
                let range = NSRange(location: NSMaxRange(list.range(of: "项<\(item)>")), length: 0)
                guard let edit = NativeList.edit(list, selection: range, command: out ? "shiftTab" : "tab") else {
                    fatalError("移动未执行，选中第 \(item) 项")
                }
                list = list.replacingCharacters(in: edit.range, with: edit.value) as NSString
                var stack = [(item: Int, width: Int)](), actual = [Int]()
                for line in list.components(separatedBy: "\n") where !line.isEmpty {
                    let padding = line.prefix { $0 == " " }.count
                    let width = (line as NSString).range(of: "项<").location
                    while let last = stack.last, last.width > padding { stack.removeLast() }
                    actual.append(stack.last?.item ?? -1)
                    stack.append((actual.count-1,width))
                }
                precondition(parents == actual, "移动后子树错位 \(item) \(list)")
                precondition(edit.selection.location == NSMaxRange(list.range(of: "项<\(item)>")))
                tests += 1
            }
        }
        print("通过 \(tests) 项原生列表测试")
    }
}
