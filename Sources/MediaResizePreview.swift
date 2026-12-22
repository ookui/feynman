import AppKit

/// The original vector is drawn only once per drag. Bound the temporary
/// bitmap even for an unusually tall SVG or a high-resolution photograph.
final class MediaResizePreview: NSView {
    private let snapshot: NSImage

    init(image: NSImage, area: NSRect, available: CGFloat, scale: CGFloat) {
        let factor = min(max(1,available / area.width) * scale, 2048 / area.width, 3072 / area.height)
        let pixels = NSSize(width: max(1,ceil(area.width * factor)), height: max(1,ceil(area.height * factor)))
        if let bitmap = NSBitmapImageRep(bitmapDataPlanes:nil, pixelsWide:Int(pixels.width),
                pixelsHigh:Int(pixels.height), bitsPerSample:8, samplesPerPixel:4, hasAlpha:true,
                isPlanar:false, colorSpaceName:.deviceRGB, bytesPerRow:0, bitsPerPixel:0),
           let context = NSGraphicsContext(bitmapImageRep:bitmap) {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            image.draw(in:NSRect(origin:.zero,size:pixels),from:.zero,operation:.copy,fraction:1)
            NSGraphicsContext.restoreGraphicsState()
            snapshot = NSImage(size:pixels)
            snapshot.addRepresentation(bitmap)
        } else {
            snapshot = image
        }
        super.init(frame:area)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        layerContentsPlacement = .scaleAxesIndependently
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.controlAccentColor.cgColor
    }
    required init?(coder:NSCoder) { nil }
    override func hitTest(_ point:NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect:NSRect) {
        NSColor.textBackgroundColor.setFill()
        bounds.fill()
        snapshot.draw(in:bounds,from:.zero,operation:.sourceOver,fraction:1)
    }
}

final class MediaResizeHandles: NSView {
    var left = false
    var right = false
    override func hitTest(_ point:NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect:NSRect) {
        guard bounds.width >= 24, bounds.height >= 14 else { return }
        let h = min(34,bounds.height - 6)
        for x in [left ? 3.0 : nil, right ? bounds.width - 8 : nil].compactMap({$0}) {
            let path = NSBezierPath(roundedRect:NSRect(x:x,y:bounds.midY-h/2,width:5,height:h),xRadius:2.5,yRadius:2.5)
            NSColor.black.withAlphaComponent(0.50).setFill()
            path.fill()
            NSColor.white.withAlphaComponent(0.9).setStroke()
            path.stroke()
        }
    }
}
