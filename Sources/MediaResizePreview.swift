import AppKit

/// The grip is fixed at mouse-down, even when reflow moves an edge past the pointer.
struct MediaResizeGrip {
    let left: Bool
    let top: Bool? // nil is a proportional side grip or a column divider
    let rect: NSRect

    @MainActor var cursor: NSCursor {
        guard let top else { return .resizeLeftRight }
        if #available(macOS 15, *) {
            return .frameResize(position:top ? (left ? .topLeft : .topRight) : (left ? .bottomLeft : .bottomRight),
                                directions:.all)
        }
        return .crosshair
    }
}

/// All deltas refer to the same starting geometry. Only the proposed size
/// and weights are transient. The actual picture, caption and text stay together.
@MainActor final class MediaResizeDrag {
    weak var image: NativeMediaView?
    // TextKit keeps its original line fragments until release. Only their
    // drawing origin below this row changes, by the same delta as later blocks.
    var offset: CGFloat = 0
    var top: CGFloat = 0
    var bottom: CGFloat = 0
    let start: NSPoint
    let grip: MediaResizeGrip
    let original: NSSize
    let limit: CGFloat
    weak var leader: NativeNoteBlock?
    weak var neighbor: NativeMediaView?
    private let columns: ImageColumn.Resize?
    private(set) var size: NSSize?
    private(set) var weights: [Double]?
    private(set) var moved = false
    var timer: Timer?
    var lastLayout: TimeInterval = 0
    var location = NSPoint.zero
    let hint = MediaResizeHint()

    init(image: NativeMediaView, picture: NSSize, start: NSPoint, grip: MediaResizeGrip) {
        self.image = image
        self.start = start
        self.grip = grip
        original = picture
        limit = image.bounds.width
        if let reader = image.reader, let index = reader.blocks.firstIndex(where: { $0.view === image }) {
            let block = reader.blocks[index]
            leader = block.imageRow.map { reader.blocks[$0.lowerBound] } ?? block
            if let row = block.imageRow {
                let images = reader.blocks[row].map { $0.view as! NativeMediaView }
                if let resize = ImageColumn.Resize(images, index:index-row.lowerBound, left:grip.left) {
                    columns = resize
                    neighbor = images[resize.other]
                    return
                }
            }
        }
        columns = nil
    }

    /// Returns false for repeated mouse positions, including at the size limits.
    func update(_ point: NSPoint, image: NativeMediaView) -> Bool {
        let dx = point.x - start.x, dy = point.y - start.y
        guard moved || hypot(dx,dy) >= 2 else { return false }
        moved = true
        location = point
        let factor: CGFloat = image.column == nil && image.source.alignment == "center" ? 2 : 1
        let change = ((grip.left ? -dx : dx) * factor).rounded()
        let width: CGFloat
        if let columns {
            width = columns.width(changingBy:change)
        } else {
            width = min(limit,max(min(24,original.width),(original.width + change).rounded()))
        }
        let height: CGFloat
        if let top = grip.top {
            height = min(50000,max(min(16,original.height),(original.height + (top ? dy : -dy)).rounded()))
        } else {
            height = image.scaledHeight(for:width)
        }
        let next = NSSize(width:width,height:height)
        guard next != (size ?? original) else { return false }
        size = next
        weights = width == original.width ? nil : columns?.weights(for:width)
        return true
    }

    func commit(to image: NativeMediaView) {
        guard let size, size != original else { return }
        let source = image.source
        if let weights {
            guard let reader = image.reader, let row = reader.rowItems(for:image) else { return }
            let resized = grip.top == nil ? nil : (row.index,size)
            reader.applyRowEdit(ImageRowEdit.weights(in:reader.source,row:row.items,values:weights,resizing:resized))
        } else {
            let height = grip.top != nil || source.height != nil ? size.height : nil
            image.onChange?(source.withLayout(width:size.width,height:height,alignment:source.layoutAlignment))
        }
    }
}

/// When dragging the aligned corner, the page still keeps the original
/// alignment. Show both dimensions near the pointer regardless of the anchor.
final class MediaResizeHint: NSView {
    private var label = "" as NSString
    private let attributes: [NSAttributedString.Key:Any] = [
        .font:NSFont.monospacedDigitSystemFont(ofSize:11,weight:.medium), .foregroundColor:NSColor.white
    ]
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    func show(_ size:NSSize, at point:NSPoint, in text:NSView) {
        let visible = text.visibleRect
        guard visible.contains(point) else { isHidden = true; return }
        label = "\(Int(size.width.rounded())) × \(Int(size.height.rounded()))" as NSString
        let width = ceil(label.size(withAttributes:attributes).width)+16
        let x = point.x + width + 16 < visible.maxX ? point.x+14 : point.x-14-width
        let y = point.y > visible.minY+34 ? point.y-33 : point.y+14
        frame = NSRect(x:max(visible.minX,x.rounded()),y:y.rounded(),width:width,height:22)
        if superview == nil { text.addSubview(self,positioned:.above,relativeTo:nil) }
        isHidden = false
        needsDisplay = true
    }
    override func draw(_ dirtyRect:NSRect) {
        NSColor(calibratedWhite:0.12,alpha:0.88).setFill()
        NSBezierPath(roundedRect:bounds,xRadius:5,yRadius:5).fill()
        label.draw(at:NSPoint(x:8,y:4),withAttributes:attributes)
    }
}

final class MediaResizeHandles: NSView {
    var left = false
    var right = false
    var corners = false
    override func hitTest(_ point:NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect:NSRect) {
        guard bounds.width >= 12, bounds.height >= 8 else { return }
        func handle(_ rect:NSRect, _ radius:CGFloat) {
            let path = NSBezierPath(roundedRect:rect,xRadius:radius,yRadius:radius)
            NSColor.black.withAlphaComponent(0.55).setFill()
            path.fill()
            NSColor.white.withAlphaComponent(0.95).setStroke()
            path.stroke()
        }
        let h = min(34,bounds.height - (corners ? 24 : 6))
        if h >= 6 {
            for x in [left ? 3.0 : nil, right ? bounds.width - 8 : nil].compactMap({$0}) {
                handle(NSRect(x:x,y:bounds.midY-h/2,width:5,height:h),2.5)
            }
        }
        if corners {
            let side = min(8,floor(min(bounds.width,bounds.height)/2)-2)
            let inset: CGFloat = side < 8 ? 1 : 2
            for x in [inset,bounds.width-inset-side] {
                for y in [inset,bounds.height-inset-side] {
                    handle(NSRect(x:x,y:y,width:side,height:side),2)
                }
            }
        }
    }
}
