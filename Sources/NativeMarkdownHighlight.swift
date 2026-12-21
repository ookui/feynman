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
            leaves.append(Leaf(outer: whole, inner: inner, selected: indivisible ? whole : overlap, old: old))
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
        storage.enumerateAttributes(in: scope, options: []) { attrs, sourceRun, _ in
            let run = NSRange(location: sourceRun.location-scope.location, length: sourceRun.length)
            guard attrs[syntaxKey] == nil && attrs[codeKey] == nil && attrs[hiddenKey] == nil else { return }
            if let href = attrs[.link] as? String {
                let label = ns.substring(with: run)
                if href == label || href == "https://" + label {
                    if !excluded.contains(run.location) { collect(run, run, indivisible: true) }
                    return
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
        var edits: [(NSRange, String)] = []
        for leaf in leaves where leaf.old != next {
            let selected = leaf.selected
            let middle = colored(ns.substring(with: selected), next)
            if let old = leaf.old {
                let prefix = NSRange(location: leaf.inner.location, length: selected.location-leaf.inner.location)
                let suffix = NSRange(location: NSMaxRange(selected), length: NSMaxRange(leaf.inner)-NSMaxRange(selected))
                edits.append((leaf.outer, colored(ns.substring(with: prefix), old) + middle + colored(ns.substring(with: suffix), old)))
            } else {
                edits.append((selected, middle))
            }
        }
        guard let first = edits.first, let last = edits.last else { return nil }
        var cursor = first.0.location, value = ""
        for (span, replacement) in edits {
            guard cursor <= span.location else { return nil }
            value += ns.substring(with: NSRange(location: cursor, length: span.location-cursor)) + replacement
            cursor = NSMaxRange(span)
        }
        return (NSRange(location: first.0.location+scope.location, length: NSMaxRange(last.0)-first.0.location), value)
    }
}
