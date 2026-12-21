import AppKit

extension NativeMarkdown {
    /// Only inspect glyphs in the dirty rectangle. Drawing an entire report here
    /// would defeat noncontiguous layout on every caret blink.
    @MainActor static func drawDecorations(in text: NSTextView, dirtyRect: NSRect) {
        guard let manager = text.layoutManager, let container = text.textContainer,
              let storage = text.textStorage, storage.length > 0 else { return }
        let origin = text.textContainerOrigin
        let rect = dirtyRect.offsetBy(dx: -origin.x, dy: -origin.y)
        let glyphs = manager.glyphRange(forBoundingRect: rect, in: container)
        guard glyphs.length > 0 else { return }
        let visible = manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        guard visible.length > 0, NSMaxRange(visible) <= storage.length else { return }
        let width = container.containerSize.width
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        storage.enumerateAttribute(quoteKey, in: visible, options: []) { value, range, _ in
            guard value != nil else { return }
            let g = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            guard g.length > 0 else { return }
            let top = manager.lineFragmentRect(forGlyphAt: g.location, effectiveRange: nil).minY
            let bottom = manager.lineFragmentRect(forGlyphAt: NSMaxRange(g)-1, effectiveRange: nil).maxY
            NSColor(calibratedWhite: 0.77, alpha: 1).setFill()
            NSRect(x: origin.x, y: origin.y+top, width: 3, height: bottom-top).fill()
        }
        storage.enumerateAttribute(separatorKey, in: visible, options: []) { value, range, _ in
            guard value != nil else { return }
            let g = manager.glyphIndexForCharacter(at: range.location)
            let y = manager.lineFragmentRect(forGlyphAt: g, effectiveRange: nil).midY
            NSColor(calibratedWhite: 0.78, alpha: 1).setFill()
            NSRect(x: origin.x, y: round(origin.y+y), width: width, height: 1).fill()
        }
        storage.enumerateAttribute(taskKey,in:visible,options:[]) { value,range,_ in
            guard let checked = value as? Bool else { return }
            let glyph = manager.glyphIndexForCharacter(at:range.location)
            let line = manager.lineFragmentRect(forGlyphAt:glyph,effectiveRange:nil)
            let box = NSRect(x:round(origin.x+line.minX+manager.location(forGlyphAt:glyph).x+1),
                             y:round(origin.y+line.midY-6),width:13,height:13)
            let outline = NSBezierPath(roundedRect:box,xRadius:3,yRadius:3)
            if checked {
                linkColor.setFill()
                outline.fill()
                let tick = NSBezierPath()
                tick.move(to:NSPoint(x:box.minX+3,y:box.minY+7))
                tick.line(to:NSPoint(x:box.minX+5,y:box.minY+9))
                tick.line(to:NSPoint(x:box.minX+10,y:box.minY+4))
                tick.lineWidth = 1.5
                NSColor.white.setStroke()
                tick.stroke()
            } else {
                NSColor.secondaryLabelColor.setStroke()
                outline.stroke()
            }
        }
        storage.enumerateAttribute(bulletKey, in: visible, options: []) { value, range, _ in
            guard let indent = value as? Int else { return }
            let g = manager.glyphIndexForCharacter(at: range.location)
            let line = manager.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
            let x = origin.x + line.minX + manager.location(forGlyphAt: g).x
            let dot = NSBezierPath(ovalIn: NSRect(x: x, y: origin.y+line.midY-2, width: 4.5, height: 4.5))
            ink.set()
            if indent == 0 { dot.fill() } else { dot.stroke() }
        }
    }
}
