import AppKit

@MainActor final class NativeGraphCanvas: NSView {
    var onOpen: ((String) -> Void)?
    var onZoom: ((Int) -> Void)?
    private var nodes = [ProjectGraphData.Node]()
    private var colors = [CGColor]()
    private var graph = NativeGraphIndex(count: 0, edges: [])
    private var engine: NativeGraphLayout?
    private var animation: Task<Void, Never>?
    private var pendingMove: (Int, CGPoint)?
    private var paused = false
    private var settling = false
    private(set) var points = [CGPoint]()
    private(set) var camera = NativeGraphCamera()
    private var hovered: Int?
    private var selected: Int?
    private var focus: Int? { drag?.node ?? hovered ?? selected }
    private var drag: Drag?
    private var tracking: NSTrackingArea?
    private var labels: [Label]?
    private var labelFocus: Int?
    private var labelScale: CGFloat = 0
    private let accent = NSColor(srgbRed: 0.314, green: 0.443, blue: 0.573, alpha: 1)
    private let edge = NSColor(srgbRed: 0.522, green: 0.557, blue: 0.596, alpha: 1)
    private let ink = NSColor(srgbRed: 0.255, green: 0.275, blue: 0.302, alpha: 1)
    private struct Drag {
        let start: CGPoint
        let center: CGPoint
        let node: Int?
        let origin: CGPoint
        var lastY: CGFloat
        var moved = false
    }
    private struct Label {
        let id: Int
        let text: NSString
        let offset: CGPoint
        let size: CGSize
    }
    private struct Tile: Hashable {
        let x: Int, y: Int
    }
    private var hitCells = [Tile:[Int]]()
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    func update(nodes: [ProjectGraphData.Node], edges: [[Int]]) {
        let path = selected.map { self.nodes[$0].path }
        animation?.cancel()
        animation = nil
        drag = nil
        hovered = nil
        pendingMove = nil
        self.nodes = nodes
        colors = nodes.map {
            guard let rgb = UInt32($0.color.dropFirst(), radix: 16) else { return accent.cgColor }
            return NSColor(srgbRed: CGFloat(rgb >> 16)/255, green: CGFloat((rgb >> 8) & 255)/255,
                           blue: CGFloat(rgb & 255)/255, alpha: 1).cgColor
        }
        graph = NativeGraphIndex(count: nodes.count, edges: edges)
        selected = nodes.firstIndex { $0.path == path }
        points.removeAll()
        labels = nil
        hitCells.removeAll()
        engine = nodes.isEmpty ? nil : NativeGraphLayout(graph)
        settling = !nodes.isEmpty
        needsDisplay = true
        animate()
    }

    func pause() {
        animation?.cancel()
        animation = nil
        drag = nil
        hovered = nil
        paused = true
    }

    func resume() {
        paused = false
        if settling { animate() }
        needsDisplay = true
    }

