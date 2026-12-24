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
        let pngSource = "![位图](assets/b.png){width=240}" + ImageMetadata(caption:"位图标注").suffix
        let source = "前文😀\n\n  " + svg + "  \n\n中间\n\n" + external + "\n\n" + pngSource + "\n\n末尾"
        let entry = Entry(kind:.concepts,title:"测试",body:source)
        let url = project.url.appendingPathComponent(entry.path)
        try Data(entry.encoded().utf8).write(to:url)
        let assets = url.deletingLastPathComponent().appendingPathComponent("assets")
        try fm.createDirectory(at:assets,withIntermediateDirectories:true)
        try Data(svg.utf8).write(to:assets.appendingPathComponent("a.svg"))
        let bitmap = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:120,pixelsHigh:60,bitsPerSample:8,
                      samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
        for y in 0..<60 {
            for x in 0..<120 {
                var pixel: [Int] = (90..<108).contains(x) ? [0,0,0,255] : [51,140,204,255]
                bitmap.setPixel(&pixel,atX:x,y:y)
            }
        }
        let png = bitmap.representation(using:.png,properties:[:])!
        try png.write(to:assets.appendingPathComponent("b.png"))
        model.open(project,at:.entry(entry.id))
        let window = NSWindow(contentRect:.init(x:0,y:0,width:720,height:860),styleMask:.borderless,backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false
        let reader = NativeReaderView(model:model)
        reader.drawsBackground = true
        reader.backgroundColor = .white
        window.contentView = reader
        model.noteReader = reader
        defer { reader.detach(); window.close() }
        reader.present(path:entry.path,body:source,editable:true)
        guard reader.blocks.count == 3, let a = reader.blocks[0].view as? NativeMediaView,
              let b = reader.blocks[1].view as? NativeMediaView,
              let c = reader.blocks[2].view as? NativeMediaView else { throw Failure("图片未挂载") }
        for _ in 0..<100 where a.loaded == nil || b.loaded == nil || c.loaded == nil { try await Task.sleep(for:.milliseconds(10)) }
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
        func event(_ media:NativeMediaView,_ type:NSEvent.EventType,_ start:NSPoint,_ dx:CGFloat = 0,_ dy:CGFloat = 0) {
            let e = NSEvent.mouseEvent(with:type,location:NSPoint(x:start.x+dx,y:start.y+dy),modifierFlags:[],
                    timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,
                    context:nil,eventNumber:1,clickCount:1,pressure:1)!
            switch type {
            case .leftMouseDown: media.mouseDown(with:e)
            case .leftMouseDragged: media.mouseDragged(with:e)
            default: media.mouseUp(with:e)
            }
        }
        func picture(_ media: NativeMediaView) -> NSImageView {
            media.subviews.compactMap { $0 as? NSImageView }.first!
        }
        func checkPicture(_ media:NativeMediaView, _ size:NSSize) throws {
            let view = picture(media)
            try check(!view.isHidden && view.image != nil && view.frame.size == size && media.referenceRect == view.frame,
                      "图片与预览尺寸不一致 \(view.frame) / \(size)")
            guard let rep = view.bitmapImageRepForCachingDisplay(in:view.bounds) else { throw Failure("无法读取预览") }
            view.cacheDisplay(in:view.bounds,to:rep)
            // A solid background reaches all four edges. Check the pixels,
            // not just the frame, to catch clipping or a letterboxed SVG.
            for x in [4,rep.pixelsWide-5] {
                for y in [4,rep.pixelsHigh-5] {
                    let color = rep.colorAt(x:x,y:y)?.usingColorSpace(.sRGB)
                    try check((color?.alphaComponent ?? 0) > 0.9 && (color?.blueComponent ?? 0) > 0.5 &&
                              (color?.redComponent ?? 1) < 0.5, "预览边缘出现留白或旧图 \(x),\(y) \(String(describing:color))")
                }
            }
        }
        func snapshot(_ name:String) throws {
            guard let output = ProcessInfo.processInfo.environment["FEYNMAN_LAYOUT_OUTPUT"],
                  let rep = reader.bitmapImageRepForCachingDisplay(in:reader.bounds) else { return }
            reader.cacheDisplay(in:reader.bounds,to:rep)
            try rep.representation(using:.png,properties:[:])?.write(to:URL(fileURLWithPath:output).appendingPathComponent(name + ".png"))
        }
        func corner(_ media:NativeMediaView, left:Bool, top:Bool) -> NSPoint {
            let rect = picture(media).frame
            return media.convert(NSPoint(x:left ? rect.minX+5 : rect.maxX-5,y:top ? rect.maxY-5 : rect.minY+5),to:nil)
        }
        for _ in 0..<100 where picture(a).image == nil || picture(b).image == nil {
            try await Task.sleep(for:.milliseconds(10))
        }
        // Compare the rendered line following the image, not just the view frames.
        let layout = reader.text.layoutManager!
        let glyph = layout.glyphIndexForCharacter(at:reader.source.range(of:"中间").location)
        let line = layout.lineFragmentRect(forGlyphAt:glyph,effectiveRange:nil)
        let origin = reader.text.textContainerOrigin
        func ink(_ delta:CGFloat) throws -> Data {
            let rect = NSRect(x:origin.x,y:origin.y+line.minY+delta,width:42,height:line.height).integral
            guard let rep = reader.text.bitmapImageRepForCachingDisplay(in:rect) else { throw Failure("正文截图失败") }
            reader.text.cacheDisplay(in:rect,to:rep)
            let bytes = Data(bytes:rep.bitmapData!,count:rep.pixelsHigh*rep.bytesPerRow)
            try check(bytes.contains(where: { $0 > 0 && $0 < 255 }),"图片下的正文没有显示")
            return bytes
        }
        let originalInk = try ink(0)
        try snapshot("start")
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
        try await Task.sleep(for:.milliseconds(25))
        await settle()
        try snapshot("expand")
        try check(try ink(30) == originalInk,"放大时后文未同步移动")
        try checkPicture(a,NSSize(width:380,height:190))
        try check(a.frame.minY == frames[0].minY && b.frame.minY == frames[1].minY+30 && resizes == 0,
                  "预览期间后文未实时移动或触发全文测量")
        try check(reader.text.string == source && model.inlineNote == nil && !reader.edits.canUndo,"拖动预览写入了正文")
        event(a,.leftMouseUp,start,64)
        await settle()
        let resized = source.replacingOccurrences(of:"</svg>",with:"</svg>{width=384}")
        try check(reader.resizingImage == nil && reader.text.string == resized && reader.draft?.text == resized,"未保留缩进、尾部空格或松手位置")
        try check(reader.blocks[0].view === a && a.loaded === image && a.referenceRect.size == NSSize(width:384,height:192) &&
                  b.frame.minY == frames[1].minY+32 && reader.source.substring(with:b.sourceRange) == external,"缩放重建了图片或未移动后文")
        reader.undoEdit(redo:false)
        await settle()
        try check(reader.text.string == source && reader.blocks[0].view === a && a.source.width == nil &&
                  reader.blocks.map { $0.view.frame } == frames,"首次添加宽度后撤销错误")
        reader.undoEdit(redo:true)
        await settle()
        try check(reader.text.string == resized && reader.blocks[0].view === a && a.referenceRect.width == 384,"重做错误")
        for left in [false,true] {
            for top in [false,true] {
                let point = corner(a,left:left,top:top)
                let dx:CGFloat = left ? 84 : -84
                let dy:CGFloat = top ? 55 : -55
                let bitmap = picture(a).image
                event(a,.leftMouseDown,point)
                event(a,.leftMouseDragged,point,dx,dy)
                await settle()
                try checkPicture(a,NSSize(width:300,height:247))
                try check(reader.text.string == resized && b.frame.minY == frames[1].minY+87 &&
                          a.source.height == nil && picture(a).image === bitmap,"四角预览提前写回、移动错误或重绘 SVG")
                event(a,.leftMouseUp,point,dx,dy)
                try await Task.sleep(for:.milliseconds(60))
                await settle()
                try checkPicture(a,NSSize(width:300,height:247))
                try check(a.source.width == 300 && a.source.height == 247 &&
                          reader.text.string == resized.replacingOccurrences(of:"{width=384}",with:"{width=300}{height=247}"),
                          "四角未独立调整宽高")
                reader.undoEdit(redo:false)
                await settle()
                try check(reader.text.string == resized && a.referenceRect.size == NSSize(width:384,height:192),
                          "四角调整无法一次撤销")
            }
        }
        reader.undoEdit(redo:true)
        await settle()
        let custom = reader.text.string
        try check(a.source.height == 247 && a.height(for:150) == 124,"重做或窄窗比例错误")
        let shrink = edge(a)
        event(a,.leftMouseDown,shrink)
        event(a,.leftMouseDragged,shrink,-100)
        await settle()
        try snapshot("shrink")
        try check(try ink(5) == originalInk,"缩小时后文未同步移动")
        try checkPicture(a,NSSize(width:200,height:165))
        try check(b.frame.minY == frames[1].minY+5 && reader.text.string == custom,"缩小时后文错位")
        event(a,.leftMouseUp,shrink,-100)
        await settle()
        try check(a.source.height == 165,"边框未保持调整后的比例")
        reader.undoEdit(redo:false)
        await settle()
        let vertical = corner(a,left:false,top:false)
        event(a,.leftMouseDown,vertical)
        event(a,.leftMouseDragged,vertical,0,90)
        await settle()
        try checkPicture(a,NSSize(width:300,height:157))
        let escape = NSEvent.keyEvent(with:.keyDown,location:vertical,modifierFlags:[],timestamp:0,
                          windowNumber:window.windowNumber,context:nil,characters:"\u{1b}",
                          charactersIgnoringModifiers:"\u{1b}",isARepeat:false,keyCode:53)!
        NSApp.sendEvent(escape)
        event(a,.leftMouseUp,vertical,0,90)
        await settle()
        try check(reader.resizingImage == nil && reader.text.string == custom &&
                  a.referenceRect.size == NSSize(width:300,height:247),"Esc 未还原图片尺寸")
        reader.undoEdit(redo:false)
        await settle()
        let pngCorner = corner(c,left:false,top:false)
        let beforePNG = reader.text.string
        event(c,.leftMouseDown,pngCorner)
        event(c,.leftMouseDragged,pngCorner,-80,0)
        await settle()
        try checkPicture(c,NSSize(width:160,height:120))
        let pngView = picture(c)
        let rep = pngView.bitmapImageRepForCachingDisplay(in:pngView.bounds)!
        pngView.cacheDisplay(in:pngView.bounds,to:rep)
        let stripe = rep.colorAt(x:rep.pixelsWide*4/5,y:rep.pixelsHigh/2)?.usingColorSpace(.sRGB)
        try check((stripe?.blueComponent ?? 1) < 0.1 && c.imageCaption.frame.width == 160 &&
                  c.imageCaption.frame.maxY == pngView.frame.minY,"位图缩小时丢失右侧条纹或标注未随动")
        event(c,.leftMouseUp,pngCorner,-80,0)
        await settle()
        try check(c.source.height == 120 && c.source.width == 160 && c.source.metadata.caption == "位图标注" &&
                  (try Data(contentsOf:assets.appendingPathComponent("b.png"))) == png,"位图宽高、标注或原件异常")
        reader.undoEdit(redo:false)
        await settle()
        try check(reader.text.string == beforePNG && c.referenceRect.width == 240,"位图缩放撤销错误")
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
            try check(picture(b).frame.midX == b.bounds.midX && picture(b).frame.width == width,"居中图无法双侧调宽")
            event(b,.leftMouseUp,point,dx)
            await settle()
            try check(b.referenceRect.midX == b.bounds.midX && b.source.width == width,"居中图松手位置偏移")
        }
        let point = edge(b)
        let saved = reader.text.string, savedFrame = b.frame, savedRect = b.referenceRect
        event(b,.leftMouseDown,point)
        event(b,.leftMouseDragged,point,-1000)
        try check(picture(b).frame.width == 24,"最小宽度失效")
        event(b,.leftMouseUp,point)
        try check(reader.imageReferenceBar == nil && reader.text.string == saved && reader.resizingImage == nil,"拖回原点误触引用栏")
        event(b,.leftMouseDown,point)
        event(b,.leftMouseDragged,point,60)
        reader.present(path:entry.path,body:saved,editable:false)
        event(b,.leftMouseUp,point,60)
        await settle()
        try check(reader.text.string == saved && reader.resizingImage == nil && b.frame == savedFrame &&
                  b.referenceRect == savedRect,"只读切换未取消预览")
        reader.present(path:entry.path,body:saved,editable:true)
        await settle()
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
        print("通过位图与 SVG 四角、等比缩放、缩小与放大预览像素、后文随动、撤销重做、三种对齐、窄窗及 Esc 取消")
    }
}
