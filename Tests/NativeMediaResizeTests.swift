import AppKit

@main @MainActor struct NativeMediaResizeTests {
    static func main() async throws {
        _ = NSApplication.shared
        func check(_ ok: Bool, _ reason: String) throws { if !ok { throw Failure(reason) } }
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at:root) }
        let project = try Files.create(root,title:"图像调宽",intent:"")
        let model = Workspace(initialRoot:root)
        let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" width="320" height="160">
          <title>测试😀</title>
          <rect width="320" height="160" fill="#5588aa"/>
          <circle cx="24" cy="24" r="6"><animate attributeName="r" values="6;10;6" dur="3s" repeatCount="indefinite"/></circle>
        </svg>
        """
        let external = "![外部图](assets/a.svg){width=240}{align=right}"
        let source = "前文😀\n\n  " + svg + "  \n\n中间\n\n" + external + "\n\n末尾"
        let entry = Entry(kind:.concepts,title:"测试",body:source)
        let url = project.url.appendingPathComponent(entry.path)
        try Data(entry.encoded().utf8).write(to:url)
        let assets = url.deletingLastPathComponent().appendingPathComponent("assets")
        try fm.createDirectory(at:assets,withIntermediateDirectories:true)
        try Data(svg.utf8).write(to:assets.appendingPathComponent("a.svg"))
        model.open(project,at:.entry(entry.id))
        let window = NSWindow(contentRect:.init(x:0,y:0,width:720,height:620),styleMask:.borderless,backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false
        let reader = NativeReaderView(model:model)
        window.contentView = reader
        model.noteReader = reader
        defer { reader.detach(); window.close() }
        reader.present(path:entry.path,body:source,editable:true)
        guard reader.blocks.count == 2, let a = reader.blocks[0].view as? NativeMediaView,
              let b = reader.blocks[1].view as? NativeMediaView else { throw Failure("图片未挂载") }
        for _ in 0..<100 where a.loaded == nil || b.loaded == nil { try await Task.sleep(for:.milliseconds(10)) }
        try check(a.loaded?.animated == true && b.loaded?.svg == true,"图片未加载")
        func settle() async {
            await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } }
            reader.layoutSubtreeIfNeeded()
        }
        await settle()
        reader.positionBlocks()
        await settle()
        func edge(_ media:NativeMediaView, left:Bool = false) -> NSPoint {
            let rect = media.referenceRect
            return media.convert(.init(x:left ? rect.minX+5 : rect.maxX-5,y:rect.midY),to:nil)
        }
        func event(_ media:NativeMediaView,_ type:NSEvent.EventType,_ start:NSPoint,_ dx:CGFloat = 0) {
            let e = NSEvent.mouseEvent(with:type,location:NSPoint(x:start.x+dx,y:start.y),modifierFlags:[],
                    timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,
                    context:nil,eventNumber:1,clickCount:1,pressure:1)!
            switch type {
            case .leftMouseDown: media.mouseDown(with:e)
            case .leftMouseDragged: media.mouseDragged(with:e)
            default: media.mouseUp(with:e)
            }
        }
        func preview() -> MediaResizePreview? { reader.text.subviews.compactMap { $0 as? MediaResizePreview }.first }
        let start = edge(a), frames = reader.blocks.map { $0.view.frame }
        let image = a.loaded
        var resizes = 0
        let heightChanged = a.onHeightChange
        a.onHeightChange = { resizes += 1; heightChanged?() }
        event(a,.leftMouseDown,start)
        for dx in 1...60 {
            event(a,.leftMouseDragged,start,CGFloat(dx))
            if dx.isMultiple(of:10) { await settle() }
        }
        try check(preview()?.frame.width == 380 && preview()?.frame.minY == frames[0].minY &&
                  reader.blocks.map { $0.view.frame } == frames && resizes == 0,"拖动重排了正文或图片偏移")
        try check(reader.text.string == source && model.inlineNote == nil && !reader.edits.canUndo,"拖动预览写入了正文")
        event(a,.leftMouseUp,start,64)
        await settle()
        let resized = source.replacingOccurrences(of:"</svg>",with:"</svg>{width=384}")
        try check(preview() == nil && reader.text.string == resized && reader.draft?.text == resized,"未保留缩进、尾部空格或松手位置")
        try check(reader.blocks[0].view === a && a.loaded === image && a.referenceRect.size == NSSize(width:384,height:192) &&
                  b.frame.minY == frames[1].minY+32 && reader.source.substring(with:b.sourceRange) == external,"缩放重建了图片或未移动后文")
        reader.undoEdit(redo:false)
        await settle()
        try check(reader.text.string == source && reader.blocks[0].view === a && a.source.width == nil &&
                  reader.blocks.map { $0.view.frame } == frames,"首次添加宽度后撤销错误")
        reader.undoEdit(redo:true)
        await settle()
        try check(reader.text.string == resized && reader.blocks[0].view === a && a.referenceRect.width == 384,"重做错误")
        let right = edge(b,left:true)
        event(b,.leftMouseDown,right)
        event(b,.leftMouseDragged,right,-38)
        event(b,.leftMouseUp,right,-40)
        await settle()
        try check(b.referenceRect.maxX == b.bounds.width && b.source.width == 280 && b.source.alignment == "right","右对齐缩放方向错误")
        b.onChange?(b.source.withLayout(width:280,alignment:"center"))
        await settle()
        for left in [true,false] {
            let point = edge(b,left:left)
            let dx:CGFloat = left ? -22 : 17
            let width = b.referenceRect.width + abs(dx)*2
            event(b,.leftMouseDown,point)
            event(b,.leftMouseDragged,point,dx)
            try check(preview()?.frame.midX == b.frame.midX && preview()?.frame.width == width,"居中图无法双侧调宽")
            event(b,.leftMouseUp,point,dx)
            await settle()
            try check(b.referenceRect.midX == b.bounds.midX && b.source.width == width,"居中图松手位置偏移")
        }
        let point = edge(b)
        let saved = reader.text.string
        event(b,.leftMouseDown,point)
        event(b,.leftMouseDragged,point,-1000)
        try check(preview()?.frame.width == 24,"最小宽度失效")
        event(b,.leftMouseUp,point)
        try check(reader.imageReferenceBar == nil && reader.text.string == saved && preview() == nil,"拖回原点误触引用栏")
        event(b,.leftMouseDown,point)
        event(b,.leftMouseDragged,point,60)
        b.isEditable = false
        event(b,.leftMouseUp,point,60)
        try check(reader.text.string == saved && preview() == nil,"只读切换未取消预览")
        b.isEditable = true
        event(b,.leftMouseDown,point)
        event(b,.leftMouseDragged,point,1000)
        event(b,.leftMouseUp,point,1000)
        await settle()
        let full = edge(b)
        event(b,.leftMouseDown,full)
        event(b,.leftMouseDragged,full,60)
        event(b,.leftMouseUp,full,60)
        try check(b.referenceRect.width == b.bounds.width && reader.imageReferenceBar == nil,"已到最大宽度时误弹引用栏")
        try check(try Data(contentsOf:assets.appendingPathComponent("a.svg")) == Data(svg.utf8),"写入改变了原图")
        print("通过 SVG 连续拖动、预览隔离、松手、撤销重做、后文位置、三种对齐、边界和取消测试")
    }
}
