import AppKit

@main @MainActor struct NativeTableInteractionTests {
    static func main() throws {
        _ = NSApplication.shared
        let root = fm.temporaryDirectory.appendingPathComponent("Feynman-Grid-" + UUID().uuidString)
        defer { try? fm.removeItem(at:root) }
        let project = try Files.create(root,title:"表格交互",intent:"")
        let source = """
        | 项目 | 内容 |
        |---|---|
        | 成立与上市 | [原文](feynman:example) |
        | 规模（2025） | \(String(repeating:"内容较长，自动换行。",count:12)) |
        | 设施 | 其他文字 |
        """
        let body = "首段。\n\n" + source + "\n\n下一段。\n\n" + source
        let entry = Entry(kind:.entities,title:"列宽",body:body)
        try Data(entry.encoded().utf8).write(to:Files.child(project.url,entry.path))
        let model = Workspace(initialRoot:root)
        model.open(project,at:.entry(entry.id))
        let reader = NativeReaderView(model:model)
        let window = NSWindow(contentRect:NSRect(x:0,y:0,width:1024,height:650),
                              styleMask:.borderless,backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false
        window.contentView = reader
        defer { reader.detach(); window.close() }
        func layout() {
            reader.layoutSubtreeIfNeeded()
            reader.text.layoutManager?.ensureLayout(for:reader.text.textContainer!)
            reader.positionBlocks()
            reader.layoutSubtreeIfNeeded()
        }
        func open(_ editable: Bool) -> NativeTableView {
            reader.present(path:entry.path,body:body,editable:editable)
            layout()
            return reader.blocks[0].view as! NativeTableView
        }
        var table = open(true)
        let key = table.widthPreferenceKey!()!
        defer { UserDefaults.standard.removeObject(forKey:key) }
        let original = table.geometry
        precondition((85...110).contains(original.x[1]) && original.width <= 758)
        var canvas: NSView { table.subviews.compactMap { $0 as? NSScrollView }.first!.documentView! }
        func checkCenter() {
            let center = canvas.convert(NSPoint(x:table.geometry.width/2,y:0),to:reader.text).x
            precondition(abs(center-reader.text.bounds.midX) <= 1, "表格偏离正文中心")
        }
        // Mouse positions during a gesture are relative to the original
        // canvas. The grid itself moves beneath the pointer as it recenters.
        var originalX: CGFloat = 0
        func send(_ type:NSEvent.EventType, _ x:CGFloat, _ y:CGFloat, clicks:Int = 1) {
            var p = canvas.convert(NSPoint(x:x,y:y),to:nil)
            if type == .leftMouseDown { originalX = p.x - x }
            if type == .leftMouseDragged || type == .leftMouseUp { p.x = originalX+x }
            let event = NSEvent.mouseEvent(with:type,location:p,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
                windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:clicks,pressure:1)!
            switch type {
            case .mouseMoved:
                reader.text.mouseMoved(with:event)
                canvas.mouseMoved(with:event)
            case .leftMouseDown:
                precondition(reader.hitTest(canvas.convert(NSPoint(x:x,y:y),to:reader.superview)) === canvas)
                canvas.mouseDown(with:event)
            case .leftMouseDragged: canvas.mouseDragged(with:event)
            case .leftMouseUp: canvas.mouseUp(with:event)
            default: preconditionFailure()
            }
        }
        let middle = original.y[2]+12
        let edge = original.x[1]
        checkCenter()
        for y:CGFloat in [10,middle,original.height-5] {
            send(.mouseMoved,edge+6,y)
            precondition(table.hovered == .divider(0) && NSCursor.current == .resizeLeftRight)
        }
        let origin = canvas.convert(.zero as NSPoint,to:nil).x
        send(.leftMouseDown,edge+4,middle)
        send(.leftMouseDragged,edge-6,middle)
        precondition(table.geometry.x[1] == edge-20 && table.geometry.width == original.width-20)
        precondition(canvas.convert(.zero as NSPoint,to:nil).x == origin+10 && NSCursor.current == .resizeLeftRight)
        checkCenter()
        send(.leftMouseUp,edge-6,middle)
        precondition(table.hovered == .divider(0))
        let right = table.geometry.width
        send(.mouseMoved,right+2,middle)
        precondition(table.hovered == .divider(1))
        send(.leftMouseDown,right+2,middle)
        for movement: CGFloat in [-15,-70,-50] {
            send(.leftMouseDragged,right+2+movement,middle)
            checkCenter()
            let border = canvas.convert(NSPoint(x:table.geometry.width,y:middle),to:nil).x
            precondition(border == originalX+right+movement)
        }
        send(.leftMouseUp,right-48,middle)
        checkCenter()
        precondition(table.hovered == .divider(1))
        let manual = table.geometry.x
        precondition(manual == [0,edge-20,original.width-120])
        precondition(model.inlineNote == nil && reader.storage.string == body && !reader.edits.canUndo)
        reader.present(path:"other.md",body:"其他页面",editable:false)
        table = open(false)
        precondition(table.geometry.x == manual)
        checkCenter()
        precondition((reader.blocks[1].view as! NativeTableView).geometry.x == original.x)
        send(.leftMouseDown,manual[1],middle,clicks:2)
        send(.leftMouseUp,manual[1],middle)
        precondition(table.geometry.x == [0,edge,original.width-100])
        checkCenter()
        precondition(table.perform(command:"table.resetWidths"))
        precondition(table.geometry.x == original.x && UserDefaults.standard.object(forKey:key) == nil)
        checkCenter()
        table = open(true)
        var destination = ""
        table.onLink = { destination = $0 }
        let y = table.geometry.y[1]+14
        send(.mouseMoved,edge+27,y)
        precondition(NSCursor.current == .pointingHand &&
            table.hovered == .link(.init(row:1,column:1),NSRange(location:0,length:2)))
        send(.leftMouseDown,edge+27,y)
        send(.leftMouseUp,edge+27,y)
        precondition(destination == "feynman:example")
        send(.mouseMoved,edge+70,y)
        precondition(NSCursor.current == .iBeam && table.hovered == nil)
        // Horizontal scrolling changes canvas coordinates, never drag distance.
        let margin = (table.bounds.width-original.width)/2
        send(.leftMouseDown,original.width-2,middle)
        send(.leftMouseDragged,original.width+18,middle)
        checkCenter()
        precondition(table.geometry.width == original.width+40)
        send(.leftMouseDragged,original.width+340-margin,middle)
        send(.leftMouseUp,original.width+340-margin,middle)
        let scroller = canvas.enclosingScrollView!
        scroller.contentView.scroll(to:NSPoint(x:44,y:0))
        scroller.reflectScrolledClipView(scroller.contentView)
        precondition(canvas.visibleRect.minX == 44)
        send(.mouseMoved,edge-4,middle)
        precondition(table.hovered == .divider(0))
        send(.leftMouseDown,edge-4,middle)
        send(.leftMouseDragged,edge-16,middle)
        send(.leftMouseUp,edge-16,middle)
        precondition(table.geometry.x == [0,edge-12,original.width+330])
        precondition(table.perform(command:"table.resetWidths"))
        precondition(table.geometry.x == original.x && canvas.visibleRect.minX == 0)
        checkCenter()
        precondition(reader.storage.string == body && model.inlineNote == nil && !reader.edits.canUndo)
        print("通过列线全高命中、内外列线拖动实时居中、切页重开、同表头隔离、双击复位、横向滚动、链接手形及点击")
    }
}
