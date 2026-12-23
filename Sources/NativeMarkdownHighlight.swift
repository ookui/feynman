import AppKit

extension NativeMarkdown {
    private static let existingMark = regex(#"<mark data-hl="([a-z]+)">([^\r\n]*?)</mark>|==([^=\s](?:[^=\r\n]*?[^=\s])?)=="#)
    private static let inlineCode = regex(#"(?<!`)(`+)(?!`)([^\r\n]+?)(?<!`)\1(?!`)"#)
    private static let blankEdges = CharacterSet.whitespacesAndNewlines
    private static func colored(_ text: String, _ color: String?) -> String {
        guard let color, !text.isEmpty else { return text }
        return "<mark data-hl=\"\(color)\">\(text)</mark>"
    }

    /// Return one undoable splice. A mark is always on a leaf, never on a
    /// heading prefix, link destination, table delimiter or code fence.
    static func highlight(_ storage: NSAttributedString, range: NSRange, color: String,
                          excluding blocks: [NSRange] = [])
      -> (range: NSRange, value: String)? {
        guard range.location < storage.length, range.length > 0 else { return nil }
        let source = (storage as? NSMutableAttributedString)?.mutableString ?? (storage.string as NSString)
        let selection = NSIntersectionRange(range, NSRange(location: 0, length: source.length))
        let scope = source.lineRange(for: selection)
        let text = source.substring(with: scope)
        let ns = text as NSString
        let all = NSRange(location: 0, length: ns.length)
        let user = NSRange(location: selection.location-scope.location, length: selection.length)
        let preferred = UserDefaults.standard.string(forKey: "textHighlightColor") ?? "person"
        let target = color == "toggle" ? (colors[preferred] != nil ? preferred : "person") : color
        guard target == "clear" || colors[target] != nil else { return nil }

        struct Leaf {
            let outer: NSRange
            let inner: NSRange
            let selected: NSRange
            let old: String?
            let indivisible: Bool
        }
        var leaves: [Leaf] = []
        var excluded = IndexSet()
        for block in blocks {
            let part = NSIntersectionRange(scope, block)
            if part.length > 0 {
                excluded.insert(integersIn: (part.location-scope.location)..<(NSMaxRange(part)-scope.location))
            }
        }
        func collect(_ whole: NSRange, _ inner: NSRange, _ old: String? = nil, indivisible: Bool = false) {
            let overlap = NSIntersectionRange(inner, user)
            guard overlap.length > 0, !indivisible || overlap == inner,
                  ns.rangeOfCharacter(from: blankEdges.inverted, options: [], range: overlap).location != NSNotFound else { return }
            leaves.append(Leaf(outer: whole, inner: inner, selected: indivisible ? whole : overlap,
                               old: old, indivisible: indivisible))
        }

        for match in existingMark.matches(in: text, range: all) {
            if excluded.contains(match.range.location) { continue }
            let legacy = match.range(at: 3).location != NSNotFound
            let inner = match.range(at: legacy ? 3 : 2)
            let name = legacy ? "person" : ns.substring(with: match.range(at: 1))
            guard colors[name] != nil,
                  storage.attribute(markKey, at: inner.location+scope.location, effectiveRange: nil) as? String == name
            else { continue }
            excluded.insert(integersIn: match.range.location..<NSMaxRange(match.range))
            collect(match.range, inner, name)
        }
        if text.contains("`") {
            for match in inlineCode.matches(in: text, range: all) where !excluded.contains(match.range.location) {
                let at = scope.location + match.range.location
                if storage.attribute(codeKey, at: at, effectiveRange: nil) != nil &&
                   storage.attribute(syntaxKey, at: at, effectiveRange: nil) != nil {
                    collect(match.range, match.range(at: 2), indivisible: true)
                    excluded.insert(integersIn: match.range.location..<NSMaxRange(match.range))
                }
            }
        }
        // AppKit substitutes fonts between Chinese and Latin text, which splits
        // attribute runs. Only Markdown structure may split a mark.
        var runs: [(range: NSRange, attrs: [NSAttributedString.Key: Any])] = []
        storage.enumerateAttributes(in: scope, options: []) { attrs, sourceRun, _ in
            guard attrs[syntaxKey] == nil && attrs[codeKey] == nil && attrs[hiddenKey] == nil else { return }
            let run = NSRange(location: sourceRun.location-scope.location, length: sourceRun.length)
            if let last = runs.last, NSMaxRange(last.range) == run.location,
               last.attrs[.link] as? String == attrs[.link] as? String {
                runs[runs.count-1].range.length += run.length
            } else {
                runs.append((run, attrs))
            }
        }
        for (run, attrs) in runs {
            if let href = attrs[.link] as? String {
                let label = ns.substring(with: run)
                if href == label || href == "https://" + label {
                    if !excluded.contains(run.location) { collect(run, run, indivisible: true) }
                    continue
                }
            }
            var start = run.location
            let end = NSMaxRange(run)
            while start < end {
                while start < end && (excluded.contains(start) || ns.character(at: start) == 10 || ns.character(at: start) == 13) {
                    start += 1
                }
                var until = start
                while until < end && !excluded.contains(until) && ns.character(at: until) != 10 && ns.character(at: until) != 13 {
                    until += 1
                }
                if until > start {
                    let span = NSRange(location: start, length: until-start)
                    collect(span, span)
                }
                start = until
            }
        }
        guard !leaves.isEmpty else { return nil }
        leaves.sort { $0.outer.location < $1.outer.location }
        let next: String? = target == "clear" || (color == "toggle" && leaves.allSatisfy { $0.old == target }) ? nil : target
        // Rebuild the touched leaves in order. Adjacent pieces of one colour share
        // a mark, which also repairs marks split by earlier versions.
        guard let first = leaves.first, let last = leaves.last else { return nil }
        let start = first.old == nil ? first.selected.location : first.outer.location
        var cursor = start, value = "", pending = "", pendingColor: String?
        func flush() {
            value += colored(pending, pendingColor)
            pending = ""
            pendingColor = nil
        }
        func append(_ range: NSRange, _ color: String?) {
            guard range.length > 0 else { return }
            if color != pendingColor { flush() }
            pendingColor = color
            pending += ns.substring(with: range)
        }
        for leaf in leaves {
            let selected = leaf.selected
            let span = leaf.old == nil ? selected : leaf.outer
            guard cursor <= span.location else { return nil }
            if cursor < span.location {
                flush()
                value += ns.substring(with: NSRange(location: cursor, length: span.location-cursor))
            }
            cursor = NSMaxRange(span)
            if leaf.old != nil, leaf.old == next, ns.character(at: span.location) == 61 {
                // An unchanged ==highlight== keeps its original spelling.
                flush()
                value += ns.substring(with: span)
            } else if leaf.indivisible {
                flush()
                append(selected, next)
                flush()
            } else if leaf.old == nil {
                append(selected, next)
            } else {
                append(NSRange(location: leaf.inner.location, length: selected.location-leaf.inner.location), leaf.old)
                append(selected, next)
                append(NSRange(location: NSMaxRange(selected), length: NSMaxRange(leaf.inner)-NSMaxRange(selected)), leaf.old)
            }
        }
        flush()
        let end = last.old == nil ? NSMaxRange(last.selected) : NSMaxRange(last.outer)
        let replaced = NSRange(location: start, length: end-start)
        guard value != ns.substring(with: replaced) else { return nil }
        return (NSRange(location: start+scope.location, length: replaced.length), value)
    }
}
