import AppKit

extension NativeMarkdown {
    static let mediaKey = NSAttributedString.Key("FeynmanMediaSource")
    /// Piecewise offsets avoid a per-character index for large reports. At a
    /// delimiter, a selection starts on the right but ends on the left.
    struct Projection {
        fileprivate struct Run {
            var offset: Int
            var source: NSRange
            var end: Int { offset + source.length }
        }
        fileprivate struct Heading {
            let start: Int
            let level: Int
            var name: String = ""
            var end: Int = 0
        }
        let text: String
        fileprivate let runs: [Run]
        fileprivate let headings: [Heading]
        fileprivate let span: NSRange
        fileprivate var count: Int { runs.last?.end ?? 0 }

        private func lowerBound(_ predicate: (Run) -> Bool) -> Int {
            var left = 0, right = runs.count
            while left < right {
                let middle = (left + right) / 2
                if predicate(runs[middle]) { right = middle } else { left = middle + 1 }
            }
            return left
        }

        private func source(_ p: Int, end: Bool) -> Int {
            guard let last = runs.last else { return span.location }
            let idx = lowerBound { end ? $0.end >= p : $0.end > p }
            if idx == runs.count { return NSMaxRange(last.source) }
            let run = runs[idx]
            return run.source.location + max(0, p - run.offset)
        }

        private func visible(_ p: Int) -> Int {
            let idx = lowerBound { NSMaxRange($0.source) > p }
            guard idx < runs.count else { return count }
            let run = runs[idx]
            return run.offset + max(0, p - run.source.location)
        }

        func sourceRange(_ visible: NSRange) -> NSRange {
            guard visible.location != NSNotFound else { return NSRange(location: NSNotFound, length: 0) }
            let from = source(visible.location, end: false)
            let until = source(NSMaxRange(visible), end: true)
            return NSRange(location: from, length: max(0, until-from))
        }

        func visibleRange(_ source: NSRange) -> NSRange {
            guard source.location != NSNotFound else { return NSRange(location: NSNotFound, length: 0) }
            let from = visible(source.location), until = visible(NSMaxRange(source))
            return NSRange(location: from, length: max(0, until-from))
        }

        func section(at sourceOffset: Int) -> String {
            let pos = visible(sourceOffset)
            return headings.last(where: { $0.start <= pos && $0.end > pos })?.name ?? ""
        }

        /// An old selection is usable only when the quote or its context is
        /// unique within the section. Do not silently pick the first duplicate.
        func locate(quote: String, prefix: String, suffix: String, section: String = "") -> NSRange? {
            guard !quote.isEmpty else { return nil }
            let ns = text as NSString
            let pre = prefix.utf16.count, post = suffix.utf16.count
            let key = section.split(separator: " ", maxSplits: 1).first.map(String.init) ?? ""
            let question = key.hasPrefix("Q") && Int(key.dropFirst()) != nil ?
                headings.first(where: { $0.level == 2 && $0.name.hasPrefix(key + " ") }) : nil
            if let question, quote == section && ((prefix.isEmpty && suffix.isEmpty) || question.name != quote) {
                return sourceRange(NSRange(location: question.start, length: question.name.utf16.count))
            }
            let scopes = question.map { [$0] } ?? headings.filter { $0.name == section }
            if !section.isEmpty && scopes.isEmpty { return nil }
            var candidate: NSRange?, contextual: NSRange?
            var duplicate = false
            var from = 0
            while from < ns.length {
                let match = ns.range(of: quote, options: .literal, range: NSRange(location: from, length: ns.length-from))
                guard match.location != NSNotFound else { break }
                from = NSMaxRange(match)
                if !section.isEmpty && !scopes.contains(where: { $0.start <= match.location && $0.end >= from }) { continue }
                if candidate != nil { duplicate = true }
                candidate = match
                if match.location >= pre && from+post <= ns.length,
                   ns.substring(with: NSRange(location: match.location-pre, length: pre)) == prefix,
                   ns.substring(with: NSRange(location: from, length: post)) == suffix {
                    if contextual != nil { return nil }
                    contextual = match
                }
            }
            return (contextual ?? (duplicate ? nil : candidate)).map { sourceRange($0) }
        }
    }

    static func projection(_ storage: NSAttributedString, range: NSRange? = nil) -> Projection {
        let all = NSRange(location: 0, length: storage.length)
        let scope = range.map { NSIntersectionRange($0, all) } ?? all
        let source = (storage as? NSMutableAttributedString)?.mutableString ?? (storage.string as NSString)
        let result = NSMutableString()
        var headings: [Projection.Heading] = []
        var runs: [Projection.Run] = []
        var separator: (String, Int)?
        var lineStart = true
        func append(_ value: String, at offset: Int) {
            guard !value.isEmpty else { return }
            let n = result.length
            result.append(value)
            if let last = runs.last, NSMaxRange(last.source) == offset {
                runs[runs.count-1].source.length += result.length-n
            } else {
                runs.append(.init(offset: n, source: NSRange(location: offset, length: result.length-n)))
            }
        }
        if scope.length > 0 {
            storage.enumerateAttributes(in: scope, options: [.longestEffectiveRangeNotRequired]) { attrs, run, _ in
                guard attrs[mediaKey] == nil else { return }
                if attrs[breakKey] != nil { separator = ("\n", run.location) }
                if attrs[tabKey] != nil && separator == nil { separator = ("\t", run.location) }
                guard attrs[hiddenKey] == nil, attrs[syntaxKey] == nil else { return }
                var cursor = run.location
                let limit = NSMaxRange(run)
                while cursor < limit {
                    let rest = NSRange(location: cursor, length: limit-cursor)
                    let newline = source.rangeOfCharacter(from: .newlines, options: [], range: rest)
                    let end = newline.location == NSNotFound ? limit : newline.location
                    if end > cursor {
                        if let (s, pos) = separator, result.length > 0 { append(s, at: pos) }
                        separator = nil
                        if lineStart, let level = attrs[headingKey] as? Int {
                            headings.append(Projection.Heading(start: result.length, level: level))
                        }
                        lineStart = false
                        append(source.substring(with: NSRange(location: cursor, length: end-cursor)), at: cursor)
                    }
                    if end == limit { break }
                    if separator?.0 != "\n" { separator = ("\n", end) }
                    lineStart = true
                    cursor = NSMaxRange(newline)
                }
            }
        }
        var parents: [Int] = []
        for index in headings.indices {
            let current = headings[index]
            while let last = parents.last, headings[last].level >= current.level {
                headings[last].end = current.start
                parents.removeLast()
            }
            parents.append(index)
            let rest = NSRange(location: current.start, length: result.length-current.start)
            let end = result.range(of: "\n", options: [], range: rest).location
            headings[index].name = result.substring(with: NSRange(location: current.start, length: min(end, result.length)-current.start))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            headings[index].end = result.length
        }
        return Projection(text: result as String, runs: runs, headings: headings, span: scope)
    }
}
