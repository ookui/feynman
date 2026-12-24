import AppKit
import NoteCore

/// TextKit and the note store both address the unmodified Markdown in UTF-16.
/// Delimiters are attributed, never removed or replaced with attachment characters.
enum NativeMarkdown {
    typealias Key = NSAttributedString.Key
    static let hiddenKey = Key("FeynmanHidden")
    static let syntaxKey = Key("FeynmanSyntax")
    static let headingKey = Key("FeynmanHeading")
    static let taskKey = Key("FeynmanTask")
    static let quoteKey = Key("FeynmanQuote")
    static let separatorKey = Key("FeynmanSeparator")
    static let bulletKey = Key("FeynmanBullet")
    static let codeKey = Key("FeynmanCode")
    static let markKey = Key("FeynmanHighlight")
    static let tabKey = Key("FeynmanCellBoundary")
    static let breakKey = Key("FeynmanLineBreak")
    // An unmatched delimiter can style one or more following paragraphs.
    private static let continuationKey = Key("FeynmanEmphasisContinuation")
    private static let fenceKey = Key("FeynmanCodeFence")
    private static let regular = NSFont.systemFont(ofSize: 14)
    private static let small = NSFont.systemFont(ofSize: 0.01)
    private static let mono = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    static let ink = NSColor(srgbRed: 0.22, green: 0.22, blue: 0.22, alpha: 1)
    private static let muted = NSColor(srgbRed: 0.34, green: 0.34, blue: 0.36, alpha: 1)
    static let linkColor = NSColor(srgbRed: 0.224, green: 0.349, blue: 0.533, alpha: 1)
    private static let codeColor = NSColor(srgbRed: 0.918, green: 0.918, blue: 0.918, alpha: 1)
    private static let headings = [23.0, 18.0, 15.5, 14.5, 14.0, 14.0].map { NSFont.boldSystemFont(ofSize: $0) }
    static let colors: [String: NSColor] = [
        "person": (237,240,215), "mom": (252,236,211), "investlog": (221,243,236),
        "org": (229,238,254), "books": (232,238,246), "event": (239,235,247),
        "insight": (243,236,245), "project": (248,234,242)
    ].mapValues { NSColor(displayP3Red: CGFloat($0.0)/255, green: CGFloat($0.1)/255, blue: CGFloat($0.2)/255, alpha: 1) }

    private static let bodyStyle: NSParagraphStyle = {
        let p = NSMutableParagraphStyle()
        p.minimumLineHeight = 23
        p.lineSpacing = 1
        p.paragraphSpacing = 3
        p.defaultTabInterval = 28
        return p.copy() as! NSParagraphStyle
    }()
    static let bodyAttributes: [Key: Any] = [.font: regular, .foregroundColor: ink, .paragraphStyle: bodyStyle]

