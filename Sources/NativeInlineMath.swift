import AppKit

/// Keep every original UTF-16 unit in TextKit. The opening delimiter reserves
/// the equation width, and the reader draws its attributed runs over that space.
/// Restyling the active paragraph through NativeMarkdown shows the original TeX.
@MainActor enum NativeInlineMath {
    static let formulaKey = NSAttributedString.Key("FeynmanInlineMath")
    private static let token = try! NSRegularExpression(pattern: #"(?<![\\$])\$(?!\$)"#)
    private static let amount = try! NSRegularExpression(
        pattern: #"(?i)^[-+]?\s*\d[\d,.]*(?:\s*(?:k|m|mm|mn|b|bn|tn|usd|million|billion|万|亿|兆|美元|%))?(?:\s*(?:至|到|[-~–—,，、/]))?$"#)
    private static let tiny = NSFont.systemFont(ofSize:0.01)

    static func style(_ storage: NSTextStorage, range: NSRange, active: NSRange?) {
        guard range.location != NSNotFound, range.length > 0, NSMaxRange(range) <= storage.length else { return }
        if let active, active.length > 0, NSIntersectionRange(active,range) == range { return }
        let raw = storage.mutableString.substring(with:range)
        guard raw.utf8.contains(36) else { return }
        let source = raw as NSString
        let markers = token.matches(in:raw,range:NSRange(location:0,length:source.length))
        guard markers.count > 1 else { return }
        var previous: Int?
        let activeRow: NSRange? = active.map {
            $0.length == 0 && $0.location <= storage.length ? storage.mutableString.paragraphRange(for:$0) : $0
        }
        storage.beginEditing()
        defer { storage.endEditing() }
        for marker in markers {
            let end = marker.range.location
            let offset = range.location+end
            // Link targets and code fragments are never potential delimiters.
            if storage.attribute(NativeMarkdown.codeKey,at:offset,effectiveRange:nil) != nil ||
               storage.attribute(NativeMarkdown.syntaxKey,at:offset,effectiveRange:nil) != nil ||
               storage.attribute(.link,at:offset,effectiveRange:nil) != nil {
                previous = nil
                continue
            }
            let start = previous
            previous = end
            guard let start, end-start > 1, end-start <= 1024 else { continue }
            let span = NSRange(location:range.location+start,length:end-start+1)
            if let activeRow, NSIntersectionRange(activeRow,span).length > 0 { continue }
            let body = NSRange(location:start+1,length:end-start-1)
            let expression = source.substring(with:body)
            guard expression.first?.isWhitespace == false, expression.last?.isWhitespace == false,
                  expression.rangeOfCharacter(from:.newlines) == nil,
                  isFormula(expression, source:source, end:end) else { continue }
            var protected = false
            storage.enumerateAttributes(in:span,options:.longestEffectiveRangeNotRequired) { attrs, part, stop in
                // Markdown also marks escaped punctuation as code. TeX uses
                // this spelling for percent signs, dollars and literal braces.
                let escaped = part.length == 1 && part.location > span.location &&
                    source.character(at:part.location-range.location-1) == 92 &&
                    storage.attribute(NativeMarkdown.syntaxKey,at:part.location-1,effectiveRange:nil) != nil
                if attrs[.link] != nil || (attrs[NativeMarkdown.codeKey] != nil && !escaped) ||
                   attrs[.attachment] != nil || attrs[formulaKey] != nil {
                    protected = true
                    stop.pointee = true
                }
            }
            guard !protected else { continue }
            let position = NSRange(location:span.location,length:1)
            let font = storage.attribute(.font,at:span.location,effectiveRange:nil) as? NSFont ?? .systemFont(ofSize:14)
            let mathFont = NSFont(name:"TimesNewRomanPSMT",size:font.pointSize+1) ?? font
            let value = NSMutableAttributedString(attributedString:NativeMath.inline(expression,font:mathFont))
            guard value.length > 0, value.string.rangeOfCharacter(from:.newlines) == nil else { continue }
            let foreground = storage.attribute(.foregroundColor,at:span.location,effectiveRange:nil) as? NSColor ?? NativeMarkdown.ink
            value.addAttribute(.foregroundColor,value:foreground,range:NSRange(location:0,length:value.length))
            let width = ceil(value.size().width)+4
            // A long equation is more readable as wrapping source than clipped text.
            let limit = storage.layoutManagers.first?.textContainers.first?.containerSize.width ?? 600
            guard width < min(580,max(140,limit-30)) else { continue }
            let markerWidth = ("$" as NSString).size(withAttributes:[.font:font]).width
            storage.addAttributes([.foregroundColor:NSColor.clear,.font:tiny,.underlineStyle:0,
                                   .strikethroughStyle:0,.obliqueness:0],range:span)
            storage.addAttributes([.font:font, .kern:width-markerWidth, formulaKey:NSAttributedString(attributedString:value)],range:position)
            previous = nil
        }
    }

    private static func isFormula(_ value:String,source:NSString,end:Int) -> Bool {
        // A currency range is commonly followed by another opening dollar.
        // Preserve that opening marker so a subsequent real formula still works.
        if end+1 < source.length {
            let next = source.character(at:end+1)
            if (48...57).contains(next) { return false }
            // Adjacent cashtags are routine in stock research notes.
            if (65...90).contains(next), value.first?.isUppercase == true,
               !value.contains(where:{ "^_+=*/".contains($0) }) { return false }
        }
        if value.contains(where:{ "，。、；！？".contains($0) }), !value.contains("\\text{") { return false }
        if amount.firstMatch(in:value,range:NSRange(location:0,length:value.utf16.count)) != nil { return false }
        if value.first?.isNumber == true, value.contains("-"), value.last?.isNumber == true,
           value.allSatisfy({ $0.isNumber || $0.isWhitespace || "-.".contains($0) }) { return true }
        if value.first?.isNumber == true || value.first == "-" || value.first == "+" {
            if let last = value.last, "+-−×÷=/，、到至–—".contains(last) { return false }
            if value.contains(where:{ $0.isWhitespace || !$0.isASCII }) &&
                !value.contains(where:{ "^_+=*/−×÷±<>≤≥≈\\".contains($0) }) { return false }
        }
        // Keep unpaired currency amounts, ordinary sentences and ticker lists literal.
        if value.contains(where:{ "^_+=*/−×÷±<>≤≥≈\\{}()".contains($0) }) { return true }
        return value.allSatisfy { $0.isLetter || $0.isNumber || ".-".contains($0) } && value.contains(where: \.isLetter)
    }

    static func draw(in text:NSTextView,dirtyRect:NSRect) {
        guard let manager = text.layoutManager, let container = text.textContainer,
              let storage = text.textStorage, storage.length > 0 else { return }
        let origin = text.textContainerOrigin
        let rect = dirtyRect.offsetBy(dx:-origin.x,dy:-origin.y)
        let glyphs = manager.glyphRange(forBoundingRect:rect,in:container)
        guard glyphs.length > 0 else { return }
        let visible = manager.characterRange(forGlyphRange:glyphs,actualGlyphRange:nil)
        guard visible.length > 0, NSMaxRange(visible) <= storage.length else { return }
        storage.enumerateAttribute(formulaKey,in:visible,options:.longestEffectiveRangeNotRequired) { attr,run,_ in
            guard let expression = attr as? NSAttributedString,
                  let font = storage.attribute(.font,at:run.location,effectiveRange:nil) as? NSFont,
                  font.pointSize > 1 else { return }
            let g = manager.glyphIndexForCharacter(at:run.location)
            let line = manager.lineFragmentRect(forGlyphAt:g,effectiveRange:nil)
            let location = manager.location(forGlyphAt:g)
            let size = expression.size()
            let p = CGPoint(x:origin.x+line.minX+location.x+2, y:origin.y+line.midY-size.height/2)
            // The column can shrink without reparsing a large document. Avoid
            // clipping an already mounted equation in a newly narrowed pane.
            let available = line.width-location.x-container.lineFragmentPadding-2
            if available > 0, available < size.width {
                NSGraphicsContext.saveGraphicsState()
                let scale = available/size.width
                let context = NSGraphicsContext.current?.cgContext
                context?.translateBy(x:p.x,y:p.y+(1-scale)*size.height/2)
                context?.scaleBy(x:scale,y:scale)
                expression.draw(at:.zero)
                NSGraphicsContext.restoreGraphicsState()
            } else { expression.draw(at:p) }
        }
    }
}
