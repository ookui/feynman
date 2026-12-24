import AppKit

@main @MainActor struct NativeCaptionFindTests {
    static func main() async throws {
        _ = NSApplication.shared
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let project = try Files.create(root, title: "标注查找", intent: "")
        let row = UUID().uuidString
        let svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="200" height="240"><title>隐藏文字</title></svg>"#
        let first = svg + ImageMetadata(row: row, title: "正常细胞").suffix
        let second = svg + ImageMetadata(row: row, title: "衰老細胞", caption: "🔎 A/B; 100% 细胞，细胞").suffix
        let body = "细胞\n\n" + String(repeating: "前文。\n\n", count: 18) + first + "\n" + second + "\n\n结尾。"
        let entry = Entry(kind: .concepts, title: "图例", body: body)
        try Files.write(entry, in: project.url)
        let model = Workspace(initialRoot: root)
        model.open(project, at: .entry(entry.id))
        let reader = NativeReaderView(model: model)
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 640, height: 240),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = reader
        model.noteReader = reader
        defer { reader.detach(); window.close() }
        reader.present(path: entry.path, body: body, editable: true)
        try await Task.sleep(for: .milliseconds(120))
        guard reader.blocks.count == 2, let image = reader.blocks.last?.view as? NativeMediaView else {
            throw Failure("未加载并排图片")
        }
        let caption = image.imageCaption
        let field = caption.captionField
        let display = "衰老細胞 · 🔎 A/B; 100% 细胞，细胞"
        precondition(field.stringValue == display, "旧图注应合并为一行")
        let text = display as NSString
        let find = model.pageFind
        func color(_ index: Int) -> NSColor? {
            field.attributedStringValue.attribute(.backgroundColor, at: index, effectiveRange: nil) as? NSColor
        }
        find.open(in: reader)
        for query in [row, "fy-img", "隐藏文字", "%2F"] {
            find.query = query
            precondition(find.count == 0, "不应匹配图片源码或标记")
        }
        find.query = "细胞"
        precondition(find.count == 5 && color(2) != nil)
        find.step(4 - find.current)
        let a = text.range(of: "细胞").location, b = text.range(of: "细胞", options: .backwards).location
        let current = color(a)
        precondition(current != nil && color(b) != nil && current != color(b))
        find.step(1)
        precondition(color(b) == current && color(a) != current)
        find.query = "细胞 · 🔎 a/b; 100%"
        let last = text.range(of: "%").location
        precondition(find.count == 1 && color(2) == current && color(last) == current && color(a) == nil)
        let frame = field.convert(field.bounds, to: reader.text)
        precondition(!frame.isEmpty && reader.documentVisibleRect.contains(frame), "未滚动到实际标注")
        let point = field.convert(NSPoint(x: field.bounds.midX, y: field.bounds.midY), to: nil)
        let click = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        caption.mouseDown(with: click)
        guard let editor = field.currentEditor() as? NSTextView else { throw Failure("单击未进入标注编辑") }
        precondition(caption.isEditing && color(2) == nil && color(last) == nil)
        editor.insertText("临时改动", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        precondition(!caption.isEditing && field.stringValue == display && color(2) == current && color(last) == current)
        find.close()
        precondition(color(2) == nil && color(last) == nil && reader.storage.string == body)
        print("通过单行标注跨分隔符查找、排除隐藏源码、简繁匹配、多处高亮、滚动定位与取消编辑")
    }
}