    private func animate() {
        guard !paused, animation == nil, let engine else { return }
        settling = true
        animation = Task { [weak self] in
            while let self, !Task.isCancelled {
                let move = self.pendingMove
                let pin = self.drag?.moved == true ? self.drag?.node : nil
                self.pendingMove = nil
                let frame = await engine.advance(move: move, pin: pin)
                guard !Task.isCancelled, self.engine === engine else { return }
                let first = self.points.isEmpty
                self.points = frame.points
                // Keep a drag immediately responsive even while a solver step is in flight.
                if let (i, p) = self.pendingMove { self.points[i] = p }
                let finished = !frame.running && self.pendingMove == nil
                if finished { self.labels = nil }
                if self.camera.fitting && (first || finished) { self.fit() }
                self.needsDisplay = true
                if finished {
                    self.settling = false
                    self.animation = nil
                    return
                }
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if camera.fitting { fit() }
        needsDisplay = true
    }

    func fit() {
        camera.fit(points, radii: graph.radius, size: bounds.size)
        labels = nil
        cameraChanged()
    }

    func zoom(by factor: CGFloat, at anchor: CGPoint? = nil) {
        guard !points.isEmpty else { return }
        camera.zoom(factor: factor, at: anchor ?? CGPoint(x:bounds.midX,y:bounds.midY), size:bounds.size)
        cameraChanged()
    }

    private func cameraChanged() {
        hovered = nil
        hitCells.removeAll(keepingCapacity: true)
        onZoom?(Int((100*camera.scale/camera.fitScale).rounded()))
        needsDisplay = true
    }

    private func radius(_ id: Int) -> CGFloat { graph.radius[id]*min(1.8,max(0.45,camera.scale)) }
    private func screen(_ id: Int) -> CGPoint { camera.project(points[id], size:bounds.size) }

    // Plan captions in world coordinates so panning never changes which titles win.
    private func planLabels(font: NSFont, limit: Int, focus: Int?, neighbors: Set<Int>) -> [Label] {
        var used = Set<Tile>(), result = [Label]()
        let scale = camera.scale
        func reserve(_ id: Int) {
            let node = nodes[id], p = points[id]
            let prefix = node.title.prefix(limit)
            let value = (prefix.endIndex == node.title.endIndex ? node.title : String(prefix)+"…") as NSString
            let size = value.size(withAttributes: [.font:font])
            let half = size.width/2, gap = radius(id)+4
            var options = [CGPoint(x: -half, y: gap), CGPoint(x: -half, y: -size.height-gap)]
            if graph.components[graph.componentOf[id]].count <= 3 {
                if abs(p.x) > abs(p.y) {
                    options.insert(CGPoint(x:p.x < 0 ? -size.width-gap-3 : gap+3, y:-size.height/2),at:0)
                } else if p.y < 0 { options.reverse() }
            }
            for delta in options {
                let x = p.x*scale+delta.x, y = p.y*scale+delta.y
                var free = true, keys = [Tile]()
                outer: for col in Int(floor((x-3)/14))...Int(floor((x+size.width+3)/14)) {
                    for row in Int(floor((y-1)/12))...Int(floor((y+size.height+1)/12)) {
                        let key = Tile(x: col,y: row)
                        if used.contains(key) { free = false; break outer }
                        keys.append(key)
                    }
                }
                if free {
                    used.formUnion(keys)
                    result.append(Label(id:id, text:value, offset:delta, size:size))
                    return
                }
            }
        }
        if let focus {
            reserve(focus)
            for i in graph.neighbors[focus] { reserve(i) }
        }
        for i in graph.order where i != focus && !neighbors.contains(i) { reserve(i) }
        return result
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        if nodes.isEmpty {
            let note = "没有可显示的节点" as NSString
            let style: [NSAttributedString.Key:Any] = [.font:NSFont.systemFont(ofSize:13),.foregroundColor:ink]
            let size = note.size(withAttributes:style)
            note.draw(at: CGPoint(x:bounds.midX-size.width/2,y:bounds.midY-size.height/2), withAttributes:style)
            return
        }
        guard points.count == nodes.count, !bounds.isEmpty else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.clip(to: bounds)
        let focus = self.focus
        let neighbors = Set(focus.map { graph.neighbors[$0] } ?? [])
        func related(_ i: Int) -> Bool { focus == nil || focus == i || neighbors.contains(i) }
        let projected = points.map { camera.project($0, size: bounds.size) }
        let plain = CGMutablePath(), emphasis = CGMutablePath()
        for (i,j) in graph.edges {
            let a = projected[i], b = projected[j]
            if max(a.x,b.x) < -25 || min(a.x,b.x) > bounds.width+25 ||
                max(a.y,b.y) < -25 || min(a.y,b.y) > bounds.height+25 { continue }
            let active = i == focus || j == focus
            let path = active ? emphasis : plain
            path.move(to: a); path.addLine(to: b)
            if active {
                let len = hypot(b.x-a.x,b.y-a.y)
                if len <= radius(i)+radius(j)+10 { continue }
                let ux = (b.x-a.x)/len, uy = (b.y-a.y)/len
                let x = b.x-ux*(radius(j)+2), y = b.y-uy*(radius(j)+2)
                path.move(to: CGPoint(x:x-6*ux+3*uy, y:y-6*uy-3*ux))
                path.addLine(to: CGPoint(x:x,y:y))
                path.addLine(to: CGPoint(x:x-6*ux-3*uy, y:y-6*uy+3*ux))
            }
        }
        ctx.setLineWidth(1)
        ctx.setStrokeColor(edge.withAlphaComponent(focus == nil ? 0.49 : 0.11).cgColor)
        ctx.addPath(plain); ctx.strokePath()
        ctx.setLineWidth(1.65)
        ctx.setStrokeColor(accent.withAlphaComponent(0.92).cgColor)
        ctx.addPath(emphasis); ctx.strokePath()
        hitCells.removeAll(keepingCapacity:true)
        for (i,p) in projected.enumerated() {
            let r = radius(i)
            let box = CGRect(x:p.x-r, y:p.y-r, width:2*r, height:2*r)
            guard bounds.intersects(box) else { continue }
            let tile = Tile(x:Int(floor(p.x/32)), y:Int(floor(p.y/32)))
            hitCells[tile,default:[]].append(i)
            ctx.setAlpha(related(i) ? 1 : 0.17)
            ctx.setFillColor(colors[i])
            if nodes[i].group == "Projects" {
                ctx.addPath(CGPath(roundedRect:box, cornerWidth:r*0.32, cornerHeight:r*0.32, transform:nil))
                ctx.fillPath()
            } else { ctx.fillEllipse(in:box) }
            if i == focus || i == hovered { ctx.strokeEllipse(in:box.insetBy(dx:-3.5,dy:-3.5)) }
        }
        let steps = log2(camera.scale/camera.fitScale)
        let size = min(22,max(8,10+2*log2(1+camera.fitScale)+2*steps))
        let font = NSFont.systemFont(ofSize:size,weight:.medium)
        if labels == nil || labelScale != camera.scale || labelFocus != focus {
            let limit = max(2,Int((6+5*camera.fitScale+7*steps).rounded()))
            labels = planLabels(font:font, limit:limit, focus:focus, neighbors:neighbors)
            labelScale = camera.scale
            labelFocus = focus
        }
        let style: [NSAttributedString.Key:Any] = [.font:font, .foregroundColor:ink]
        for label in labels ?? [] {
            let p = projected[label.id]
            let origin = CGPoint(x:p.x+label.offset.x, y:p.y+label.offset.y)
            guard bounds.intersects(CGRect(origin:origin,size:label.size)) else { continue }
            ctx.setAlpha(related(label.id) ? 1 : 0.20)
            label.text.draw(at:origin, withAttributes:style)
        }
        ctx.setAlpha(1)
        if let hovered { drawTip(nodes[hovered], at:projected[hovered]) }
    }

    private func drawTip(_ node: ProjectGraphData.Node, at p: CGPoint) {
        let title = node.title as NSString, detail = (node.group ?? node.path) as NSString
        let top: [NSAttributedString.Key:Any] = [.font:NSFont.boldSystemFont(ofSize:13),.foregroundColor:ink]
        let bottom: [NSAttributedString.Key:Any] = [.font:NSFont.systemFont(ofSize:11),.foregroundColor:ink]
        let width = min(max(1,bounds.width-20),max(title.size(withAttributes:top).width,detail.size(withAttributes:bottom).width))
        let options: NSString.DrawingOptions = [.usesLineFragmentOrigin,.usesFontLeading]
        let constraint = CGSize(width:width,height:.greatestFiniteMagnitude)
        let h1 = ceil(title.boundingRect(with:constraint,options:options,attributes:top).height)
        let h2 = ceil(detail.boundingRect(with:constraint,options:options,attributes:bottom).height)
        let x = max(4,min(p.x+12,bounds.width-width-16)), y = max(4,min(p.y+12,bounds.height-h1-h2-18))
        NSColor.white.withAlphaComponent(0.97).setFill()
        NSBezierPath(roundedRect:NSRect(x:x,y:y,width:width+12,height:h1+h2+14), xRadius:4,yRadius:4).fill()
        title.draw(with:NSRect(x:x+6,y:y+6,width:width,height:h1), options:options, attributes:top)
        detail.draw(with:NSRect(x:x+6,y:y+8+h1,width:width,height:h2), options:options, attributes:bottom)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect:.zero, options:[.inVisibleRect,.activeInKeyWindow,.mouseEnteredAndExited,.mouseMoved,.cursorUpdate], owner:self, userInfo:nil)
        addTrackingArea(area)
        tracking = area
    }

    private func location(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow,from:nil) }

