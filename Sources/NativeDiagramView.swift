import AppKit

/// Flow charts, message sequences and equation blocks draw directly into AppKit.
/// The horizontal scroller keeps captions legible in a narrow editor column.
@MainActor final class NativeDiagramView: NSView {
    var onEditSource: (() -> Void)?
    private let scroller = DiagramScroll()
    private let plot: DiagramPlot
    private var lastWidth: CGFloat = -1
    private var lastHeight: CGFloat = 0
    override var isFlipped: Bool { true }

    init(raw: String) {
        plot = DiagramPlot(raw: raw)
        super.init(frame:.zero)
        scroller.borderType = .noBorder
        scroller.drawsBackground = false
        scroller.hasHorizontalScroller = true
        scroller.autohidesScrollers = true
        scroller.hasVerticalScroller = false
        scroller.documentView = plot
        plot.edit = { [weak self] in self?.onEditSource?() }
        addSubview(scroller)
    }
    required init?(coder:NSCoder) { nil }

    func height(for width:CGFloat) -> CGFloat {
        let width = max(60,width.rounded(.down))
        if lastWidth != width {
            lastWidth = width
            let size = plot.arrange(width)
            plot.setFrameSize(size)
            plot.needsDisplay = true
            lastHeight = size.height + (size.width > width ? 16 : 0)
        }
        return lastHeight
    }
    override func layout() {
        super.layout()
        _ = height(for:bounds.width)
        scroller.frame = bounds
    }
}

private final class DiagramScroll: NSScrollView {
    override func scrollWheel(with event:NSEvent) {
        if abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) && !event.modifierFlags.contains(.shift) {
            nextResponder?.scrollWheel(with:event)
        } else { super.scrollWheel(with:event) }
    }
}

@MainActor private final class DiagramPlot: NSView {
    var edit: (() -> Void)?
    private let model: NativeDiagramModel?
    private let pie: NativeDiagramPie?
    private let raw: String
    private let math: Bool
    private let textColor = NSColor(srgbRed:0.15,green:0.22,blue:0.32,alpha:1)
    private let accent = NSColor(srgbRed:0.28,green:0.42,blue:0.56,alpha:1)
    private let panel = NSColor(srgbRed:0.91,green:0.95,blue:0.98,alpha:1)
    private let warm = NSColor(srgbRed:1,green:0.96,blue:0.85,alpha:1)
    private let paper = NSColor(srgbRed:0.96,green:0.96,blue:0.96,alpha:1)
    private enum Drawing {
        case shape(NSBezierPath,NSColor?,NSColor)
        case label(NSAttributedString,CGRect)
    }
    private var drawing = [Drawing]()
    override var isFlipped: Bool { true }

