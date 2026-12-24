import AppKit

@main @MainActor struct NativeImageBarTests {
    static func main() async throws {
        _ = NSApplication.shared
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at:root) }
        let project = try Files.create(root,title:"图片交互",intent:"")
        let model = Workspace(initialRoot:root)
        let svg = ##"<svg xmlns="http://www.w3.org/2000/svg" width="300" height="88"><title>光源</title><rect width="300" height="88" rx="6" fill="#546b64"/><circle cx="48" cy="44" r="24" fill="#eee"/></svg>"##
        let external = ##"![原图](assets/a%20b.svg "示意图"){width=240}{align=center}"##
        let body = ["前段。",external,"中段。",svg+"{width=240}{align=right}","末段。"].joined(separator:"\n\n")
        let note = Entry(kind:.concepts,title:"图像",body:body)
        try Files.write(note,in:project.url)
        model.open(project,at:.entry(note.id))
        let file = try model.documentURL(note.path)
        let folder = file.deletingLastPathComponent().appendingPathComponent("assets")
        try fm.createDirectory(at:folder,withIntermediateDirectories:true)
        try Data(svg.utf8).write(to:folder.appendingPathComponent("a b.svg"))
        let window = NSWindow(contentRect:.init(x:0,y:0,width:680,height:520),styleMask:.borderless,backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false
        let reader = NativeReaderView(model:model)
        window.contentView = reader
        reader.drawsBackground = true
        reader.backgroundColor = NSColor(calibratedWhite:0.955,alpha:1)
        model.noteReader = reader
        defer { reader.detach(); window.close() }
        func layout() {
            reader.layoutSubtreeIfNeeded()
            reader.text.layoutManager?.ensureLayout(for:reader.text.textContainer!)
            reader.positionBlocks()
            reader.layoutSubtreeIfNeeded()
        }
        func check(_ ok: Bool,_ reason:String) throws { if !ok { throw Failure(reason) } }
        func click(_ index:Int) async throws -> ImageReferenceBar {
            guard reader.blocks.indices.contains(index),let media = reader.blocks[index].view as? NativeMediaView else {
                throw Failure("图片挂载失败")
            }
            for _ in 0..<70 where media.loaded == nil { try await Task.sleep(for:.milliseconds(10)) }
            layout()
            let local = NSPoint(x:media.referenceRect.midX,y:media.referenceRect.midY)
            let point = media.convert(local,to:nil)
            for type in [NSEvent.EventType.leftMouseDown,.leftMouseUp] {
                let e = NSEvent.mouseEvent(with:type,location:point,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
                    windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1)!
                if type == .leftMouseDown { media.mouseDown(with:e) } else { media.mouseUp(with:e) }
            }
            layout()
            guard let bar = reader.imageReferenceBar, bar.media === media else { throw Failure("单击后缺少图片引用栏") }
            try check(reader.contentView.documentVisibleRect.contains(bar.frame),"图上方的引用行未完全显示")
            try check(bar.frame.height <= 28 && abs(bar.frame.maxY-media.frame.minY) < 0.5 &&
                      bar.frame.minX == media.frame.minX && bar.frame.width == media.frame.width,
                      "引用行没有排在图像正上方 \(bar.frame)，图片 \(media.frame)")
            try check(!reader.blocks.contains(where:{ $0.view.frame.intersects(bar.frame) }), "引用行遮挡了图片或表格")
            let lm = reader.text.layoutManager!
            for part in ["前段。","中段。","末段。"] {
                let p = reader.source.range(of:part).location
                if p == NSNotFound { continue }
                let line = lm.lineFragmentRect(forGlyphAt:lm.glyphIndexForCharacter(at:p),effectiveRange:nil)
                    .offsetBy(dx:reader.text.textContainerOrigin.x,dy:reader.text.textContainerOrigin.y)
                try check(!line.intersects(bar.frame) && !line.intersects(media.frame),"引用行或图片遮住了" + part)
            }
            let second = NSEvent.mouseEvent(with:.leftMouseDown,location:point,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
                       windowNumber:window.windowNumber,context:nil,eventNumber:2,clickCount:2,pressure:1)!
            try check(bar.isPreviewClick(second),"展开后未识别同一位置的第二次点击")
            // NSView.hitTest expects a point in its superview's coordinate space.
            let fieldPoint = bar.field.convert(NSPoint(x:20,y:10),to:reader.superview)
            let hit = reader.hitTest(fieldPoint)
            try check(hit === bar.field || hit?.isDescendant(of:bar.field) == true,
                      "无法点选图片引用，命中 \(String(describing:hit))，点 \(fieldPoint)，栏 \(bar.frame)，输入框 \(bar.field.frame)")
            if let path = ProcessInfo.processInfo.environment["FEYNMAN_LAYOUT_OUTPUT"],
               let rep = reader.bitmapImageRepForCachingDisplay(in:reader.bounds) {
                reader.cacheDisplay(in:reader.bounds,to:rep)
                try rep.representation(using:.png,properties:[:])?.write(to:URL(fileURLWithPath:path).appendingPathComponent("reference-\(index)-\(Int(reader.bounds.width)).png"))
            }
            return bar
        }
        reader.present(path:note.path,body:body,editable:true)
        try await Task.sleep(for:.milliseconds(120))
        layout()
        let originalFrames = reader.blocks.map { $0.view.frame }
        let originalSelection = reader.text.selectedRange()
        let first = try await click(0)
        let label = first.media!.imageCaption
        let extra = label.height
        var expanded = originalFrames[0].offsetBy(dx:0,dy:first.rowHeight)
        expanded.size.height += extra
        try check(label.isEditing && extra > 0 && label.captionField.currentEditor() === window.firstResponder &&
                  reader.blocks[0].view.frame == expanded &&
                  reader.blocks[1].view.frame == originalFrames[1].offsetBy(dx:0,dy:first.rowHeight+extra) &&
                  reader.text.selectedRange() == originalSelection,"单击未聚焦图下标注或未为前后文留出空间")
        try check(first.field.stringValue == external && first.caption.stringValue == "assets/a b.svg", "文件写法或路径丢失")
        try check(model.inlineNote == nil && reader.text.string == body,"单击改变草稿")
        let embedded = try await click(1)
        var second = originalFrames[1].offsetBy(dx:0,dy:embedded.rowHeight)
        second.size.height += extra
        try check(!label.isEditing && reader.blocks[0].view.frame == originalFrames[0] &&
                  reader.blocks[1].view.frame == second,
                  "从上一张图切换后仍有多余空白")
        let planned = embedded.field.stringValue
        try check(first.superview == nil && planned.hasPrefix("![光源](assets/") && !planned.contains("<svg") &&
                  planned.hasSuffix(".svg){width=240}{align=right}"),"内嵌 SVG 包含源码或布局丢失")
        try check(try fm.contentsOfDirectory(atPath:folder.path).count == 1 && model.inlineNote == nil,"单击创建文件")
        reader.dismissImageReference()
        try await Task.sleep(for:.milliseconds(40))
        layout()
        try check(reader.blocks.map { $0.view.frame } == originalFrames,"收起后没有恢复排版")
        window.setContentSize(NSSize(width:390,height:520))
        layout()
        try await Task.sleep(for:.milliseconds(80))
        let edit = try await click(0)
        edit.field.stringValue = "![误改](assets/not-found.svg)"
        edit.commit()
        try check(edit.superview != nil && reader.text.string == body && model.inlineNote == nil,"错误路径覆盖正文")
        layout()
        try check(!edit.caption.isHidden && edit.frame.maxY <= reader.blocks[0].view.frame.minY,
                  "无效路径提示遮挡图片")
        let newer = "![改名](assets/a%20b.svg){width=230}{align=left}"
        guard window.makeFirstResponder(edit.field), let editor = edit.field.currentEditor() as? NSTextView else {
            throw Failure("无法直接编辑图片引用")
        }
        editor.insertText(newer,replacementRange:NSRange(location:0,length:editor.string.utf16.count))
        try check(edit.caption.isHidden && edit.frame.height <= 28, "重新输入未收起错误提示")
        editor.doCommand(by:#selector(NSResponder.insertNewline(_:)))
        try check(reader.imageReferenceBar == nil && reader.text.string == body.replacingOccurrences(of:external,with:newer),"引用未回写")
        reader.undoEdit(redo:false)
        try check(reader.text.string == body,"图片引用不能撤销")
        let convert = try await click(1)
        try check(planned == convert.field.stringValue,"重复查看变更了建议的文件名")
        convert.field.stringValue = "![光源](assets/光源.svg){width=240}{align=right}"
        convert.commit()
        try check(try Data(contentsOf:folder.appendingPathComponent("光源.svg")) == Data(svg.utf8),"图片文件内容变化")
        let expected = body.replacingOccurrences(of:svg,with:"![光源](assets/光源.svg)")
        try check(reader.text.string == expected && model.inlineNote?.text == expected,"另存后引用错误")
        reader.undoEdit(redo:false)
        try check(reader.text.string == body,"另存后无法撤销")
        reader.undoEdit(redo:true)
        try check(model.finishInlineNote(),"保存错误")
        try check(try model.text(note.path).map { Document($0).body } == expected,"保存内容与预览不一致")
        reader.present(path:note.path,body:expected,editable:false)
        let readOnly = try await click(1)
        try check(readOnly.media?.imageCaption.isEditing == false && !readOnly.field.isEditable && readOnly.field.isSelectable &&
                  readOnly.field.stringValue.contains("assets/光源.svg"),"只读图片未正确显示引用")
        reader.present(path:"memo.md",body:"",editable:true)
        try check(reader.imageReferenceBar == nil && readOnly.superview == nil,"切换笔记后仍显示旧图片引用")
        let tall = svg.replacingOccurrences(of:"height=\"88\"",with:"height=\"1400\"")
        let longPage = "前段。\n\n" + tall + "\n\n末段。"
        window.setContentSize(NSSize(width:520,height:420))
        reader.present(path:"tall.md",body:longPage,editable:false,primary:false)
        guard let image = reader.blocks.first?.view as? NativeMediaView else { throw Failure("缺少长图") }
        for _ in 0..<70 where image.loaded == nil { try await Task.sleep(for:.milliseconds(10)) }
        layout()
        func scrollDown() {
            reader.contentView.scroll(to:NSPoint(x:0,y:450))
            reader.reflectScrolledClipView(reader.contentView)
            layout()
        }
        scrollDown()
        try check(image.frame.minY < reader.contentView.documentVisibleRect.minY,"长图未滚动")
        let longBar = try await click(0)
        scrollDown()
        try check(!reader.contentView.documentVisibleRect.intersects(longBar.frame),"滚动长图后引用行仍浮在正文上")
        reader.showImageReference(for:image,at:NSPoint(x:25,y:image.bounds.midY))
        try check(reader.imageReferenceBar === longBar && reader.contentView.documentVisibleRect.contains(longBar.frame)
                  && reader.text.string == longPage,"再次点击长图未恢复原引用行")
        print("通过图上方单行引用、前后文避让、双击判断、换图与折叠、只读、窄窗、长图滚动、错误路径、回车、另存、撤销及保存回读")
    }
}
