import AppKit

@main @MainActor struct NativeImageRowInteractionTests {
    static func main() async throws {
        _ = NSApplication.shared
        func check(_ ok:Bool, _ message:String) throws { if !ok { throw Failure(message) } }
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at:root) }
        let project = try Files.create(root,title:"图片排版",intent:"")
        let model = Workspace(initialRoot:root)
        func svg(_ title:String, _ color:String) -> String {
            """
            <svg xmlns="http://www.w3.org/2000/svg" width="180" height="180" viewBox="0 0 180 180">
              <title>\(title)</title>
              <rect width="180" height="180" fill="#\(color)"/>
              <circle cx="90" cy="90" r="56" fill="white" opacity=".4"/>
              <circle cx="90" cy="90" r="23" fill="#\(color)"/>
            </svg>
            """
        }
        let marks = ["正常细胞 · 结构完整，形态稳定。","凋亡细胞 · 细胞皱缩，细胞核碎裂。","衰老细胞 · 体积增大，形态扁平。"]
        let legacy = ImageMetadata(title:"正常细胞",caption:"结构完整")
        let a = "![甲](assets/a.svg){width=148}{align=center}" + legacy.suffix
        let b = "<img src='assets/b.svg' alt='乙'>"
        let c = svg("丙","6E85A6")
        let body = ["前文 🍀",a,b,c,"后文保持原样。"].joined(separator:"\n\n")
        let note = Entry(kind:.concepts,title:"图片排版",body:body)
        let file = project.url.appendingPathComponent(note.path)
        try Data(note.encoded().utf8).write(to:file)
        let assets = file.deletingLastPathComponent().appendingPathComponent("assets")
        try fm.createDirectory(at:assets,withIntermediateDirectories:true)
        try Data(svg("甲","598C7A").utf8).write(to:assets.appendingPathComponent("a.svg"))
        try Data(svg("乙","BD8761").utf8).write(to:assets.appendingPathComponent("b.svg"))
        model.open(project,at:.entry(note.id))
        let window = NSWindow(contentRect:NSRect(x:0,y:0,width:840,height:850),
                              styleMask:.borderless, backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false
        let reader = NativeReaderView(model:model)
        window.contentView = reader
        reader.drawsBackground = true
        reader.backgroundColor = .textBackgroundColor
        model.noteReader = reader
        defer { reader.detach(); window.close() }
        func settle() async {
            for _ in 0..<2 {
                try? await Task.sleep(for:.milliseconds(25))
                reader.layoutSubtreeIfNeeded()
                reader.text.layoutManager?.ensureLayout(for:reader.text.textContainer!)
                reader.positionBlocks()
                reader.layoutSubtreeIfNeeded()
            }
        }
        func snapshot(_ name:String) throws {
            guard let dir = ProcessInfo.processInfo.environment["FEYNMAN_LAYOUT_OUTPUT"],
                  let rep = reader.bitmapImageRepForCachingDisplay(in:reader.bounds) else { return }
            reader.cacheDisplay(in:reader.bounds,to:rep)
            try rep.representation(using:.png,properties:[:])?.write(to:URL(fileURLWithPath:dir).appendingPathComponent(name + ".png"))
        }
        func media() -> [NativeMediaView] { reader.blocks.compactMap { $0.view as? NativeMediaView } }
        func point(_ image: NativeMediaView, _ x: CGFloat = 0.5, _ y:CGFloat = 0.5) -> NSPoint {
            let r = image.referenceRect
            return image.convert(NSPoint(x:r.minX+r.width*x,y:r.minY+r.height*y),to:nil)
        }
        func send(_ image:NativeMediaView, _ type:NSEvent.EventType, _ location:NSPoint) {
            let e = NSEvent.mouseEvent(with:type,location:location,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
                    windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1)!
            switch type {
            case .leftMouseDown: image.mouseDown(with:e)
            case .leftMouseDragged: image.mouseDragged(with:e)
            default: image.mouseUp(with:e)
            }
        }
        func drag(_ image:NativeMediaView, _ destination:NSPoint, from:NSPoint? = nil) async throws {
            let old = reader.text.string
            send(image,.leftMouseDown,from ?? point(image))
            send(image,.leftMouseDragged,destination)
            try check(old == reader.text.string && reader.imageReferenceBar == nil,"拖动写入文档或误弹引用栏")
            send(image,.leftMouseUp,destination)
            await settle()
        }
        func verifyRow(_ names:[String]) throws {
            let images = media()
            try check(images.map { $0.source.title } == names,"左右顺序不正确 \(images.map { $0.source.title })")
            for (i,image) in images.enumerated() {
                try check(image.column != nil && image.frame.minY == images[0].frame.minY,"列未对齐 \(images.map { $0.frame })")
                try check(image.sourceRange == reader.blocks[i].range && reader.source.substring(with:image.sourceRange) == image.raw,
                          "图片的源码位置不匹配")
                if i > 0 { try check(image.frame.minX >= images[i-1].frame.maxX,"图片重叠") }
            }
            let layout = reader.text.layoutManager!
            let index = reader.source.range(of:"后文").location
            let line = layout.lineFragmentRect(forGlyphAt:layout.glyphIndexForCharacter(at:index),effectiveRange:nil)
            let bottom = images.map { $0.frame.maxY }.max()!
            let gap = reader.text.textContainerOrigin.y + line.minY + (reader.resizingImage?.offset ?? 0) - bottom
            try check(gap >= 0 && gap < 30, "下文被遮挡或间距过大 \(gap)")
        }
        reader.present(path:note.path,body:body,editable:true)
        for _ in 0..<100 where media().contains(where:{ $0.loaded == nil }) { try await Task.sleep(for:.milliseconds(10)) }
        await settle()
        let oldViews = media()
        try check(oldViews.count == 3 && oldViews.allSatisfy { $0.loaded != nil && $0.column == nil },"原文图片加载失败")
        let start = point(oldViews[1])
        send(oldViews[1],.leftMouseDown,start)
        send(oldViews[1],.leftMouseDragged,point(oldViews[0],0.9))
        oldViews[1].cancelImageDrag()
        send(oldViews[1],.leftMouseUp,point(oldViews[0],0.9))
        try check(reader.text.string == body && reader.draft == nil && oldViews[1].alphaValue == 1,"取消拖动留下改动")
        try await drag(oldViews[1],point(oldViews[0],0.92))
        try check(media()[0].column != nil && media()[1].column != nil && media()[2].column == nil,"未合成两列")
        let pair = reader.text.string
        try await drag(media()[2],point(media()[1],0.9))
        try verifyRow(["甲","乙","丙"])
        try check(zip(media(),oldViews).allSatisfy { $0 === $1 } && reader.draft?.removedImages.isEmpty == true,
                  "重排重新加载了图片或错误标记了删除")
        reader.undoEdit(redo:false)
        await settle()
        try check(reader.text.string == pair,"不能一次撤销并排")
        reader.undoEdit(redo:true)
        await settle()
        try verifyRow(["甲","乙","丙"])
        let barPoint = point(media()[1])
        send(media()[1],.leftMouseDown,barPoint)
        send(media()[1],.leftMouseUp,barPoint)
        await settle()
        guard let bar = reader.imageReferenceBar else { throw Failure("缺少引用栏") }
        try check(bar.field.stringValue == b && bar.frame.maxY == media()[0].frame.minY &&
                  bar.frame.width >= media()[2].frame.maxX - media()[0].frame.minX,"引用栏未跨列或暴露布局标记")
        try check(!bar.subviews.compactMap { $0 as? NSButton }.contains { $0.title == "标注" },"仍有多余的标注按钮")
        let editor = media()[1].imageCaption
        try check(editor.isEditing && editor.captionField.currentEditor() === window.firstResponder &&
                  editor.frame.height > 0 && editor.frame.height <= 30,"单击图片没有直接聚焦图下单行标注")
        try snapshot("image-caption-focus")
        editor.cancelEditing()
        reader.dismissImageReference()
        await settle()
        for i in 0..<3 {
            let label = media()[i].imageCaption
            let location = point(media()[i])
            send(media()[i],.leftMouseDown,location)
            send(media()[i],.leftMouseUp,location)
            guard let caption = label.captionField.currentEditor() as? NSTextView, window.firstResponder === caption else {
                throw Failure("单击不能直接输入标注")
            }
            if i == 0 {
                try check(caption.string == "正常细胞 · 结构完整" && caption.selectedRange() == NSRange(location:caption.string.utf16.count,length:0),
                          "旧标注未合并或光标未定位至末尾")
                caption.insertText("，形态稳定。",replacementRange:caption.selectedRange())
            } else {
                caption.insertText(marks[i],replacementRange:caption.selectedRange())
            }
            caption.doCommand(by:#selector(NSResponder.insertNewline(_:)))
            await settle()
            try check(media()[i].source.metadata.caption == marks[i] && media()[i].source.metadata.title.isEmpty,
                      "单行标注保存异常 \(media()[i].raw)")
        }
        try verifyRow(["甲","乙","丙"])
        try await Task.sleep(for:.milliseconds(80))
        try snapshot("image-columns")
        let labeled = reader.text.string
        try check(window.firstResponder === reader.text, "保存标注后无法直接使用正文撤销快捷键")
        reader.undoEdit(redo:false)
        await settle()
        try check(media()[2].source.metadata.caption.isEmpty && media()[1].source.metadata.caption == marks[1],
                  "撤销标注影响了相邻图片")
        reader.undoEdit(redo:true)
        await settle()
        try check(reader.text.string == labeled && reader.text.selectedRange().length == 0,"还原标注后仍选中隐藏的图片源码")
        let detail = media()[0].imageCaption
        let target = detail.captionField.convert(NSPoint(x:10,y:6),to:nil)
        let hit = reader.hitTest(detail.captionField.convert(NSPoint(x:10,y:6),to:reader.superview))
        try check(hit === detail, "图注点击命中错误 \(String(describing:hit))")
        let click = NSEvent.mouseEvent(with:.leftMouseDown,location:target,modifierFlags:[],
                timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,
                context:nil,eventNumber:1,clickCount:1,pressure:1)!
        hit?.mouseDown(with:click)
        guard let field = detail.captionField.currentEditor() as? NSTextView else { throw Failure("点击说明未进入编辑") }
        field.insertText("不应保存",replacementRange:NSRange(location:0,length:field.string.utf16.count))
        field.doCommand(by:#selector(NSResponder.cancelOperation(_:)))
        await settle()
        try check(reader.text.string == labeled && detail.captionField.stringValue == marks[0],"Esc 未还原标注")
        let widths = media().map { $0.columnWidth }
        let divider = point(media()[0],0.994)
        // These three SVGs are square. Check the actual pictures and the text
        // below them before mouse-up, independently of any resize overlay.
        func pictures() throws -> [NSImageView] {
            let views = media().compactMap { $0.subviews.compactMap { $0 as? NSImageView }.first }
            try check(views.count == 3 && views.allSatisfy { !$0.isHidden && $0.image != nil },"并排图片预览缺失")
            return views
        }
        let originalFrames = try pictures().map { $0.frame }
        func verifyResize(_ dx:CGFloat, _ dy:CGFloat) throws {
            try verifyRow(["甲","乙","丙"])
            let views = try pictures()
            let sizes = [NSSize(width:widths[0]+dx,height:originalFrames[0].height+dy),
                         NSSize(width:widths[1]-dx,height:originalFrames[1].height-dx),originalFrames[2].size]
            try check(views.map { $0.frame.size } == sizes,"列中图片尺寸没有实时更新 \(views.map { $0.frame.size })")
            let bottom = views.map { $0.convert($0.bounds,to:reader.text).maxY }.max()!
            for (i,image) in media().enumerated() {
                let caption = image.imageCaption.convert(image.imageCaption.bounds,to:reader.text)
                let rect = views[i].convert(views[i].bounds,to:reader.text)
                try check(caption.minY == bottom && caption.minX == rect.minX && caption.width == rect.width &&
                          image.imageCaption.captionField.stringValue == marks[i],"第 \(i+1) 列的标注未随图片移动")
            }
        }
        let first = media()[0]
        send(first,.leftMouseDown,divider)
        send(first,.leftMouseDragged,NSPoint(x:divider.x+46,y:divider.y))
        await settle()
        try verifyResize(46,46)
        try check(reader.text.string == labeled && reader.draft?.text == labeled,"分隔线预览写入了正文")
        send(first,.leftMouseDragged,divider)
        await settle()
        try verifyResize(0,0)
        send(first,.leftMouseUp,divider)
        await settle()
        try check(reader.text.string == labeled && reader.draft?.text == labeled && reader.imageReferenceBar == nil,
                  "分隔线拖回原点后改写了正文或误弹引用栏")

        let rect = originalFrames[0]
        let corner = first.convert(NSPoint(x:rect.maxX-5,y:rect.minY+5),to:nil)
        let end = NSPoint(x:corner.x+24,y:corner.y-42)
        send(first,.leftMouseDown,corner)
        send(first,.leftMouseDragged,end)
        await settle()
        try verifyResize(24,42)
        try check(reader.text.string == labeled && reader.draft?.text == labeled,"拖动列中图片右下角时提前改写了正文")
        send(first,.leftMouseUp,end)
        await settle()
        try verifyResize(24,42)
        try check(media()[0].source.height != nil && reader.draft?.text == reader.text.string &&
                  reader.text.string != labeled,"列中图片的独立高度没有保存")
        reader.undoEdit(redo:false)
        await settle()
        try verifyResize(0,0)
        try check(reader.text.string == labeled && media()[0].source.height == nil,"未能一步撤销列宽与图片高度")

        try await drag(media()[0],NSPoint(x:divider.x+46,y:divider.y),from:divider)
        try check(media().map { $0.columnWidth } == [widths[0]+46,widths[1]-46,widths[2]],
                  "调整相邻两列的宽度错误 \(widths) → \(media().map { $0.columnWidth })")
        try verifyRow(["甲","乙","丙"])
        let resized = reader.text.string
        reader.undoEdit(redo:false)
        await settle()
        try check(reader.text.string == labeled,"拖宽不能撤销")
        reader.undoEdit(redo:true)
        await settle()
        try await drag(media()[2],point(media()[0],0.1))
        try verifyRow(["丙","甲","乙"])
        try check(media()[0].source.metadata.caption == marks[2] && media()[1].columnWidth == widths[0]+46,"标注或宽度未随图移动")
        try await drag(media()[0],point(media()[1],0.5,0.02))
        try check(media()[2].column == nil && media()[2].frame.minY > media()[0].frame.maxY,"拖到下边未拆出")
        reader.undoEdit(redo:false)
        await settle()
        reader.undoEdit(redo:false)
        await settle()
        try check(reader.text.string == resized,"拆出与重排撤销失败")
        reader.equalizeImageColumns(media()[0])
        await settle()
        try check(media().map { $0.columnWidth } == widths,"未恢复等宽")
        media()[2].onChange?("")
        await settle()
        try verifyRow(["甲","乙"])
        reader.text.setSelectedRange(reader.blocks[1].range)
        reader.text.deleteBackward(nil)
        await settle()
        try check(media().count == 1 && media()[0].column == nil && media()[0].source.metadata.row == nil &&
                  media()[0].referenceRect.width == 148 && media()[0].source.metadata.caption == marks[0],"移除列后单图未还原")
        reader.undoEdit(redo:false)
        await settle()
        reader.undoEdit(redo:false)
        await settle()
        try verifyRow(["甲","乙","丙"])
        reader.focusText(at:0)
        reader.moveParagraph(forward:true)
        try check(reader.text.selectedRange().location > NSMaxRange(reader.blocks[2].range),"Tab 进入了图片源码")
        reader.focusText(at:reader.storage.length)
        reader.moveParagraph(forward:false)
        try check(reader.text.selectedRange().location < reader.blocks[0].range.location,"Shift-Tab 进入了图片源码")
        let beforeResize = reader.text.string
        window.setContentSize(NSSize(width:320,height:850))
        await settle()
        try check(media()[2].frame.minY > media()[0].frame.maxY &&
                  media().allSatisfy { $0.frame.maxX <= reader.text.bounds.width } && reader.text.string == beforeResize,
                  "窄窗口未换行或覆盖了文档")
        try check(media().allSatisfy { $0.imageCaption.frame.height == 28 && $0.imageCaption.captionField.maximumNumberOfLines == 1 },
                  "窄列中标注没有保持单行")
        try snapshot("image-columns-narrow")
        let narrow = media()[0].imageCaption
        try check(narrow.toolTip == marks[0] && narrow.captionField.lineBreakMode == .byTruncatingTail,
                  "窄列中的标注没有省略提示或悬停全文")
        narrow.beginEditing()
        guard let input = narrow.captionField.currentEditor() as? NSTextView else { throw Failure("窄列中无法编辑标注") }
        try check(input.string == marks[0] && input.selectedRange().location == marks[0].utf16.count,
                  "窄列中编辑丢失了末尾文字")
        narrow.cancelEditing()
        window.setContentSize(NSSize(width:840,height:850))
        await settle()
        try verifyRow(["甲","乙","丙"])
        try check(model.finishInlineNote(),"保存失败 " + (model.inlineNote?.status ?? ""))
        let saved = Document(try String(contentsOf:file,encoding:.utf8)).body
        try check(saved == beforeResize,"保存与编辑不一致")
        reader.present(path:"other.md",body:"",editable:false)
        reader.present(path:note.path,body:saved,editable:false)
        await settle()
        try verifyRow(["甲","乙","丙"])
        media()[0].imageCaption.beginEditing()
        reader.moveImage(media()[2],to:media()[0],placement:.left)
        try check(!media()[0].imageCaption.isEditing && reader.text.string == saved &&
                  media()[1].source.metadata.caption == marks[1],"只读保护或重开失败")
        print("通过原生图列拖动、撤销、引用栏、单击单行标注、旧标题合并、跨列调整、拆分、删除、窄窗、保存回读及只读保护")
    }
}