    func hit(_ p: CGPoint) -> Int? {
        var best: Int?, nearest = CGFloat.infinity
        let x = Int(floor(p.x/32)), y = Int(floor(p.y/32))
        func check(_ i: Int) {
            let q = screen(i), distance = hypot(q.x-p.x,q.y-p.y)
            if distance <= max(5,radius(i)+2) && distance < nearest { best = i; nearest = distance }
        }
        if hitCells.isEmpty {
            for i in points.indices { check(i) }
        } else {
            for col in (x-1)...(x+1) {
                for row in (y-1)...(y+1) {
                    for i in hitCells[Tile(x:col,y:row)] ?? [] { check(i) }
                }
            }
        }
        return best
    }

    override func cursorUpdate(with event: NSEvent) {
        if drag?.moved == true { NSCursor.closedHand.set() }
        else if hovered != nil { NSCursor.pointingHand.set() }
        else { NSCursor.openHand.set() }
    }

    override func mouseMoved(with event: NSEvent) {
        let id = hit(location(event))
        if hovered != id { hovered = id; cursorUpdate(with:event); needsDisplay = true }
    }
    override func mouseEntered(with event: NSEvent) { mouseMoved(with:event) }
    override func mouseExited(with event: NSEvent) { hovered = nil; needsDisplay = true }

