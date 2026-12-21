import AppKit

// Build with -D FEYNMAN_TESTS and the application sources.
@main @MainActor struct NativeSVGBlockTests {
    static func main() {
        _ = NSApplication.shared
        let model = Workspace(initialRoot: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let view = NativeReaderView(model: model)
        defer { view.detach() }
        func check(_ body: String, _ expected: [String]) {
            view.present(path: "svg.md", body: body, editable: false, primary: false)
            precondition(view.source.isEqual(to: body))
            let actual = view.blocks.filter { $0.kind == .media }.map(\.raw)
            precondition(actual == expected, "Expected \(expected) in \(body), found \(actual)")
        }
        let empty = "<svg/>"
        let nested = """
        <svg xmlns="http://www.w3.org/2000/svg">
        <svg width='5'>
        <title>标题</title>
        </svg>
        <!-- </svg>
        <svg/> -->
        <desc><![CDATA[</svg>]]></desc>

        <text>后半段</text>
        </svg >
        """
        let sized = "  <svg data-test='a > b' />{width=300}{align=center}"
        check(["前😀", empty, "正文", nested, "图间", sized, "后"].joined(separator: "\n"), [empty, nested, sized])
        check("<svg>\n缺少结束标签\n\n正文\n" + nested + "\n末段", [nested])
        check("<svg><g></svg>\n正文\n<svg xmlns='wrong'/>\n" + empty, [empty])
        check("<svg/>正文\n<!--\n<svg/>\n-->\n\n" + nested, [nested])
        check("前\r\n" + empty + "\r\n后", [empty])
        check("```xml\n<svg/>\n```\n" + nested + "\n~~~xml\n<svg/>\n~~~~", [nested])
        check("前\n```xml\n<svg/>", [])
        check("前\n```xml\n<svg/>\n````\n" + empty, [empty])
        check("```xml\n<svg/>\n````\n<svg/>\n```\n<svg/>\n```", [empty])
        print("通过 SVG 嵌套、自闭合、注释、CDATA、非法 XML、代码围栏及相邻正文边界测试")
    }
}