    init(raw: String) {
        self.raw = raw
        math = raw.trimmingCharacters(in:.whitespacesAndNewlines).hasPrefix("$$")
        model = math ? nil : NativeDiagramModel(raw)
        pie = math || model != nil ? nil : NativeDiagramPie(raw)
        super.init(frame:.zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(raw)
        toolTip = "双击编辑源码"
    }
    required init?(coder:NSCoder) { nil }
    override func mouseDown(with event:NSEvent) {
        if event.clickCount == 2 { edit?() }
    }
    override func menu(for event:NSEvent) -> NSMenu? {
        let menu = NSMenu()
        let copy = menu.addItem(withTitle:"复制源码",action:#selector(copySource),keyEquivalent:"")
        copy.target = self
        let change = menu.addItem(withTitle:"编辑源码",action:#selector(editSource),keyEquivalent:"")
        change.target = self
        return menu
    }
    @objc private func editSource() { edit?() }
    @objc private func copySource() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(raw,forType:.string)
    }

    private func text(_ value:String, size:CGFloat = 13, bold:Bool = false) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byWordWrapping
        let font = NSFont.systemFont(ofSize:size,weight:bold ? .semibold : .regular)
        return NSAttributedString(string:value,attributes:[.font:font,.foregroundColor:textColor,.paragraphStyle:paragraph])
    }

    private func measure(_ value:NSAttributedString,_ width:CGFloat) -> CGFloat {
        let box = value.boundingRect(with:CGSize(width:max(1,width),height:.greatestFiniteMagnitude),
                                     options:[.usesLineFragmentOrigin,.usesFontLeading])
        return ceil(box.height)+2
    }

    func arrange(_ width:CGFloat) -> CGSize {
        drawing.removeAll(keepingCapacity:true)
        if let pie { return pieChart(pie,width) }
        if let model { return model.sequence ? sequence(model,width) : flow(model,width) }
        let value: NSAttributedString
        if math {
            let font = NSFont(name:"TimesNewRomanPSMT",size:20) ?? .systemFont(ofSize:20)
            let equation = NSMutableAttributedString(attributedString:NativeMath.inline(raw,font:font))
            let style = NSMutableParagraphStyle()
            style.alignment = .center
            style.lineSpacing = 6
            equation.addAttributes([.paragraphStyle:style,.foregroundColor:textColor],range:NSRange(location:0,length:equation.length))
            value = equation
        } else {
            value = NSAttributedString(string:raw,attributes:[.font:NSFont.monospacedSystemFont(ofSize:12,weight:.regular),.foregroundColor:textColor])
        }
        let w = max(width,ceil(value.size().width)+26)
        let height = measure(value,w-20)
        drawing.append(.label(value,CGRect(x:10,y:10,width:w-20,height:height)))
        return CGSize(width:w,height:height+22)
    }

    private func pieChart(_ pie:NativeDiagramPie,_ width:CGFloat) -> CGSize {
        let w = max(260,width)
        var top: CGFloat = 10
        if !pie.title.isEmpty {
            let heading = text(pie.title,size:15,bold:true)
            let h = measure(heading,w-20)
            drawing.append(.label(heading,CGRect(x:10,y:top,width:w-20,height:h)))
            top += h+12
        }
        let stacked = w < 490
        let radius = min(138,w*(stacked ? 0.39 : 0.22))
        let center = CGPoint(x:stacked ? w/2 : w*0.27, y:top+radius)
        let left = stacked ? 12 : w*0.54
        let legendWidth = w-left-36
        var angle: CGFloat = -90
        var y = stacked ? top+2*radius+12 : top+4
        for (i,item) in pie.parts.enumerated() {
            let ratio = item.value / pie.total
            let end = angle + CGFloat(360*ratio)
            let hue = (0.58+CGFloat(i)*0.618).truncatingRemainder(dividingBy:1)
            let color = NSColor(calibratedHue:hue,saturation:0.55,brightness:0.78,alpha:1)
            if ratio > 0 {
                let path = NSBezierPath()
                path.move(to:center)
                path.appendArc(withCenter:center,radius:radius,startAngle:angle,endAngle:end,clockwise:false)
                path.close()
                drawing.append(.shape(path,color,paper))
            }
            let number = pie.showData ? String(format:" %.6g",item.value) : ""
            let legend = text(item.label+number+String(format:"   %.1f%%",100*ratio),size:13)
            let h = measure(legend,legendWidth)
            let swatch = NSBezierPath(roundedRect:CGRect(x:left,y:y+h/2-5,width:10,height:10),xRadius:2,yRadius:2)
            drawing.append(.shape(swatch,color,color))
            drawing.append(.label(legend,CGRect(x:left+16,y:y,width:legendWidth,height:h)))
            angle = end
            y += h+8
        }
        return CGSize(width:w,height:ceil(max(top+radius*2,y)+14))
    }

    private func box(_ rect:CGRect,shape:NativeDiagramModel.Shape,fill:NSColor) {
        let path: NSBezierPath
        switch shape {
        case .circle: path = NSBezierPath(ovalIn:rect)
        case .decision:
            path = NSBezierPath()
            path.move(to:CGPoint(x:rect.midX,y:rect.minY))
            path.line(to:CGPoint(x:rect.maxX,y:rect.midY))
            path.line(to:CGPoint(x:rect.midX,y:rect.maxY))
            path.line(to:CGPoint(x:rect.minX,y:rect.midY))
            path.close()
        default:
            let r: CGFloat = shape == .rounded ? min(16,rect.height/2) : 4
            path = NSBezierPath(roundedRect:rect,xRadius:r,yRadius:r)
        }
        path.lineWidth = 1.15
        drawing.append(.shape(path,fill,accent))
    }

    private func drawNode(_ node: NativeDiagramModel.Node, label:NSAttributedString, rect:CGRect) {
        let decision = node.shape == .decision
        let w = decision ? rect.width*0.57 : rect.width-20
        let h = measure(label,w)
        if node.shape == .actor {
            let x = rect.midX, y = rect.minY + 2
            let path = NSBezierPath(ovalIn:CGRect(x:x-5,y:y,width:10,height:10))
            path.move(to:CGPoint(x:x,y:y+10)); path.line(to:CGPoint(x:x,y:y+23))
            path.move(to:CGPoint(x:x-10,y:y+15)); path.line(to:CGPoint(x:x+10,y:y+15))
            path.move(to:CGPoint(x:x-7,y:y+30)); path.line(to:CGPoint(x:x,y:y+23)); path.line(to:CGPoint(x:x+7,y:y+30))
            drawing.append(.shape(path,nil,accent))
            drawing.append(.label(label,CGRect(x:x-w/2,y:y+32,width:w,height:h)))
        } else {
            box(rect,shape:node.shape,fill:decision ? warm : panel)
            drawing.append(.label(label,CGRect(x:rect.midX-w/2,y:rect.midY-h/2,width:w,height:h)))
        }
    }

    private func line(_ points:[CGPoint],dashed:Bool=false,bold:Bool=false,arrow:Bool=false,back:Bool=false) {
        guard points.count >= 2 else { return }
        let path = NSBezierPath()
        path.lineWidth = bold ? 2.6 : 1.2
        if dashed { path.setLineDash([5,4],count:2,phase:0) }
        path.move(to:points[0])
        for p in points.dropFirst() { path.line(to:p) }
        drawing.append(.shape(path,nil,accent))
        func head(_ a:CGPoint,_ b:CGPoint) {
            let t = atan2(b.y-a.y,b.x-a.x)
            let tip = NSBezierPath()
            tip.move(to:b)
            for d in [-0.42,0.42] as [CGFloat] { tip.line(to:CGPoint(x:b.x-8*cos(t+d),y:b.y-8*sin(t+d))) }
            tip.close()
            drawing.append(.shape(tip,accent,accent))
        }
        if arrow { head(points[points.count-2],points[points.count-1]) }
        if back { head(points[1],points[0]) }
    }

    private func title(_ model:NativeDiagramModel,_ w:CGFloat) -> CGFloat {
        guard !model.heading.isEmpty else { return 12 }
        let value = text(model.heading,size:14,bold:true)
        let h = measure(value,w-20)
        drawing.append(.label(value,CGRect(x:10,y:10,width:w-20,height:h)))
        return h+24
    }

    private func flow(_ model: NativeDiagramModel,_ width: CGFloat) -> CGSize {
        let layers = model.ranks(), across = model.horizontal
        let count = across ? layers.count : (layers.map(\.count).max() ?? 1)
        let maxLabel = model.links.map { text($0.text,size:11).size().width }.max() ?? 0
        let gap: CGFloat = across ? min(145,max(46,ceil(maxLabel)+24)) : 22
        let available = (width-36-gap*CGFloat(count-1))/CGFloat(count)
        let cell = min(170,max(106,available))
        let span = CGFloat(count)*cell+CGFloat(count-1)*gap
        let w = max(width,span+36)
        let top = title(model,w)
        let labels = model.nodes.map { text(($0.group.map { $0+"\n" } ?? "")+$0.title,bold:true) }
        var nodeHeight: CGFloat = 42
        for (i,node) in model.nodes.enumerated() {
            let diamond = node.shape == .decision
            let h = measure(labels[i],diamond ? cell*0.57 : cell-20)
            nodeHeight = max(nodeHeight,diamond ? h*2.3+12 : h+20)
        }
        let rowGap: CGFloat = across ? 24 : (maxLabel > 0 ? 58 : 36)
        let rows = across ? (layers.map(\.count).max() ?? 1) : layers.count
        let spanY = CGFloat(rows)*nodeHeight+CGFloat(rows-1)*rowGap
        var boxes = [CGRect](repeating:.zero,count:model.nodes.count)
        for (level,ids) in layers.enumerated() {
            let spare = CGFloat((across ? rows : count)-ids.count)/2
            for (slot,i) in ids.enumerated() {
                let x = (w-span)/2+(CGFloat(across ? level : slot)+(across ? 0 : spare))*(cell+gap)
                let y = top+(CGFloat(across ? slot : level)+(across ? spare : 0))*(nodeHeight+rowGap)
                boxes[i] = CGRect(x:x,y:y,width:cell,height:nodeHeight)
            }
        }
        var captions = [Drawing]()
        for link in model.links {
            let a = boxes[link.from], b = boxes[link.to]
            let path: [CGPoint]
            if link.from == link.to {
                path = [CGPoint(x:a.maxX-10,y:a.midY),CGPoint(x:a.maxX+12,y:a.midY),
                        CGPoint(x:a.maxX+12,y:a.maxY+10),CGPoint(x:a.midX,y:a.maxY+10),CGPoint(x:a.midX,y:a.maxY)]
            } else if across && a.midX != b.midX || a.midY == b.midY {
                let start = CGPoint(x:a.midX < b.midX ? a.maxX : a.minX,y:a.midY)
                let end = CGPoint(x:a.midX < b.midX ? b.minX : b.maxX,y:b.midY)
                let mid = (start.x+end.x)/2
                path = [start,CGPoint(x:mid,y:start.y),CGPoint(x:mid,y:end.y),end]
            } else {
                let start = CGPoint(x:a.midX,y:a.midY < b.midY ? a.maxY : a.minY)
                let end = CGPoint(x:b.midX,y:a.midY < b.midY ? b.minY : b.maxY)
                let mid = (start.y+end.y)/2
                path = [start,CGPoint(x:start.x,y:mid),CGPoint(x:end.x,y:mid),end]
            }
            line(path,dashed:link.dashed,bold:link.bold,arrow:link.arrow,back:link.back)
            if !link.text.isEmpty {
                let value = text(link.text,size:11)
                let labelWidth = min(across ? gap-16 : cell,ceil(value.size().width)+4)
                let h = measure(value,labelWidth)
                let rect = CGRect(x:(path[1].x+path[2].x-labelWidth)/2,y:(path[1].y+path[2].y-h)/2,width:labelWidth,height:h)
                captions.append(.shape(NSBezierPath(rect:rect),paper,paper))
                captions.append(.label(value,rect))
            }
        }
        drawing.append(contentsOf:captions)
        for (i,node) in model.nodes.enumerated() { drawNode(node,label:labels[i],rect:boxes[i]) }
        return CGSize(width:w,height:ceil(top+spanY+18))
    }

    private func sequence(_ model:NativeDiagramModel,_ width:CGFloat) -> CGSize {
        let count = CGFloat(model.nodes.count)
        let cell = max(136,min(205,(width-20)/count))
        let w = max(width,count*cell+20)
        let top = title(model,w)
        let labels = model.nodes.map { text($0.title,bold:true) }
        let hasActor = model.nodes.contains { $0.shape == .actor }
        let head = (labels.map { measure($0,cell-36) }.max() ?? 16)+(hasActor ? 42 : 20)
        func x(_ i:Int) -> CGFloat { w/2 + (CGFloat(i)+0.5-count/2)*cell }
        let underlay = drawing.count
        var y = top+head+16
        for item in model.links {
            let a = x(item.from), b = item.to < 0 ? x(model.nodes.count-1) : x(item.to)
            let mid = (a+b)/2
            let value = text(item.text,size:12)
            let labelWidth = abs(b-a) + (item.note ? cell-34 : a == b ? cell-20 : -12)
            let h = measure(value,labelWidth)
            if item.note {
                box(CGRect(x:mid-labelWidth/2-6,y:y,width:labelWidth+12,height:h+12),shape:.box,fill:warm)
                drawing.append(.label(value,CGRect(x:mid-labelWidth/2,y:y+6,width:labelWidth,height:h)))
                y += h+24
            } else {
                let rect = CGRect(x:mid-labelWidth/2,y:y,width:labelWidth,height:h)
                drawing.append(.shape(NSBezierPath(rect:rect),paper,paper))
                drawing.append(.label(value,rect))
                y += h+4
                if a == b {
                    line([CGPoint(x:a,y:y),CGPoint(x:a+34,y:y),CGPoint(x:a+34,y:y+18),CGPoint(x:a,y:y+18)],
                         dashed:item.dashed,arrow:true)
                    y += 18
                } else {
                    line([CGPoint(x:a,y:y),CGPoint(x:b,y:y)],dashed:item.dashed,arrow:true,back:item.back)
                }
                y += 18
            }
        }
        for (i,node) in model.nodes.enumerated() {
            let rect = CGRect(x:x(i)-cell/2+8,y:top,width:cell-16,height:head)
            let guide = NSBezierPath()
            guide.move(to:CGPoint(x:x(i),y:rect.maxY)); guide.line(to:CGPoint(x:x(i),y:y))
            guide.setLineDash([4,4],count:2,phase:0)
            drawing.insert(.shape(guide,nil,accent.withAlphaComponent(0.55)),at:underlay)
            drawNode(node,label:labels[i],rect:rect)
            if model.links.count > 4 { drawNode(node,label:labels[i],rect:CGRect(x:rect.minX,y:y,width:rect.width,height:head)) }
        }
        return CGSize(width:w,height:ceil(y+(model.links.count > 4 ? head : 0)+10))
    }

    override func draw(_ dirtyRect:NSRect) {
        paper.setFill()
        dirtyRect.fill()
        for command in drawing {
            switch command {
            case .shape(let path,let fill,let stroke):
                if let fill { fill.setFill(); path.fill() }
                stroke.setStroke(); path.stroke()
            case .label(let value,let rect):
                value.draw(with:rect,options:[.usesLineFragmentOrigin,.usesFontLeading])
            }
        }
    }
}
