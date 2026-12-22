import AppKit

@main @MainActor struct NativeMediaTests {
    static func main() async throws {
        _ = NSApplication.shared
        func check(_ ok: Bool, _ reason: String) throws { if !ok { throw Failure(reason) } }
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let project = try Files.create(root,title:"原生媒体",intent:"")
        let model = Workspace(initialRoot:root)
        model.open(project)
        let note = "memo.md"
        let markdown = NativeMediaSource(#"![a\[b\]](assets/a%20b.svg "标题"){width=320}{align=right}"#)
        try check(markdown.title == "a[b]" && markdown.src == "assets/a%20b.svg" &&
                  markdown.width == 320 && markdown.alignment == "right","图片语法或宽度错误")
        try check(markdown.withLayout(width:nil,alignment:"left") == #"![a\[b\]](assets/a%20b.svg "标题"){align=left}"#,"调宽改变了原文")
        let html = NativeMediaSource(#"<img alt="甲&amp;乙" src='https://example.org/?a=1&amp;b=2'>"#)
        try check(html.title == "甲&乙" && html.src == "https://example.org/?a=1&b=2","HTML 实体未解码")
        let video = NativeMediaSource(#"<video controls muted><source src='references/files/a.mov'></video>"#)
        try check(video.isVideo && video.src == "references/files/a.mov","视频标签解析错误")
        let svg = """
        <svg viewBox="0 0 80 40" xmlns="http://www.w3.org/2000/svg">
          <title>示意图</title>
          <circle r="1" cx="4" cy="10"><animate attributeName="r" values="1;5;1" dur="2s" repeatCount="indefinite"/></circle>
          <rect width="8" height="8"><animateTransform type="rotate" from="0 4 4" to="90 4 4" dur="1s"/></rect>
          <path id="guide" d="M0 0 L12 12"/>
          <circle r="2"><animateMotion dur="2s"><mpath href="#guide"/></animateMotion></circle>
          <path d="M0 0 L5 5"><animateMotion path="M 0 0 Q 4 4 8 0" dur="1s"/></path>
        </svg>
        """
        let source = NativeMediaSource(svg)
        let image = try await NativeMediaImage.load(source,url:nil)
        try check(image.svg && image.animated && image.image.size == NSSize(width:80,height:40),"矢量尺寸或动画标记错误")
        let embedded = NativeMediaSource("![](data:image/svg+xml;base64," + image.data.base64EncodedString() + ")")
        let embeddedImage = try await NativeMediaImage.load(embedded,url:nil)
        try check(embeddedImage.image.size == image.image.size && embeddedImage.data == image.data,"数据 URI 解码错误")
        let cached = try await NativeMediaImage.load(source,url:nil)
        try check(image === cached,"重复加载未复用同一图像")
        let animation = try NativeMediaSVG(data:image.data)
        let data = await animation.data(at:0.5)
        let result = String(decoding:data ?? Data(),as:UTF8.self)
        try check(result.contains("r=\"3.0\"") && result.contains("rotate(45.0 4.0 4.0)") && result.contains("translate(3.0 3.0)"),"动画插值错误 " + result)
        let frame = await animation.render(at:0.75,size:SVGFrameRenderer.Size(points:image.image.size,scale:1)!)
        try check(frame.image?.width == 80 && frame.image?.height == 40,"动画画面未渲染")
        let dangerous = #"<svg xmlns="http://www.w3.org/2000/svg" onclick="doIt()"><script>alert(1)</script><image href="file:///private/secret"/><use href="https://localhost/remote"/><circle fill="url(#gradient)"/></svg>"#
        let safe = String(decoding:try NativeMediaSVG.presentationData(Data(dangerous.utf8)),as:UTF8.self)
        try check(!safe.contains("script") && !safe.contains("onclick") && !safe.contains("file:") && !safe.contains("localhost") && safe.contains("url(#gradient)"),"外部资源清理错误")
        // CoreSVG scrambles Chinese fallback glyphs unless the fill is a literal color.
        func ink(_ attributes:String,_ body:String) async throws -> Data {
            let xml = "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 240 40\" font-family=\"-apple-system, sans-serif\" \(attributes)>\(body)</svg>"
            let loaded = try await NativeMediaImage.load(NativeMediaSource(xml),url:nil)
            let area = SVGFrameRenderer.Size(points:NSSize(width:240,height:40),scale:2)!
            let canvas = area.canvas()!
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = NSGraphicsContext(cgContext:canvas,flipped:false)
            loaded.image.draw(in:area.bounds)
            return Data(bytes:canvas.data!,count:canvas.bytesPerRow*canvas.height)
        }
        func label(_ paint:String) -> String { "<text x=\"8\" y=\"26\" font-size=\"16\" \(paint)>癌症早筛 Tempus 病历</text>" }
        let literal = try await ink("",label("fill=\"rgb(13, 80, 13)\""))
        for (root,body) in [("style=\"color:rgb(13, 80, 13)\"",label("fill=\"currentColor\"")),
                            ("fill=\"currentColor\" color=\"rgb(13, 80, 13)\"",label("")),
                            ("color=\"red\"","<g style=\"color: rgb(13, 80, 13) !important\">" + label("style=\"fill:currentColor\"") + "</g>"),
                            ("color=\"rgb(13, 80, 13)\"","<style>.a{fill:currentcolor}</style>" + label("class=\"a\""))] {
            let actual = try await ink(root,body)
            try check(actual == literal,"currentColor 中文字形错误 " + root)
        }
        let gradient = "<defs><linearGradient id=\"g\"><stop stop-color=\"rgb(13, 80, 13)\"/></linearGradient></defs>"
        let graded = String(decoding:try NativeMediaSVG.presentationData(Data(("<svg>" + gradient + label("fill=\"url(#g)\"") + "</svg>").utf8)),as:UTF8.self)
        try check(graded.contains("font-family:PingFang SC") && graded.contains("url(#g)"),"渐变中文未指定字体")
        let assets = project.url.appendingPathComponent("assets")
        try fm.createDirectory(at:assets,withIntermediateDirectories:true)
        let file = assets.appendingPathComponent("a b.svg")
        try image.data.write(to:file)
        let local = try markdown.resolve(in:model,path:note)
        try check(local?.path == file.resolvingSymlinksInPath().path,"图片路径解析错误")
        let view = NativeMediaView(raw:markdown.content + markdown.suffix,model:model,path:note)
        for _ in 0..<100 where view.loaded == nil { try await Task.sleep(for:.milliseconds(10)) }
        try check(view.loaded != nil && view.height(for:200) == 100 && view.height(for:600) == 160,
                  "原生视图未按比例缩放")
        view.isEditable = true
        view.frame = NSRect(x:0,y:0,width:600,height:160)
        let host = NSWindow(contentRect:view.frame,styleMask:.borderless,backing:.buffered,defer:false)
        host.isReleasedWhenClosed = false
        defer { host.close() }
        host.contentView?.addSubview(view)
        view.layoutSubtreeIfNeeded()
        let picture = view.subviews.compactMap { $0 as? NSImageView }.first
        for _ in 0..<100 where picture?.image == nil { try await Task.sleep(for:.milliseconds(10)) }
        try check(picture?.frame.minX == 280 && picture?.image != nil,"原生视图位置或渲染错误")
        // Test the decisions used by mouseDown without showing a preview window.
        func verifyClicks(_ image:NativeMediaView, _ point:NSPoint, _ label:String) throws {
            try check(image.imageClick(count:1,at:point) == .reference, label + "单击未显示引用")
            try check(image.imageClick(count:2,at:point) == .preview, label + "双击未进入预览")
            try check(image.imageClick(count:3,at:point) == .ignore, label + "三击误触操作")
        }
        try verifyClicks(view,NSPoint(x:440,y:80),"本地 SVG")
        try check(view.imageClick(count:1,at:NSPoint(x:282,y:80)) == .resize &&
                  view.imageClick(count:1,at:NSPoint(x:20,y:80)) == .ignore,"调宽手柄或空白边缘识别错误")
        let remote = NativeMediaSource("![](https://example.invalid/icon%2ESVG?width=400#panel)")
        try check(remote.declaresSVG && embedded.declaresSVG && source.declaresSVG,"SVG 标识解析错误")
        let fresh = NativeMediaView(raw:svg.replacingOccurrences(of:"示意图",with:"尚未载入"),model:model,path:note)
        fresh.isEditable = true
        fresh.frame = NSRect(x:0,y:0,width:80,height:40)
        try check(fresh.loaded == nil && fresh.imageClick(count:1,at:NSPoint(x:40,y:20)) == .reference,
                  "载入期间无法查看图片引用")
        for raw in [svg,embedded.content,"<img src='assets/a%20b.svg'>"] {
            let drawing = NativeMediaView(raw:raw,model:model,path:note)
            drawing.isEditable = true
            var edits = 0
            drawing.onEditSource = { edits += 1 }
            drawing.frame = NSRect(x:0,y:0,width:80,height:40)
            let point = NSPoint(x:40,y:20)
            for _ in 0..<100 where drawing.loaded == nil { try await Task.sleep(for:.milliseconds(10)) }
            drawing.layoutSubtreeIfNeeded()
            try check(drawing.loaded?.svg == true && drawing.hitTest(point) === drawing,"内嵌图像命中失败")
            try verifyClicks(drawing,point,"内嵌 SVG 或 HTML 图片")
            let menu = drawing.imageMenu()
            let index = menu.indexOfItem(withTitle:"编辑源码")
            try check(edits == 0 && index >= 0 && menu.items[index].isEnabled,"右键菜单打开即进入源码或无法编辑")
            menu.performActionForItem(at:index)
            try check(edits == 1,"明确点击菜单后未打开编辑")
            drawing.isEditable = false
            try check(drawing.imageMenu().item(withTitle:"编辑源码")?.isEnabled == false,"只读图像允许编辑")
            try verifyClicks(drawing,point,"只读 SVG")
        }
        func writeBitmap(_ width:Int, _ height:Int, _ name:String) throws {
            guard let bitmap = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:width,pixelsHigh:height,
                                bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,
                                colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0),
                  let png = bitmap.representation(using:.png,properties:[:]) else { throw Failure("无法生成位图样本") }
            try png.write(to:assets.appendingPathComponent(name))
        }
        try writeBitmap(48,32,"bitmap.png")
        let photo = NativeMediaView(raw:"![图](assets/bitmap.png)",model:model,path:note)
        photo.isEditable = true
        photo.frame = NSRect(x:0,y:0,width:48,height:32)
        var bitmapEdits = 0
        photo.onEditSource = { bitmapEdits += 1 }
        for _ in 0..<100 where photo.loaded == nil { try await Task.sleep(for:.milliseconds(10)) }
        photo.layoutSubtreeIfNeeded()
        let middle = NSPoint(x:24,y:16)
        try check(photo.loaded?.svg == false,"位图未加载")
        try verifyClicks(photo,middle,"普通位图")
        let bitmapMenu = photo.imageMenu()
        let sourceItem = bitmapMenu.indexOfItem(withTitle:"编辑源码")
        try check(sourceItem >= 0 && bitmapEdits == 0,"位图菜单缺少源码选项或提前进入编辑")
        bitmapMenu.performActionForItem(at:sourceItem)
        try check(bitmapEdits == 1,"位图右键未进入源码编辑")
        photo.isEditable = false
        try verifyClicks(photo,middle,"只读位图")

        // A fixed eight-point resize handle used to swallow the entire 4 × 3 image.
        try writeBitmap(4,3,"tiny.png")
        let tiny = NativeMediaView(raw:"![小图](assets/tiny.png)",model:model,path:note)
        tiny.isEditable = true
        for _ in 0..<100 where tiny.loaded == nil { try await Task.sleep(for:.milliseconds(10)) }
        tiny.frame = NSRect(x:0,y:0,width:320,height:tiny.height(for:320))
        tiny.layoutSubtreeIfNeeded()
        let rect = tiny.referenceRect
        try check(tiny.loaded != nil && rect.size == NSSize(width:4,height:3),"4×3 小图未按实际尺寸加载")
        try verifyClicks(tiny,NSPoint(x:rect.midX,y:rect.midY),"4×3 小图中心")

        let missing = NativeMediaView(raw:"![失效图片](assets/missing.png)",model:model,path:note)
        missing.frame = NSRect(x:0,y:0,width:320,height:48)
        for _ in 0..<100 where missing.toolTip == nil { try await Task.sleep(for:.milliseconds(10)) }
        missing.layoutSubtreeIfNeeded()
        try check(missing.loaded == nil && missing.toolTip != nil,"未进入缺失图片状态")
        for editable in [true,false] {
            missing.isEditable = editable
            try check(missing.imageClick(count:1,at:NSPoint(x:160,y:24)) == .reference,
                      "缺失图片无法查看原引用")
        }
        let invalidPNG = assets.appendingPathComponent("not-an-image.png")
        try Data("图像扩展名不应代替内容校验".utf8).write(to:invalidPNG)
        let invalidImage = try? await NativeMediaImage.load(NativeMediaSource("![](assets/not-an-image.png)"),url:invalidPNG)
        try check(invalidImage == nil,"错误地接收了伪装成 PNG 的文本")
        let disk = try await NativeMediaImage.load(markdown,url:local)
        try check(disk.data == image.data,"本地文件内容错误")
        for invalid in ["file:///etc/hosts","%2Fetc%2Fhosts","javascript:alert(1)","assets/%2E%2E/%2E%2E/%2E%2E/%2E%2E/out.svg","project.json"] {
            let rejected = NativeMediaSource("![](" + invalid + ")")
            try check((try? rejected.resolve(in:model,path:note)) == nil,"越界或非图像路径可读 " + invalid)
        }
        let alias = assets.appendingPathComponent("escape.svg")
        try fm.createSymbolicLink(at:alias,withDestinationURL:URL(fileURLWithPath:"/etc/hosts"))
        try check((try? NativeMediaSource("![](assets/escape.svg)").resolve(in:model,path:note)) == nil,"符号链接越界")
        print("原生媒体通过：图片与视频语法、单击查看引用、双击预览、小图与失效图片、右键编辑、尺寸与布局、缓存复用、动画、资源边界")
    }
}
