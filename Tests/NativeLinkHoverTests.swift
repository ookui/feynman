import AppKit

@main @MainActor struct NativeLinkHoverTests {
    static func main() throws {
        _ = NSApplication.shared
        let root = fm.temporaryDirectory.appendingPathComponent("Feynman-LinkHover-" + UUID().uuidString)
        defer { try? fm.removeItem(at:root) }
        let project = try Files.create(root, title:"悬停", intent:"")
        let target = Entry(kind:.concepts, title:"链接目标", body:"目标页")
        try Data(target.encoded().utf8).write(to:Files.child(project.url, target.path))
        let body = """
        正文😀 [查看原文](feynman:\(target.id))，以及 https://example.org 。

        > 引文内容和普通文字。
        """
        let note = Entry(kind:.entities, title:"悬停", body:body)
        try Data(note.encoded().utf8).write(to:Files.child(project.url, note.path))
        let model = Workspace(initialRoot:root)
        model.open(project, at:.entry(note.id))
        let reader = NativeReaderView(model:model)
        let window = NSWindow(contentRect:NSRect(x:0,y:0,width:640,height:400),
                              styleMask:[.borderless],backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false
        window.contentView = reader
        defer { reader.detach(); window.close() }
        reader.present(path:note.path, body:body, editable:true, extract:true)
        let text = reader.text, layout = text.layoutManager!
        reader.layoutSubtreeIfNeeded()
        layout.ensureLayout(for:text.textContainer!)
        func span(_ string:String) -> NSRange { (body as NSString).range(of:string) }
        func point(_ string:String) -> NSPoint {
            let index = NSMaxRange(span(string)) - 1
            let glyph = layout.glyphIndexForCharacter(at:index)
            let rect = layout.boundingRect(forGlyphRange:NSRange(location:glyph,length:1), in:text.textContainer!)
            return NSPoint(x:rect.maxX - 1 + text.textContainerOrigin.x, y:rect.midY + text.textContainerOrigin.y)
        }
        func event(_ point:NSPoint, _ type:NSEvent.EventType = .mouseMoved) -> NSEvent {
            NSEvent.mouseEvent(with:type, location:text.convert(point,to:nil), modifierFlags:[],
                timestamp:ProcessInfo.processInfo.systemUptime, windowNumber:window.windowNumber,
                context:nil, eventNumber:1, clickCount:1, pressure:1)!
        }
        func color(_ string:String) -> NSColor? {
            layout.temporaryAttributes(atCharacterIndex:span(string).location, effectiveRange:nil)[.backgroundColor] as? NSColor
        }
        let hover = NativeLinkHover.attributes[.backgroundColor] as! NSColor
        let link = point("查看原文")
        let blank = NSPoint(x:text.bounds.maxX - 20, y:link.y)
        let passage = span("引文内容")
        let anchor = reader.extractionAnchor(for:passage)!
        reader.marks = [Mark(id:target.id,kind:"concepts",title:target.title,anchor:anchor)]
        reader.refreshPassages()
        let normal = color("引文内容")
        reader.showSearch(SearchOccurrence(path:note.path,start:span("原文").location,length:2,page:nil,
                                           before:"",match:"原文",after:""))
        let search = color("原文")
        precondition(normal != nil && search != nil)
        text.mouseMoved(with:event(link))
        precondition(NSCursor.current == .pointingHand && color("查看") == hover && color("原文") == hover)
        text.mouseMoved(with:event(blank))
        precondition(NSCursor.current == .iBeam && color("查看") == nil && color("原文") == search)
        text.mouseMoved(with:event(point("https://example.org")))
        precondition(NSCursor.current == .pointingHand && color("https") == hover)
        text.mouseMoved(with:event(point("引文内容")))
        precondition(NSCursor.current == .pointingHand && color("引文内容") == hover && color("https") == nil)
        text.mouseMoved(with:event(point("普通文字")))
        precondition(NSCursor.current == .iBeam && color("引文内容") == normal)
        text.mouseMoved(with:event(link))
        let child = NSView(frame:NSRect(x:link.x-4,y:link.y-4,width:8,height:8))
        text.addSubview(child)
        NSCursor.resizeLeftRight.set()
        text.mouseMoved(with:event(link))
        precondition(NSCursor.current == .resizeLeftRight && color("查看") == nil)
        child.removeFromSuperview()
        text.mouseMoved(with:event(link))
        reader.setActiveLine(reader.line(at:span("查看原文").location))
        layout.ensureLayout(for:text.textContainer!)
        text.mouseMoved(with:event(point("查看原文")))
        precondition(NSCursor.current == .iBeam && color("查看") == nil)
        reader.setActiveLine(nil)
        reader.present(path:note.path, body:body, editable:false, extract:true)
        layout.ensureLayout(for:text.textContainer!)
        text.mouseMoved(with:event(link))
        precondition(NSCursor.current == .pointingHand && color("查看") == hover)
        precondition(reader.storage.string == body && model.inlineNote == nil && !reader.edits.canUndo)
        text.mouseDown(with:event(link, .leftMouseDown))
        precondition(model.place == .entry(target.id) && color("查看") == nil)
        print("通过正文链接与引文手形、末字点击、悬停高亮、表格子视图光标保护和搜索颜色恢复")
    }
}
