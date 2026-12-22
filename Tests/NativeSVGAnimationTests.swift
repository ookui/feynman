import AppKit

// Exercise real view clipping and playback without ordering a window on screen.
@MainActor private final class AnimationWindow: NSWindow {
    var covered = false
    override var occlusionState: NSWindow.OcclusionState { covered ? [] : .visible }
}

@main @MainActor struct NativeSVGAnimationTests {
    static func main() async throws {
        _ = NSApplication.shared
        func check(_ ok:Bool, _ message:String) throws { if !ok { throw Failure(message) } }
        let size = SVGFrameRenderer.Size(points:NSSize(width:64,height:32),scale:2)!
        let small = SVGFrameRenderer.Size(points:NSSize(width:64,height:32),scale:1)!
        let large = SVGFrameRenderer.Size(points:NSSize(width:4000,height:2000),scale:2)!
        try check(large.width <= 3072 && large.width*large.height <= 2_000_000,"动画位图未限制尺寸")
        let circles = (0..<8).map { i in
            "<circle cx=\"\(4+i*8)\" cy=\"16\" r=\"4\" opacity=\"0.5\"/>"
        }.joined()
        let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" width="64" height="32">
          <defs><linearGradient id="paint"><stop stop-color="red"/></linearGradient></defs>
          <rect width="64" height="32" fill="white"/>
          <!-- static and animated transparency groups overlap -->
          <g fill="blue">\(circles)</g>
          <g fill="url(#paint)" opacity="0">\(circles)
            <animate attributeName="opacity" values="0;1;0" calcMode="discrete" dur="1s" repeatCount="indefinite"/>
          </g>
          <rect x="32" width="32" height="32" fill="black"/>
        </svg>
        """
        let animation = try NativeMediaSVG(data:Data(svg.utf8))
        let initial = await animation.render(at:0,size:size)
        let same = await animation.render(at:0.4,size:size)
        let next = await animation.render(at:0.6,size:size)
        let resized = await animation.render(at:0.7,size:small)
        let again = await animation.render(at:1.1,size:size)
        try check(initial.image?.width == 128 && !same.finished && same.image == nil,"相同画面被重复绘制")
        try check(resized.image?.width == 64 && resized.image?.height == 32,"调整尺寸未刷新静止帧")
        func pixel(_ frame:NativeMediaSVG.Frame, x:Int = 8) throws -> NSColor {
            guard let image = frame.image, let value = NSBitmapImageRep(cgImage:image).colorAt(x:x,y:32)?.usingColorSpace(.sRGB)
                else { throw Failure("动图帧缺失") }
            return value
        }
        let blue = try pixel(initial), pink = try pixel(next), black = try pixel(next,x:72)
        try check(blue.blueComponent > 0.95 && blue.redComponent < 0.6 &&
                  pink.redComponent > 0.7 && pink.blueComponent < 0.6,"图层顺序、透明度或渐变定义丢失")
        try check(black.redComponent < 0.05 && black.blueComponent < 0.05 && (try pixel(again)) == blue,
                  "前景被覆盖或循环播放时未恢复画面")
        let fade = """
        <svg xmlns="http://www.w3.org/2000/svg" width="64" height="32">
          <animate attributeName="opacity" begin="1s" values="0;1" dur="1s" fill="freeze"/>
          <rect width="64" height="32" fill="green"/>
        </svg>
        """
        let finite = try NativeMediaSVG(data:Data(fade.utf8))
        let waiting = await finite.render(at:0,size:size)
        let hidden = await finite.render(at:1,size:size)
        let end = await finite.render(at:2,size:size)
        try check(!waiting.finished && !hidden.finished && hidden.image != nil && end.finished && end.image != nil,
                  "延迟开始或根节点透明的动画提前停止")

        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at:root) }
        let model = Workspace(initialRoot:root)
        let window = AnimationWindow(contentRect:NSRect(x:0,y:0,width:200,height:160),
                                     styleMask:.borderless,backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let scroll = NSScrollView(frame:window.contentView!.bounds)
        window.contentView = scroll
        let document = NSView(frame:NSRect(x:0,y:0,width:200,height:1200))
        scroll.documentView = document
        let pictures = [0,1].map { i -> NSImageView in
            let view = NativeMediaView(raw:svg,model:model,path:"test.md")
            view.frame = NSRect(x:10,y:10+i*60,width:52,height:26)
            document.addSubview(view)
            view.layoutSubtreeIfNeeded()
            return view.subviews.compactMap { $0 as? NSImageView }.first!
        }
        func bitmap(_ view:NSImageView) -> CGImage? { view.image?.cgImage(forProposedRect:nil,context:nil,hints:nil) }
        func wait(_ message:String,_ ready:() -> Bool) async throws {
            for _ in 0..<100 {
                scroll.layoutSubtreeIfNeeded()
                if ready() { return }
                try await Task.sleep(for:.milliseconds(20))
            }
            throw Failure(message)
        }
        func moves(_ view:NSImageView) async throws -> Bool {
            let before = view.image
            for _ in 0..<60 { if view.image !== before { return true }; try await Task.sleep(for:.milliseconds(20)) }
            return false
        }
        // The far picture must be ready before it is ever scrolled into view.
        let far = NativeMediaView(raw:svg.replacingOccurrences(of:"white",with:"#fefefe"),model:model,path:"test.md")
        far.frame = NSRect(x:10,y:600,width:52,height:26)
        document.addSubview(far)
        far.layoutSubtreeIfNeeded()
        let distant = far.subviews.compactMap { $0 as? NSImageView }.first!
        scroll.contentView.scroll(to:.zero)
        try await wait("页内 SVG 未提前备好") { (pictures+[distant]).allSatisfy { $0.image != nil } }
        try check(pictures.allSatisfy { bitmap($0)?.width == Int(52 * window.backingScaleFactor) },"可见图片未使用对应分辨率的位图")
        let playing = try await moves(pictures[0]), idle = try await moves(distant)
        try check(playing && !idle,"可见动图未播放，或屏外动图仍在播放")

        scroll.contentView.scroll(to:NSPoint(x:0,y:500))
        try check(distant.image != nil && pictures.allSatisfy { $0.image != nil },"滚动后出现空白")
        try await Task.sleep(for:.milliseconds(1100))
        let resumed = try await moves(distant), paused = try await moves(pictures[0])
        try check(resumed && !paused && pictures[0].image != nil,"滚入后未播放，或滚出后未停在最后一帧")
        scroll.contentView.scroll(to:NSPoint(x:0,y:1040))
        scroll.contentView.scroll(to:.zero)
        try check(pictures.allSatisfy { $0.image != nil },"滚回时出现空白")

        window.covered = true
        NotificationCenter.default.post(name:NSWindow.didChangeOcclusionStateNotification,object:window)
        try await Task.sleep(for:.milliseconds(100))
        let covered = try await moves(pictures[0])
        try check(!covered && pictures[0].image != nil,"窗口遮住后仍在播放或丢失画面")
        window.covered = false
        NotificationCenter.default.post(name:NSWindow.didChangeOcclusionStateNotification,object:window)
        let uncovered = try await moves(pictures[0])
        try check(uncovered,"窗口恢复后未继续播放")

        // Reopening a page uses the decoded image and still immediately.
        let again2 = NativeMediaView(raw:svg,model:model,path:"test.md")
        try check(again2.loaded != nil && again2.height(for:200) == 32,"重新打开页面时仍需载入")
        again2.frame = NSRect(x:10,y:200,width:52,height:26)
        document.addSubview(again2)
        again2.layoutSubtreeIfNeeded()
        try check(again2.subviews.compactMap { $0 as? NSImageView }.first?.image != nil,"重新打开页面时出现空白")

        print("SVG 帧复用、合成、提前绘制、滚动不留白、离屏暂停及重开即显测试通过")
    }
}
