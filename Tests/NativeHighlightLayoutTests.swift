import AppKit

@main @MainActor struct NativeHighlightLayoutTests {
    static func main() throws {
        _ = NSApplication.shared
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let project = try Files.create(root, title: "高亮排版", intent: "")
        let wrapped = String(repeating: "中文与英文 Growth 25% 排版检查，", count: 7)
        let source = """
        百奥赛图的<mark data-hl="mom">核心判断与收入构成</mark>。
        **==技术基础与增长空间==**，AI 与创新药。
        > <mark data-hl="org">报价与交付 Growth 25%</mark> 仍有变化。
        <mark>ABC Growth 25% 1982</mark>
        ## ==主要客户与增长==
        <mark data-hl="investlog">\(wrapped)</mark>
        检索命中的文字与常规正文。
        `inline code` 源码底色。
        """
        let entry = Entry(kind: .entities, title: "高亮", body: source)
        try Data(entry.encoded().utf8).write(to: Files.child(project.url, entry.path))
        let model = Workspace(initialRoot: root)
        model.open(project, at: .entry(entry.id))
        let reader = NativeReaderView(model: model)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 436, height: 496),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = reader
        defer { reader.detach(); window.close() }
        reader.drawsBackground = true
        reader.backgroundColor = .white
        reader.present(path: entry.path, body: source, editable: true)
        let text = reader.text, layout = text.layoutManager!
        func span(_ value: String) -> NSRange { (source as NSString).range(of: value) }
        let query = span("命中的文字")
        reader.showSearch(SearchOccurrence(path: entry.path, start: query.location, length: query.length,
                                           page: nil, before: "", match: "命中的文字", after: ""))
        func capture(_ view: NSView, _ name: String) throws -> NSBitmapImageRep {
            view.layoutSubtreeIfNeeded()
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw Failure("无法绘制测试页面") }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            if let path = ProcessInfo.processInfo.environment["FEYNMAN_LAYOUT_OUTPUT"] {
                try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path).appendingPathComponent(name + ".png"))
            }
            return bitmap
        }
        // Measure the pixels TextKit actually drew, including the fallback Chinese font.
        func measure(_ bitmap: NSBitmapImageRep, _ area: NSRect, _ expected: ClosedRange<CGFloat>, _ name: String) throws {
            let scale = CGFloat(bitmap.pixelsWide) / bitmap.size.width
            var fill = IndexSet(), ink = IndexSet()
            let left = max(0, Int(area.minX * scale)), right = min(bitmap.pixelsWide, Int(area.maxX * scale))
            let top = max(0, Int(area.minY * scale)), bottom = min(bitmap.pixelsHigh, Int(area.maxY * scale))
            guard left < right, top < bottom else { throw Failure("测试区域超出了页面 " + name) }
            for y in top..<bottom {
                for x in left..<right {
                    guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                    let r = color.redComponent, g = color.greenComponent, b = color.blueComponent
                    if max(r,g,b) - min(r,g,b) > 0.055 && max(r,g,b) > 0.80 { fill.insert(y) }
                    if max(r,g,b) < 0.60 { ink.insert(y) }
                    if fill.contains(y), ink.contains(y) { break }
                }
            }
            guard let first = fill.first, let last = fill.last, let a = ink.first, let b = ink.last else {
                throw Failure("缺少高亮或文字 " + name)
            }
            let height = CGFloat(last-first+1) / scale
            let above = CGFloat(a-first) / scale, below = CGFloat(last-b) / scale
            print(name, "高度", height, "上", above, "下", below)
            guard expected.contains(height), above >= 0.5, below >= 0.5, abs(above-below) <= 2 else {
                throw Failure("文字与色带未对齐 " + name)
            }
        }
        reader.layoutSubtreeIfNeeded()
        layout.ensureLayout(for: text.textContainer!)
        let bitmap = try capture(reader, "text-highlights")
        func region(_ glyph: Int) -> NSRect {
            let used = layout.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
            return text.convert(used.offsetBy(dx: text.textContainerOrigin.x, dy: text.textContainerOrigin.y), to: reader)
        }
        for token in ["核心判断", "技术基础", "报价与交付", "ABC Growth", "主要客户", "命中的文字"] {
            let index = layout.glyphIndexForCharacter(at: span(token).location)
            try measure(bitmap, region(index), token == "主要客户" ? 22...24 : 17...19, token)
        }
        var rows: [Int] = []
        layout.enumerateLineFragments(forGlyphRange: layout.glyphRange(forCharacterRange: span(wrapped), actualCharacterRange: nil)) {
            _, _, _, row, _ in rows.append(row.location)
        }
        guard rows.count >= 4 else { throw Failure("未覆盖自动折行") }
        for row in rows { try measure(bitmap, region(row), 17...19, "折行") }
        let markdown = "| 项目 | 数值 |\n| --- | ---: |\n| ==市场空间== | 28% |"
        let table = NativeTableView(markdown: markdown,
                                    onChange: { _ in preconditionFailure("绘制改写了单元格") }, onExit: { _ in })
        table.isEditable = false
        table.frame = NSRect(x: 0, y: 0, width: 390, height: table.height(for: 390))
        window.contentView = table
        table.layoutSubtreeIfNeeded()
        table.highlight((markdown as NSString).range(of: "28%"))
        let canvas = table.subviews.compactMap { $0 as? NSScrollView }.first!.documentView!
        let grid = try capture(canvas, "table-highlights")
        // Exclude the rounded border and its transparent corner pixels.
        for column in 0...1 {
            let cell = table.geometry.rect(.init(row: 1, column: column)).insetBy(dx: 5, dy: 4)
            try measure(grid, cell, 14...16, column == 0 ? "表格" : "表格搜索")
        }
        guard text.string == source, model.inlineNote == nil, !reader.edits.canUndo else { throw Failure("排版改变正文或草稿") }
        print("通过原生高亮像素、混排、粗体、标题、自动折行、搜索和表格测试")
    }
}
