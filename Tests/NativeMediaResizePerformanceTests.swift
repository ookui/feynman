import AppKit
// Exercise expensive hidden SVG paragraphs without measuring async decode
// or the display compositor. No machine-dependent timing threshold.
@main @MainActor struct NativeMediaResizePerformanceTests {
    static func main() async throws {
        _ = NSApplication.shared
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at:root) }
        let project = try Files.create(root,title:"性能测试",intent:"")
        let model = Workspace(initialRoot:root)
        let rows = String(repeating:"<g/>\n",count:1000)
        let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" width="320" height="160">
        <rect width="320" height="160" fill="#5588aa"/>
        <circle cx="24" cy="24" r="6"><animate attributeName="r" values="6;10;6" dur="3s" repeatCount="indefinite"/></circle>
        \(rows)</svg>
        """
        let images = (0..<15).map { n in
            "<svg xmlns='http://www.w3.org/2000/svg' width='280' height='100'><title>图\(n)</title><circle cx='50' cy='50' r='40'/></svg>"
        }
        let paragraphs = (0..<500).map { "第\($0)段正文。**重点**与[链接](https://example.org)。" }
        let source = (["前文",svg]+paragraphs+images).joined(separator:"\n\n")
        let entry = Entry(kind:.concepts,title:"拖图",body:source)
        try Data(entry.encoded().utf8).write(to:project.url.appendingPathComponent(entry.path))
        model.open(project,at:.entry(entry.id))
        let window = NSWindow(contentRect:.init(x:0,y:0,width:820,height:740),styleMask:.borderless,backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false
        let reader = NativeReaderView(model:model)
        window.contentView = reader
        model.noteReader = reader
        defer { reader.detach(); window.close() }
        reader.present(path:entry.path,body:source,editable:true)
        try await Task.sleep(for:.milliseconds(400))
        reader.layoutSubtreeIfNeeded()
        reader.positionBlocks()
        reader.layoutSubtreeIfNeeded()
        let a = reader.blocks[0].view as! NativeMediaView
        let originalHeight = reader.blocks[0].height
        let p = a.convert(NSPoint(x:a.referenceRect.maxX-5,y:a.referenceRect.minY+5),to:nil)
        func event(_ t:NSEvent.EventType, _ dx:CGFloat) -> NSEvent {
            NSEvent.mouseEvent(with:t,location:NSPoint(x:p.x+dx,y:p.y+dx),modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1)!
        }
        a.mouseDown(with:event(.leftMouseDown,0))
        var samples = [Double]()
        for dx in 2...41 {
            try await Task.sleep(for:.milliseconds(10))
            let e = event(.leftMouseDragged,CGFloat(dx))
            let t = ProcessInfo.processInfo.systemUptime
            a.mouseDragged(with:e)
            reader.layoutSubtreeIfNeeded()
            samples.append((ProcessInfo.processInfo.systemUptime-t)*1000)
            precondition(a.referenceRect.size == NSSize(width:320+dx,height:160-dx))
            precondition(reader.blocks[0].height == originalHeight && reader.draft == nil)
        }
        samples.sort()
        print(String(format:"500 段、16 张 SVG，首图含 1000 行 XML。40 次拖动更新中位数 %.3f ms，P95 %.3f ms，最大 %.3f ms（不含屏幕合成）。",samples[20],samples[37],samples[39]))
        a.mouseUp(with:event(.leftMouseUp,0))
        precondition(reader.text.string == source && !reader.edits.canUndo && reader.resizingImage == nil)
        precondition(a.referenceRect.size == NSSize(width:320,height:160))
    }
}
