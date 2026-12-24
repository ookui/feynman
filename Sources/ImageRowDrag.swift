import AppKit

/// Track in window coordinates as the document scrolls. TextKit, the undo
/// stack and original image views are untouched until a valid mouse-up.
@MainActor final class ImageRowDrag {
    private weak var reader: NativeReaderView?
    private weak var image: NativeMediaView?
    private let start: NSPoint
    private let leftEdge: Bool?
    private var moving = false
    private var monitor: Any?
    private var scrollTimer: Timer?
    private var thumbnail: NSImageView?
    private var guide: NSView?
    private var location: NSPoint

    init(reader: NativeReaderView, image: NativeMediaView, event: NSEvent, edge: Bool?) {
        self.reader = reader
        self.image = image
        start = event.locationInWindow
        location = start
        leftEdge = edge
        monitor = NSEvent.addLocalMonitorForEvents(matching:.keyDown) { [weak image] key in
            guard let image, key.window === image.window, key.keyCode == 53 else { return key }
            image.cancelImageDrag()
            return nil
        }
    }

    func update(_ event: NSEvent, thumbnail snapshot: NSImage?) {
        guard let reader, let image, image.isEditable, image.superview === reader.text else { return }
        location = event.locationInWindow
        if !moving {
            guard hypot(location.x - start.x,location.y - start.y) >= (leftEdge == nil ? 4 : 2) else { return }
            moving = true
            reader.dismissExtraction()
            if leftEdge == nil {
                if let snapshot {
                    let preview = NSImageView()
                    preview.image = snapshot
                    preview.imageScaling = .scaleProportionallyUpOrDown
                    preview.alphaValue = 0.85
                    let size = snapshot.size
                    let scale = min(1,96/max(1,size.width),72/max(1,size.height))
                    preview.setFrameSize(.init(width:size.width*scale,height:size.height*scale))
                    reader.text.addSubview(preview, positioned:.above,relativeTo:nil)
                    thumbnail = preview
                }
                image.alphaValue = 0.5
                scrollTimer = Timer(timeInterval:1/30,repeats:true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.scroll() }
                }
                RunLoop.main.add(scrollTimer!,forMode:.common)
            }
            let line = NSView()
            line.wantsLayer = true
            line.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
            line.layer?.cornerRadius = 1.5
            reader.text.addSubview(line,positioned:.above,relativeTo:nil)
            guide = line
        }
        preview()
    }

    private func scroll() {
        guard let reader, let image, image.superview === reader.text else { end(); return }
        let rect = reader.documentVisibleRect
        let point = reader.text.convert(location,from:nil)
        guard point.x >= rect.minX, point.x <= rect.maxX else { return }
        let dy = min(20,max(0,point.y-rect.maxY+28)) - min(20,max(0,rect.minY+28-point.y))
        guard dy != 0 else { return }
        let y = max(0,min(reader.text.bounds.height-rect.height,rect.minY + dy))
        guard y != rect.minY else { return }
        reader.contentView.scroll(to:NSPoint(x:rect.minX,y:y))
        reader.reflectScrolledClipView(reader.contentView)
        preview()
    }

    private func preview() {
        guard let reader, let image else { return }
        let point = reader.text.convert(location,from:nil)
        var line: NSRect?
        if let leftEdge {
            line = reader.columnDivider(image,leftEdge:leftEdge,delta:(location.x-start.x).rounded())
            NSCursor.resizeLeftRight.set()
        } else {
            thumbnail?.setFrameOrigin(NSPoint(x:point.x+12,y:point.y+10))
            line = reader.imageDrop(at:point,from:image)?.guide
            NSCursor.closedHand.set()
        }
        guide?.isHidden = line == nil
        if let line { guide?.frame = line }
    }

    func end() {
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        scrollTimer?.invalidate()
        scrollTimer = nil
        thumbnail?.removeFromSuperview()
        guide?.removeFromSuperview()
        if let image {
            image.alphaValue = 1
            image.window?.invalidateCursorRects(for:image)
        }
    }

    func finish(_ event: NSEvent) {
        end()
        guard let reader, let image, image.superview === reader.text, image.isEditable,
              reader.editable, !reader.composing else { return }
        if !moving {
            reader.showImageReference(for:image,at:image.convert(start,from:nil))
        } else if let leftEdge {
            reader.resizeImageColumns(image,leftEdge:leftEdge,delta:(event.locationInWindow.x-start.x).rounded())
        } else {
            let point = reader.text.convert(event.locationInWindow,from:nil)
            guard let drop = reader.imageDrop(at:point,from:image) else { return }
            reader.moveImage(image,to:drop.target,placement:drop.placement)
        }
    }
}

extension NativeReaderView {
    struct ImageDrop {
        let target: NativeMediaView
        let placement: ImageRowEdit.Placement
        let guide: NSRect
    }

    func imageDrop(at point: NSPoint, from image: NativeMediaView?) -> ImageDrop? {
        guard documentVisibleRect.contains(point) else { return nil }
        // Prefer the row under the cursor over a nearby row's outer margin.
        var nearest: (NativeNoteBlock, NativeMediaView, CGFloat)?
        for block in blocks {
            guard let other = block.view as? NativeMediaView, other.isEditable, !other.source.isVideo else { continue }
            let frame = other.frame
            guard frame.insetBy(dx:-16,dy:-14).contains(point) else { continue }
            let distance = max(0,frame.minX-point.x,point.x-frame.maxX) + max(0,frame.minY-point.y,point.y-frame.maxY)
            if nearest == nil || distance < nearest!.2 { nearest = (block,other,distance) }
            if frame.contains(point) { break }
        }
        guard let (block,other,_) = nearest else { return nil }
        let area = other.convert(other.referenceRect,to:text)
        let edge = min(26,area.height * 0.17)
        let vertical = point.y < other.frame.minY + edge || point.y > area.maxY - edge
        if vertical && point.x > area.minX + area.width * 0.16 && point.x < area.maxX - area.width * 0.16 {
            guard image !== other || block.imageRow != nil else { return nil }
            let row = block.imageRow.map { blocks[$0].reduce(NSRect.null) { $0.union($1.view.frame) } } ?? other.frame
            let above = point.y < area.midY
            let y = above ? row.minY - 4 : row.maxY + 1
            return ImageDrop(target:other,placement:above ? .above : .below,guide:NSRect(x:row.minX,y:y,width:row.width,height:3))
        }
        guard other !== image else { return nil }
        let left = point.x < area.midX
        let x = left ? area.minX : area.maxX
        return ImageDrop(target:other,placement:left ? .left : .right,
                         guide:NSRect(x:x-1.5,y:area.minY,width:3,height:area.height))
    }

    func columnDivider(_ image: NativeMediaView, leftEdge: Bool, delta: CGFloat) -> NSRect? {
        guard let index = blocks.firstIndex(where: { $0.view === image }), let group = blocks[index].imageRow else { return nil }
        let left = index - (leftEdge ? 1 : 0)
        guard group.contains(left), group.contains(left+1),
              let a = blocks[left].view as? NativeMediaView, let b = blocks[left+1].view as? NativeMediaView,
              a.frame.minY == b.frame.minY else { return nil }
        let dx = min(b.columnWidth - ImageColumn.minimum, max(ImageColumn.minimum - a.columnWidth,delta))
        return NSRect(x:a.frame.maxX + dx - 1.5, y:a.frame.minY, width:3, height:max(a.frame.height,b.frame.height))
    }
}