    override func mouseDown(with event: NSEvent) {
        let p = location(event), node = hit(p)
        drag = Drag(start:p, center:camera.center, node:node, origin:node.map { points[$0] } ?? .zero, lastY:p.y)
    }
    override func mouseDragged(with event: NSEvent) {
        guard var drag else { return }
        let p = location(event), dx = p.x-drag.start.x, dy = p.y-drag.start.y
        guard drag.moved || hypot(dx,dy) > 3 else { return }
        drag.moved = true
        self.drag = drag
        camera.fitting = false
        hovered = nil
        NSCursor.closedHand.set()
        if let i = drag.node {
            let point = CGPoint(x:drag.origin.x+dx/camera.scale,y:drag.origin.y+dy/camera.scale)
            points[i] = point
            pendingMove = (i,point)
            animate()
        } else {
            camera.center = CGPoint(x:drag.center.x-dx/camera.scale,y:drag.center.y-dy/camera.scale)
        }
        hitCells.removeAll(keepingCapacity:true)
        needsDisplay = true
    }
    override func mouseUp(with event: NSEvent) {
        guard let drag else { return }
        self.drag = nil
        hovered = nil
        if !drag.moved { selected = hit(location(event)) }
        cursorUpdate(with:event)
        needsDisplay = true
        if !drag.moved, event.clickCount == 2, let selected { onOpen?(nodes[selected].path) }
    }
    override func rightMouseDown(with event: NSEvent) {
        let p = location(event)
        drag = Drag(start:p, center:camera.center, node:nil, origin:.zero, lastY:p.y)
    }
    override func rightMouseDragged(with event: NSEvent) {
        guard let drag else { return }
        let y = location(event).y
        zoom(by:exp((drag.lastY-y)*0.009), at:drag.start)
        self.drag?.lastY = y
    }
    override func rightMouseUp(with event: NSEvent) { drag = nil }
    override func scrollWheel(with event: NSEvent) {
        let dy = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : 16)
        zoom(by:exp(min(240,max(-240,dy))*0.003), at:location(event))
    }
    override func magnify(with event: NSEvent) {
        zoom(by:max(0.1,1+event.magnification), at:location(event))
    }
}
