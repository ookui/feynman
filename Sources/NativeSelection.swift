import AppKit

/// NSTextView selections use source coordinates. If only one delimiter of an
/// inline run is selected, balance both the surviving text and the clipboard.
/// A visible (source-editing) delimiter is literal and is never rewritten.
enum NativeSelection {
    private struct Token {
        let outer: NSRange
        let inner: NSRange
        var start: Int { outer.location }
        var end: Int { NSMaxRange(outer) }
        var a: Int { inner.location }
        var b: Int { NSMaxRange(inner) }
    }

    // The captures are the visible label/text. Match only at boundaries whose
    // delimiters actually have the reader's hidden attribute, never on code.
    private static let rules: [(NSRegularExpression, Int)] = [
        (#"!?\[((?:\\.|[^\[\]\\]|\[[^\]]*\])*)\]\(\s*(?:<[^>]+>|(?:\\.|[^()\\\s]|\((?:\\.|[^()\\])*\))*)(?:\s+[\"'][^\"']*[\"'])?\s*\)"#, 1),
        (#"\[([^\]]+)\]\[[^\]]*\]"#, 1),
        (#"<mark data-hl="[a-z]+">(.+?)</mark>"#, 1),
        (#"==([^=\s](?:[^=]*?[^=\s])?)=="#, 1),
        (#"(?i)<(strong|b|i|em|s|del|code|sup|sub|mark|u)>(.+?)</\1>"#, 2),
        (#"(?<!`)(`+)(?!`)(.+?)(?<!`)\1(?!`)"#, 2),
        (#"(?<!\*)(\*{3}|_{3})(?=\S)(.+?)(?<!\s)\1"#, 2),
        (#"(?<!\*)(\*\*|__|~~)(?=\S)(.+?)(?<!\s)\1"#, 2),
        (#"(?<!\*)\*(?!\*|\s)(.+?)(?<!\s)\*(?!\*)"#, 1),
        (#"(?<![A-Za-z0-9_])_(?!_|\s)(.+?)(?<!\s)_(?![A-Za-z0-9_])"#, 1),
        (#"<((?:https?://|www\.)[^<>\s]+)>"#, 1)
    ].map { (try! NSRegularExpression(pattern: $0.0), $0.1) }
    private static let continuation = try! NSRegularExpression(pattern: #"(?s)(\*\*|__|~~)(?=\S)(.+?)(?<!\s)\1"#)
    private static let quotePrefix = try! NSRegularExpression(pattern: #"^ {0,3}(?:>[ \t]?)+"#)

    static func edit(_ storage: NSAttributedString, range: NSRange, replacing: String)
      -> (range: NSRange, value: String, caret: Int, clipboard: String, clipboardPrefix: Int)? {
        guard range.location >= 0, range.location < storage.length, range.length > 0,
              range.length <= storage.length-range.location else { return nil }
        let source = (storage as? NSMutableAttributedString)?.mutableString ?? storage.string as NSString
        var lo = range.location, hi = NSMaxRange(range)
        let firstLine = source.lineRange(for: NSRange(location: lo, length: 0))
        let lastLine = source.lineRange(for: NSRange(location: hi-1, length: 0))
        let lines = firstLine == lastLine ? [firstLine] : [firstLine,lastLine]
        var tokens: [Token] = []
        func hidden(_ offset: Int) -> Bool {
            storage.attribute(NativeMarkdown.hiddenKey, at: offset, effectiveRange: nil) as? Bool == true
        }
        for line in lines {
            var hasSyntax = false
            storage.enumerateAttribute(NativeMarkdown.hiddenKey, in: line, options: [.longestEffectiveRangeNotRequired]) { value, _, stop in
                if value != nil { hasSyntax = true; stop.pointee = true }
            }
            guard hasSyntax else { continue }
            let text = source.substring(with: line)
            let local = NSRange(location: 0, length: line.length)
            for (regex, capture) in rules {
                for match in regex.matches(in: text, range: local) {
                    var outer = match.range, inner = match.range(at: capture)
                    outer.location += line.location
                    inner.location += line.location
                    let t = Token(outer: outer, inner: inner)
                    guard t.start < hi, t.end > lo, inner.length > 0,
                          (t.start < lo || t.end > hi), hidden(t.start), hidden(t.a-1), hidden(t.b), hidden(t.end-1),
                          !tokens.contains(where: { previous in
                              // A triple marker also matches the double-marker pattern.
                              // Only proper nesting is allowed to add a second wrapper.
                              NSIntersectionRange(previous.outer, outer).length > 0 &&
                              NSIntersectionRange(previous.inner, outer) != outer &&
                              NSIntersectionRange(inner, previous.outer) != previous.outer
                          })
                    else { continue }
                    tokens.append(t)
                }
            }
        }
        // Quoted emphasis may start on one line and end on the next.
        // Scan only the adjacent quote, never every preceding paragraph.
        var processed = Set<Int>()
        for line in lines where storage.attribute(NativeMarkdown.quoteKey, at: line.location, effectiveRange: nil) != nil {
            var quoted = NSRange()
            _ = storage.attribute(NativeMarkdown.quoteKey, at: line.location, longestEffectiveRange: &quoted,
                                  in: NSRange(location: 0, length: source.length))
            guard quoted.length > line.length, processed.insert(quoted.location).inserted else { continue }
            let raw = source.substring(with: quoted)
            for m in continuation.matches(in: raw, range: NSRange(location: 0, length: quoted.length)) {
                var outer = m.range, inner = m.range(at: 2)
                outer.location += quoted.location
                inner.location += quoted.location
                let t = Token(outer: outer, inner: inner)
                guard t.start < hi, t.end > lo, (t.start < lo || t.end > hi),
                      hidden(t.start), hidden(t.end-1),
                      source.rangeOfCharacter(from: .newlines, options: [], range: inner).location != NSNotFound else { continue }
                tokens.append(t)
            }
        }
        // A quotation spanning several lines must carry its first prefix
        // as well as the continuation prefixes already inside the selection.
        var prefix = ""
        if firstLine != lastLine, hidden(firstLine.location) {
            let first = source.substring(with: firstLine)
            if let marker = quotePrefix.firstMatch(in: first, range: NSRange(location: 0, length: firstLine.length)),
               lo >= firstLine.location + marker.range.length {
                prefix = (first as NSString).substring(with: marker.range)
            }
        }
        guard !tokens.isEmpty || !prefix.isEmpty else { return nil }
        var close = "", reopen = "", pasteLeft = "", pasteRight = ""
        // Resolve inner delimiters before their enclosing links or emphasis.
        for t in tokens.sorted(by: { $0.outer.length < $1.outer.length }) {
            guard t.start < hi && t.end > lo else { continue }
            if lo >= t.b { lo = t.end; continue }
            if hi <= t.a { hi = t.start; continue }
            let open = source.substring(with: NSRange(location: t.start, length: t.a-t.start))
            let end = source.substring(with: NSRange(location: t.b, length: t.end-t.b))
            if lo > t.start && lo < t.a { lo = t.a }
            if hi > t.b && hi < t.end { hi = t.b }
            if lo == t.a && hi == t.b && (replacing.isEmpty || replacing.contains("\n")) {
                lo = t.start
                hi = t.end
            } else if lo >= t.a && hi <= t.b && !replacing.contains("\n") {
                pasteLeft = open + pasteLeft
                pasteRight += end
            } else {
                if lo == t.a { lo = t.start }
                if hi == t.b { hi = t.end }
                if lo > t.start {
                    close += end
                    pasteLeft = open + pasteLeft
                }
                if hi < t.end {
                    reopen = open + reopen
                    pasteRight += end
                }
            }
        }
        guard hi > lo else { return nil }
        let adjusted = NSRange(location: lo, length: hi-lo)
        let clipboard = prefix + pasteLeft + source.substring(with: adjusted) + pasteRight
        let value = close + replacing + reopen
        return (adjusted, value, lo + close.utf16.count + replacing.utf16.count, clipboard,
                prefix.utf16.count + pasteLeft.utf16.count)
    }
}
