import AppKit

/// Keep TextKit's horizontal coverage and drawing order, including selections
/// and overlapping search results. Only trim the height of text highlights.
final class NativeHighlightLayout: NSLayoutManager {
    private var drawingOrigin = NSPoint.zero

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        let previous = drawingOrigin
        drawingOrigin = origin
        defer { drawingOrigin = previous }
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
    }

    override func fillBackgroundRectArray(_ rects: UnsafePointer<NSRect>, count: Int,
                                          forCharacterRange range: NSRange, color: NSColor) {
        guard let storage = textStorage, range.length > 0, range.location < storage.length,
              range.length <= storage.length - range.location,
              isHighlight(color, at: range.location, in: storage) else {
            super.fillBackgroundRectArray(rects, count: count, forCharacterRange: range, color: color)
            return
        }
        let origin = drawingOrigin
        let glyphs = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        // TextKit can coalesce several wrapped lines into a single rectangle.
        // Intersect it with the band for each physical line independently.
        enumerateLineFragments(forGlyphRange: glyphs) { line, used, _, row, _ in
            guard row.length > 0, !used.isEmpty else { return }
            let chars = self.characterRange(forGlyphRange: row, actualGlyphRange: nil)
            var size: CGFloat = 0
            var base = row.location
            storage.enumerateAttribute(.font, in: chars, options: .longestEffectiveRangeNotRequired) { value, run, _ in
                guard let font = value as? NSFont, font.pointSize > size else { return }
                size = font.pointSize
                base = self.glyphIndexForCharacter(at: run.location)
            }
            // Markdown delimiters and reserved block source have tiny fonts.
            guard size > 1 else { return }
            // Anchor to the baseline, independent of paragraph spacing. One em
            // above and 0.3 below leaves ~2–3 pt around 14 pt Chinese text.
            let baseline = origin.y + line.minY + self.location(forGlyphAt: base).y
            let top = (baseline - size).rounded()
            let bottom = (baseline + size * 0.30).rounded()
            let band = NSRect(x: origin.x + used.minX, y: top, width: used.width, height: bottom-top)
            for index in 0..<count {
                let part = rects[index].intersection(band)
                if !part.isEmpty { part.fill() }
            }
        }
    }

    private func isHighlight(_ color: NSColor, at index: Int, in storage: NSTextStorage) -> Bool {
        // Selection, input method decoration and code block backgrounds retain
        // their native height. Temporary fills belong to passages, links or find.
        if temporaryAttribute(.backgroundColor, atCharacterIndex: index, effectiveRange: nil) as? NSColor == color {
            return true
        }
        guard storage.attribute(.backgroundColor, at: index, effectiveRange: nil) as? NSColor == color else { return false }
        return storage.attribute(NativeMarkdown.codeKey, at: index, effectiveRange: nil) == nil ||
               storage.attribute(NativeMarkdown.markKey, at: index, effectiveRange: nil) != nil
    }
}