    static func regex(_ pattern: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern)
    }
    private static let fence = regex(#"^ {0,3}(`{3,}|~{3,})(.*)$"#)
    private static let heading = regex(#"^ {0,3}(#{1,6})(?:[ \t]+|$)"#)
    private static let headingTail = regex(#"[ \t]+#+[ \t]*$"#)
    private static let quote = regex(#"^ {0,3}(?:>[ \t]?)+[ \t]*"#)
    private static let list = regex(#"^([ \t]*)([-+*]|[0-9]{1,9}[.)])[ \t]+(?:\[[ xX]\][ \t]+)?"#)
    private static let rule = regex(#"^ {0,3}(?:([*_\-])(?:[ \t]*\1){2,})[ \t]*$"#)
    private static let reference = regex(#"(?m)^ {0,3}\[([^\]\r\n]+)\]:[ \t]+<?([^\s>]+)>?"#)
    private static let cellBoundary = regex(#"[ \t]*(?<!\\)\|[ \t]*"#)
    private static let tableRule = regex(#"^\s*\|?(?:\s*:?-+:?\s*\|)+\s*:?-*:?\s*$"#)
    private static let escapes = regex(#"\\([!-/:-@\[-\`{-~])"#)
    private static let code = regex(#"(?<!\`)(\`+)(?!\`)(.+?)(?<!\`)\1(?!\`)"#)
    private static let link = regex(#"!?\[((?:\\.|[^\[\]\\]|\[[^\]]*\])*)\]\(\s*(?:<([^>]+)>|((?:\\.|[^()\\\s]|\((?:\\.|[^()\\])*\))*))(?:\s+[\"'][^\"']*[\"'])?\s*\)"#)
    private static let referenceLink = regex(#"\[([^\]]+)\]\[([^\]]*)\]"#)
    private static let url = regex(#"(?i)(?:https?://|www\.)[^\s<>\[\]“”。，、：；！？（）]+(?<![.,!?:;])"#)
    private static let manual = regex(#"<mark data-hl="([a-z]+)">(.*?)</mark>|==([^=\s](?:[^=]*?[^=\s])?)=="#)
    private static let strongToken = regex(#"\*\*|__|~~"#)
    private static let double = regex(#"(\*\*|__|~~)(?=\S)(.+?)(?<!\s)\1"#)
    private static let emphasis = regex(#"(?<!\*)(\*)(?!\*|\s)(.+?)(?<!\s)\*(?!\*)|(?<![A-Za-z0-9_])_(?!_|\s)(.+?)(?<!\s)_(?![A-Za-z0-9_])"#)
    private static let triple = regex(#"(\*{3}|_{3})(?=\S)(.+?)(?<!\s)\1"#)
    private static let html = regex(#"(?i)<(strong|b|i|em|s|del|code|sup|sub|mark|u)>(.+?)</\1>"#)
    private static let lineBreak = regex(#"(?i)<br\s*/?>"#)
    private static let amp = regex("&amp;")

    private static let nonBlank = CharacterSet(charactersIn: " \t\r\n\u{2028}\u{2029}").inverted

    // A partial restyle must include the complete gap. Typing in its middle
    // splits it in two, and leaving the gap restores the reading layout.
    private static func includingBlankLines(_ range: NSRange, in text: NSString) -> NSRange {
        var start = range.location, end = NSMaxRange(range)
        func blank(_ line: NSRange) -> Bool {
            text.rangeOfCharacter(from: nonBlank, options: [], range: line).location == NSNotFound
        }
        while start > 0 {
            let prior = text.lineRange(for: NSRange(location: start-1, length: 0))
            guard prior.location < start, blank(prior) else { break }
            start = prior.location
        }
        while end < text.length {
            let next = text.lineRange(for: NSRange(location: end, length: 0))
            guard NSMaxRange(next) > end, blank(next) else { break }
            end = NSMaxRange(next)
        }
        return NSRange(location: start, length: end - start)
    }

    // Snapshot only the requested UTF-16 units. TextKit may move its mutable
    // backing store when attributes change, so never retain a borrowed pointer.
    private static func withUnits(_ text: NSString, _ range: NSRange,
                                  _ body: (UnsafePointer<UInt16>) -> UInt32) -> UInt32 {
        guard range.length > 0 else { return 0 }
        return withUnsafeTemporaryAllocation(of: UInt16.self, capacity: range.length) { units in
            text.getCharacters(units.baseAddress!, range: range)
            return body(UnsafePointer(units.baseAddress!))
        }
    }

    static func flags(_ text: NSString, in range: NSRange) -> UInt32 {
        withUnits(text, range) { nc_markdown_flags($0, range.length) }
    }

    // A split at the end of the replacement also changes the paragraph to
    // its right. paragraphRange(for:) on the replacement alone excludes it.
    static func paragraphs(_ text: NSString, touching edit: NSRange) -> NSRange {
        let end = text.paragraphRange(for: NSRange(location: NSMaxRange(edit), length: 0))
        let start = text.paragraphRange(for: NSRange(location: edit.location, length: 0)).location
        return NSRange(location: start, length: NSMaxRange(end) - start)
    }

    // Follow only an actual open span. Testing for "**" alone would restyle
    // every remaining row of a dense note on each edit to an inline bold word.
    private static func continues(_ storage: NSTextStorage, at end: Int) -> Bool {
        end > 0 && storage.attribute(continuationKey, at: end-1, effectiveRange: nil) != nil
    }
    static func emphasisScope(_ storage: NSTextStorage, _ range: NSRange) -> NSRange {
        let text = storage.mutableString
        var start = range.location, end = NSMaxRange(range)
        while continues(storage, at: start) {
            start = text.lineRange(for: NSRange(location: start-1, length: 0)).location
        }
        while end < text.length, continues(storage, at: end) {
            end = NSMaxRange(text.lineRange(for: NSRange(location: end, length: 0)))
        }
        if start == end { return includingBlankLines(range, in: text) }
        return NSRange(location: start, length: end-start)
    }
    static func newlyContinues(_ storage: NSTextStorage, past range: NSRange) -> Bool {
        let end = NSMaxRange(range)
        guard end < storage.length, continues(storage, at: end) else { return false }
        let text = storage.mutableString
        let next = text.lineRange(for: NSRange(location: end, length: 0))
        return text.rangeOfCharacter(from: nonBlank, options: [], range: next).location != NSNotFound
    }

    /// A line's trailing newline carries the incoming state for the next incremental pass.
    @discardableResult
    static func style(_ storage: NSTextStorage, range: NSRange, active: NSRange?, path: String) -> UInt32 {
        guard range.location != NSNotFound, range.location < storage.length else { return 0 }
        let requested = NSIntersectionRange(range, NSRange(location: 0, length: storage.length))
        guard requested.length > 0 else { return 0 }
        let source = storage.mutableString
        let scope = includingBlankLines(requested, in: source)
        return withUnits(source, scope) { styleLines(storage, scope: scope, active: active, units: $0) }
    }

    private static func styleLines(_ storage: NSTextStorage, scope: NSRange, active: NSRange?,
                                   units: UnsafePointer<UInt16>) -> UInt32 {
        let source = storage.mutableString
        var open = scope.location > 0 ? storage.attribute(fenceKey, at: scope.location-1, effectiveRange: nil) as? String : nil
        var refs: [String:String] = [:]
        if source.range(of: "][", options: .literal, range: scope).location != NSNotFound {
            let text = storage.string
            let str = text as NSString
            for match in reference.matches(in: text, options: [], range: NSRange(location: 0, length: str.length)) {
                refs[str.substring(with: match.range(at: 1)).lowercased()] = str.substring(with: match.range(at: 2))
            }
        }
        storage.beginEditing()
        defer { storage.endEditing() }
        storage.setAttributes(bodyAttributes, range: scope)
        var unmatched: (Block, NSRange, String)?
        // Distribute one visual blank line across each run without changing
        // UTF-16 offsets. Expose every row when the caret enters that run.
        var blanks: [NSRange] = []
        func styleBlanks() {
            guard let first = blanks.first, let last = blanks.last else { return }
            let run = NSUnionRange(first, last)
            let expanded = active.map { row in
                NSLocationInRange(row.location, run) || NSIntersectionRange(row, run).length > 0 ||
                    (row.location == storage.length && NSMaxRange(run) == storage.length)
            } ?? false
            let p = NSMutableParagraphStyle()
            p.maximumLineHeight = expanded ? 9 : 9 / CGFloat(blanks.count)
            let attributes: [Key: Any] = [.paragraphStyle: p, .font: NSFont.systemFont(ofSize: 8)]
            if expanded, let active {
                for row in blanks where !NSLocationInRange(active.location, row) && NSIntersectionRange(active, row).length == 0 {
                    storage.addAttributes(attributes, range: row)
                }
            } else {
                storage.addAttributes(attributes, range: run)
            }
            blanks.removeAll(keepingCapacity: true)
        }
        var cursor = 0, flags: UInt32 = 0
        while cursor < scope.length {
            let row = nc_markdown_next(units + cursor, scope.length - cursor)
            flags |= row.flags
            let line = NSRange(location: scope.location + cursor, length: row.length)
            cursor += row.length
            if open == nil, row.flags & NC_MD_BLANK != 0 {
                unmatched = nil
                blanks.append(line)
                continue
            }
            styleBlanks()
            defer {
                if unmatched != nil, row.length > row.content_length {
                    storage.addAttribute(continuationKey, value: true,
                                         range: NSRange(location: NSMaxRange(line)-1, length: 1))
                }
            }
            // Body attributes are already present. Plain prose needs no
            // substring, regular expression matching or paragraph style copy.
            if open == nil, row.flags & NC_MD_SYNTAX == 0 { continue }
            let raw = source.substring(with: NSRange(location: line.location, length: row.content_length))
            let editing = active.map { $0.length == 0 ? NSLocationInRange($0.location, line) ||
                ($0.location == storage.length && NSMaxRange(line) == storage.length && row.length == row.content_length)
                : NSIntersectionRange(line, $0).length > 0 } ?? false
            let block = Block(storage: storage, raw: raw, line: line, editing: editing)
            if open != nil || raw.hasPrefix("#") || raw.hasPrefix("|") { unmatched = nil }
            if let token = block.first(fence) {
                unmatched = nil
                let marker = block.value(token.range(at: 1))
                if open == nil || (open!.first == marker.first && marker.count >= open!.count &&
                                    block.value(token.range(at: 2)).trimmingCharacters(in: .whitespaces).isEmpty) {
                    open = open == nil ? marker : nil
                    block.fenced(boundary: true)
                    if let open { storage.addAttribute(fenceKey, value: open, range: line) }
                    continue
                }
            }
            if let open {
                block.fenced(boundary: false)
                storage.addAttribute(fenceKey, value: open, range: line)
            } else {
                block.render(refs: refs)
                // Delimiters can wrap a soft break, including the repeated
                // quote prefix. Never apply inline styles to the prefix itself.
                if row.flags & NC_MD_EMPHASIS != 0 {
                    for m in block.matches(strongToken) where !block.protected(m.range.location) {
                        let token = block.value(m.range)
                        if let (first, delimiter, opening) = unmatched, token == opening, first.line != line {
                            let start = NSMaxRange(first.absolute(delimiter))
                            let finish = block.absolute(m.range).location
                            let span = NSRange(location: start, length: finish-start)
                            var runs: [NSRange] = []
                            storage.enumerateAttributes(in: span) { attrs, part, _ in
                                if attrs[syntaxKey] == nil && attrs[codeKey] == nil { runs.append(part) }
                            }
                            for run in runs {
                                if token == "~~" {
                                    storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: run)
                                } else {
                                    storage.addAttribute(.font, value: NSFont.boldSystemFont(ofSize: 14), range: run)
                                }
                            }
                            first.syntax(delimiter)
                            block.syntax(m.range)
                            unmatched = nil
                        } else if NSMaxRange(m.range) < raw.utf16.count {
                            unmatched = (block, m.range, token)
                        }
                    }
                }
            }
        }
        styleBlanks()
        return flags
    }

    private struct Block {
        let storage: NSTextStorage
        let raw: String
        let line: NSRange
        let editing: Bool
        var body: NSRange { NSRange(location: 0, length: raw.utf16.count) }
        func absolute(_ r: NSRange) -> NSRange { NSRange(location: line.location + r.location, length: r.length) }
        func value(_ r: NSRange) -> String { (raw as NSString).substring(with: r) }
        func matches(_ re: NSRegularExpression, in r: NSRange? = nil) -> [NSTextCheckingResult] {
            re.matches(in: raw, range: r ?? body)
        }
        func first(_ re: NSRegularExpression, in r: NSRange? = nil) -> NSTextCheckingResult? {
            re.firstMatch(in: raw, range: r ?? body)
        }
        func apply(_ attributes: [Key:Any], _ r: NSRange) {
            if r.length > 0 { storage.addAttributes(attributes, range: absolute(r)) }
        }
        func protected(_ pos: Int) -> Bool {
            let at = line.location + pos
            return storage.attribute(codeKey, at: at, effectiveRange: nil) != nil ||
                storage.attribute(syntaxKey, at: at, effectiveRange: nil) != nil
        }
        func syntax(_ r: NSRange, show: Bool = false) {
            guard r.length > 0 else { return }
            if editing || show {
                apply([syntaxKey: true, .foregroundColor: muted], r)
            } else {
                apply([syntaxKey: true, hiddenKey: true, .foregroundColor: NSColor.clear, .font: small,
                       .underlineStyle: 0, .strikethroughStyle: 0], r)
            }
        }
        func delimit(_ r: NSRange, around text: NSRange) {
            syntax(NSRange(location: r.location, length: text.location-r.location))
            syntax(NSRange(location: NSMaxRange(text), length: NSMaxRange(r)-NSMaxRange(text)))
        }
        func fenced(boundary: Bool) {
            let p = bodyStyle.mutableCopy() as! NSMutableParagraphStyle
            p.firstLineHeadIndent = 12
            p.headIndent = 12
            p.minimumLineHeight = boundary && !editing ? 6 : 19
            p.paragraphSpacing = 0
            storage.addAttributes([.font: mono, codeKey: true, .paragraphStyle: p, .backgroundColor: codeColor], range: line)
            if boundary { syntax(body) }
        }
        func render(refs: [String:String]) {
            var r = body
            let p = bodyStyle.mutableCopy() as! NSMutableParagraphStyle
            var baseFont = regular
            func skip(_ stop: Int) { r = NSRange(location: stop, length: NSMaxRange(r)-stop) }
            if raw.contains(">"), let q = first(quote) {
                let indent = CGFloat(value(q.range).filter { $0 == ">" }.count) * 20
                p.firstLineHeadIndent = editing ? 0 : indent
                p.headIndent = indent
                storage.addAttributes([.foregroundColor: muted, quoteKey: true], range: line)
                syntax(q.range)
                skip(NSMaxRange(q.range))
            }
            if let h = first(heading, in: r) {
                let level = h.range(at: 1).length
                baseFont = headings[level-1]
                p.paragraphSpacingBefore = level == 1 ? 6 : (level == 2 ? 13 : 8)
                p.minimumLineHeight = ceil(baseFont.pointSize * 1.4)
                storage.addAttributes([.font: baseFont, headingKey: level], range: line)
                syntax(h.range)
                skip(NSMaxRange(h.range))
                if let suffix = first(headingTail, in: r) {
                    syntax(suffix.range)
                    r.length -= suffix.range.length
                }
            } else if first(rule, in: r) != nil {
                p.alignment = .center
                if !editing { apply([separatorKey: true], r) }
                syntax(r)
                storage.addAttribute(.paragraphStyle, value: p, range: line)
                return
            } else if let l = first(list, in: r) {
                let spaces = value(l.range(at: 1)).replacingOccurrences(of: "\t", with: "    ").count
                let indent = CGFloat(spaces) * 9
                let marker = value(l.range(at: 2))
                if !editing {
                    p.firstLineHeadIndent = p.headIndent + indent + 4
                    syntax(l.range(at: 1))
                }
                p.headIndent += indent + max(18, CGFloat(marker.count)*8 + 5)
                p.paragraphSpacing = 2
                syntax(NSRange(location: l.range(at: 2).location, length: NSMaxRange(l.range)-l.range(at: 2).location), show: true)
                if !editing && marker.count == 1 {
                    apply([bulletKey: spaces, .foregroundColor: NSColor.clear], l.range(at: 2))
                }
                if !editing, let box = value(l.range).range(of: #"\[[ xX]\]"#,options:.regularExpression) {
                    let label = value(l.range)
                    let span = NSRange(box,in:label)
                    let source = NSRange(location:l.range.location+span.location,length:span.length)
                    apply([taskKey: String(label[box]) != "[ ]", .foregroundColor:NSColor.clear,
                           .font:NSFont.monospacedSystemFont(ofSize:10,weight:.regular)],source)
                }
                skip(NSMaxRange(l.range))
            } else if first(reference, in: r) != nil {
                syntax(r)
                return
            }
            if p != bodyStyle { storage.addAttribute(.paragraphStyle, value: p, range: line) }
            guard r.length > 0 else { return }
            if raw.contains("|"), raw.trimmingCharacters(in: .whitespaces).hasPrefix("|") {
                if first(tableRule) != nil { syntax(r, show: true); return }
                for m in matches(cellBoundary, in: r) {
                    syntax(m.range, show: true)
                    if m.range.location > 0 && NSMaxRange(m.range) < NSMaxRange(r) {
                        apply([tabKey: true], NSRange(location: m.range.location, length: 1))
                    }
                }
            }
            if raw.contains("`") {
                for m in matches(code, in: r) where !protected(m.range.location) {
                    apply([.font: mono, .backgroundColor: codeColor, codeKey: true], m.range)
                    delimit(m.range, around: m.range(at: 2))
                }
            }
            if raw.contains("\\") {
                for m in matches(escapes, in: r) where !protected(m.range.location) {
                    syntax(NSRange(location: m.range.location, length: 1))
                    apply([codeKey: true], m.range(at: 1))
                }
            }
            func anchor(_ matched: NSRange, _ label: NSRange, _ url: String) {
                guard !protected(matched.location) else { return }
                delimit(matched, around: label)
                if !editing && !url.isEmpty {
                    let target = url.replacingOccurrences(of: "\\(", with: "(").replacingOccurrences(of: "\\)", with: ")")
                    apply([.link: target, .foregroundColor: linkColor, .underlineStyle: NSUnderlineStyle.single.rawValue], label)
                }
            }
            if raw.contains("[") {
                for m in matches(link, in: r) {
                    let dest = m.range(at: 2).location != NSNotFound ? m.range(at: 2) : m.range(at: 3)
                    anchor(m.range, m.range(at: 1), value(dest))
                }
                if !refs.isEmpty {
                    for m in matches(referenceLink, in: r) {
                        let key = value(m.range(at: m.range(at: 2).length == 0 ? 1 : 2)).lowercased()
                        if let target = refs[key] { anchor(m.range, m.range(at: 1), target) }
                    }
                }
            }
            if raw.contains("://") || raw.contains("www.") {
                for m in matches(url, in: r) where !protected(m.range.location) {
                    let dest = value(m.range)
                    var whole = m.range
                    if whole.location > 0, NSMaxRange(whole) < NSMaxRange(r),
                       (raw as NSString).character(at: whole.location-1) == 60,
                       (raw as NSString).character(at: NSMaxRange(whole)) == 62 {
                        whole.location -= 1
                        whole.length += 2
                    }
                    anchor(whole, m.range, dest.lowercased().hasPrefix("www.") ? "https://" + dest : dest)
                }
            }
            if raw.contains("<mark ") || raw.contains("==") {
                for m in matches(manual, in: r) where !protected(m.range.location) {
                    let legacy = m.range(at: 3).location != NSNotFound
                    let name = legacy ? "person" : value(m.range(at: 1))
                    guard let fill = colors[name] else { continue }
                    let text = m.range(at: legacy ? 3 : 2)
                    apply([.backgroundColor: fill, markKey: name], text)
                    delimit(m.range, around: text)
                }
            }
            func decorate(_ span: NSRange, _ inner: NSRange, _ tag: String) {
                guard !protected(span.location), !protected(NSMaxRange(span)-1) else { return }
                switch tag {
                case "**","__","b","strong","***","___":
                    apply([.font: NSFont.boldSystemFont(ofSize: baseFont.pointSize)], inner)
                    if tag == "***" || tag == "___" { apply([.obliqueness: 0.2], inner) }
                case "*","_","i","em": apply([.obliqueness: 0.2], inner)
                case "s","del","~~": apply([.strikethroughStyle: NSUnderlineStyle.single.rawValue], inner)
                case "sup","sub": apply([.superscript: tag == "sup" ? 1 : -1], inner)
                case "u": apply([.underlineStyle: NSUnderlineStyle.single.rawValue], inner)
                case "code": apply([.font: mono, .backgroundColor: codeColor, codeKey: true], inner)
                case "mark": apply([.backgroundColor: colors["person"]!], inner)
                default: return
                }
                delimit(span, around: inner)
            }
            if raw.contains("*") || raw.contains("_") || raw.contains("~~") {
                for pattern in [triple, double, emphasis] {
                    for m in matches(pattern, in: r) {
                        let underscore = m.range(at: 1).location == NSNotFound
                        decorate(m.range, m.range(at: underscore ? 3 : 2), underscore ? "_" : value(m.range(at: 1)))
                    }
                }
            }
            if raw.contains("<") {
                for m in matches(html, in: r) { decorate(m.range, m.range(at: 2), value(m.range(at: 1)).lowercased()) }
                for m in matches(lineBreak, in: r) where !protected(m.range.location) {
                    syntax(m.range)
                    apply([breakKey: true], NSRange(location: m.range.location, length: 1))
                }
            }
            for m in matches(amp, in: r) where !protected(m.range.location) {
                syntax(NSRange(location: m.range.location+1, length: m.range.length-1))
            }
            // Outer emphasis can cover a nested link's hidden destination.
            if !editing && (raw.contains("[") || raw.contains("<")) {
                var hidden: [NSRange] = []
                storage.enumerateAttribute(hiddenKey, in: absolute(r)) { v, span, _ in
                    if v != nil { hidden.append(span) }
                }
                for span in hidden {
                    storage.addAttributes([.font: small, .foregroundColor: NSColor.clear,
                                           .underlineStyle: 0, .strikethroughStyle: 0], range: span)
                }
            }
        }
    }
}
