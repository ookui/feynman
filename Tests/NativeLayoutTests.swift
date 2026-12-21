import AppKit
import SwiftUI

@main @MainActor struct NativeLayoutTests {
    static func main() async throws {
        _ = NSApplication.shared
        let root = fm.temporaryDirectory.appendingPathComponent("Feynman-Layout-" + UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let project = try Files.create(root, title: "原生排版", intent: "")
        let svgRows = String(repeating: "<g/>\n", count: 1_000)
        let source = #"""
        # 收入与利润

        > 2025 年营业收入增长 **10%**，净利率从 5% 降至 4%。
        > 计算时使用同一会计口径。

        ## 分部收入

        | 业务 | 收入 | 毛利率 | 同比 | 说明 |
        |:---|---:|---:|---:|------|
        | 光器件 | 12.1 | 42% | +12% | 新品开始出货，国内客户增加采购。 |
        | 芯片 | 8.2 | 35% | +7% | [原始资料](https://example.org) |

        表格下方的正文，公式 $x^2 + y^2 = z^2$。

        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 240 80" width="240" height="80">
        <rect x="4" y="4" width="232" height="72" rx="8" fill="#407c89"/>
        <circle cx="42" cy="40" r="17" fill="#eef9f8"/>
        \#(svgRows)</svg>

        图后第一段。

        ```mermaid
        flowchart LR
            A[收入] --> B[毛利] --> C[净利润]
        ```

        - [ ] 完成。
        """#
        let note = Entry(kind: .concepts, title: "原生排版", body:source)
        try Data(note.encoded().utf8).write(to:project.url.appendingPathComponent(note.path))
        let model = Workspace(initialRoot: root)
        model.open(project,at:.entry(note.id))
        let reader = NativeReaderView(model:model)
        let window = NSWindow(contentRect: NSRect(x:0,y:0,width:820,height:740),styleMask:[.borderless],backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false
        reader.drawsBackground = true
        reader.backgroundColor = NSColor(calibratedWhite:0.957,alpha:1)
        window.contentView = reader
        defer { reader.detach(); window.close() }
        model.noteReader = reader
        reader.present(path:note.path,body:source,editable:true)
        try await Task.sleep(for:.milliseconds(180))
        func layout() {
            reader.layoutSubtreeIfNeeded()
            reader.text.layoutManager?.ensureLayout(for:reader.text.textContainer!)
            reader.positionBlocks()
            reader.layoutSubtreeIfNeeded()
        }
        for width in [820,420,1050,820] {
            window.setContentSize(NSSize(width:width,height:740))
            layout()
            try await Task.sleep(for:.milliseconds(75))
            layout()
            guard reader.blocks.count == 3 else { throw Failure("表格、SVG、流程图数量 \(reader.blocks.count)") }
            let manager = reader.text.layoutManager!
            for b in reader.blocks {
                let f = b.view.frame
                guard f.minX >= 0, f.maxX <= reader.text.bounds.width+1, f.height >= 25 else { throw Failure("宽度 \(width) 图文越界 \(f)") }
                let following = NSMaxRange(b.range)+1
                if following < reader.storage.length {
                    let next = manager.lineFragmentRect(forGlyphAt:manager.glyphIndexForCharacter(at:following),effectiveRange:nil)
                    // The block has 4 pt bottom padding, regardless of the source line count.
                    let gap = next.minY + reader.text.textContainerOrigin.y - f.maxY
                    guard gap >= -1, gap <= 6 else {
                        throw Failure("宽度 \(width) 的 \(b.kind) 与下一行间距异常 \(gap) 点")
                    }
                }
            }
            if let path = ProcessInfo.processInfo.environment["FEYNMAN_LAYOUT_OUTPUT"],
               let bitmap = reader.bitmapImageRepForCachingDisplay(in:reader.bounds) {
                reader.cacheDisplay(in:reader.bounds,to:bitmap)
                try bitmap.representation(using:.png,properties:[:])?.write(to:URL(fileURLWithPath:path).appendingPathComponent("native-\(width).png"))
            }
        }
        let view = reader.text
        let location = (source as NSString).range(of:"2025").location
        guard reader.ensureDraft() else { throw Failure("草稿无法打开") }
        let originals = reader.blocks.map(\.raw)
        let graphic = reader.blocks[1]
        let visible = NativeMarkdown.projection(reader.storage).text
        guard !visible.contains("<svg"), !visible.contains("<circle"), visible.contains("图后第一段") else {
            throw Failure("复制或摘录包含图片 XML")
        }
        let before = NSRange(location:graphic.range.location-2, length:2)
        let after = NSRange(location:NSMaxRange(graphic.range), length:2)
        reader.replace(before, with:"")
        reader.replace(after, with:"")
        guard view.string == source, reader.blocks[1] === graphic else { throw Failure("删换行暴露图片源码") }
        let partial = NSRange(location:before.location, length:7)
        guard reader.textView(view, willChangeSelectionFromCharacterRange:.init(), toCharacterRange:partial)
              == NSUnionRange(before,graphic.range) else { throw Failure("拖选停在图形 XML 内部") }
        reader.replace(after,with:"\n")
        guard reader.blocks[1].raw == originals[1], !NativeMarkdown.projection(reader.storage).text.contains("<circle") else {
            throw Failure("删除多余空行时丢失图形")
        }
        reader.undoEdit(redo:false)
        guard view.string == source else { throw Failure("图形旁空行撤销失败") }
        view.setSelectedRange(reader.documentRange)
        reader.perform("paragraph.quote")
        reader.perform("format.bold")
        guard view.string == source else { throw Failure("跨图文格式命令破坏源码") }
        reader.perform("format.highlight")
        guard view.string.contains("<mark"), reader.blocks.map(\.raw) == originals else {
            throw Failure("跨段高亮改写了图表")
        }
        reader.undoEdit(redo:false)
        guard view.string == source else { throw Failure("跨段高亮撤销失败") }
        reader.focusText(at:location)
        layout()
        let layoutManager = view.layoutManager!
        for key in ["2025","10%","同一会计"] {
            let pos = (source as NSString).range(of:key).location
            let glyph = layoutManager.glyphIndexForCharacter(at:pos)
            let rect = layoutManager.lineFragmentRect(forGlyphAt:glyph,effectiveRange:nil)
            let offset = layoutManager.location(forGlyphAt:glyph)
            let point = CGPoint(x:view.textContainerOrigin.x + rect.minX + offset.x + 0.5, y:view.textContainerOrigin.y+rect.midY)
            guard view.characterIndexForInsertion(at:point) == pos else { throw Failure("引用定位错误 \(key)") }
        }
        let diagram = reader.blocks[2]
        reader.replace(NSRange(location:diagram.range.location+5,length:1),with:"破坏")
        guard view.string == source else { throw Failure("隐藏的绘图源码被改写") }
        let quote = (source as NSString).range(of:"10%")
        reader.replace(quote,with:"12%")
        guard view.string == source.replacingOccurrences(of:"10%",with:"12%") else { throw Failure("引文修改错误") }
        let task = reader.source.range(of:"[ ]")
        guard reader.toggleTask(at:task.location+1), reader.text.string.contains("- [x] 完成。") else {
            throw Failure("任务清单勾选失败")
        }
        reader.focusText(at: reader.storage.length)
        reader.replace(view.selectedRange(),with:"补充。")
        guard view.selectedRange().location == reader.storage.length else { throw Failure("文末插入后光标跳回开头") }
        reader.contentView.scroll(to:NSPoint(x:0,y:70))
        reader.reflectScrolledClipView(reader.contentView)
        guard reader.contentView.bounds.origin.y > 0 else { throw Failure("长文不能滚动") }
        print("通过原生窗口的 420/820/1050 点布局、图文位置、正文滚动、引用光标、源码保护和文末输入")
    }
}
