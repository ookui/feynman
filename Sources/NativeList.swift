import Foundation

/// List operations use Markdown UTF-16 offsets throughout. Return a single splice
/// so the text view can undo both the edit and the ensuing numbering in one step.
enum NativeList {
    typealias Edit = (range: NSRange, value: String, selection: NSRange)
    private static let marker = try! NSRegularExpression(pattern: #"^([ \t]*)([-+*]|[0-9]{1,9}[.)])([ \t]+|$)"#)
    private static let task = try! NSRegularExpression(pattern: #"^\[[ xX]\](?:[ \t]+|$)"#)
    private static let fence = try! NSRegularExpression(pattern: #"(?m)^[ \t]*(?:[-+*] |[0-9]{1,9}[.)] )?(`{3,}|~{3,})([^\r\n]*)"#)
    private static let rule = try! NSRegularExpression(pattern: #"^[ \t]*(?:([-*_])[ \t]*)\1[ \t]*\1(?:[ \t]*\1)*[ \t]*$"#)
    private static func columns(_ raw: String) -> Int {
        raw.utf8.reduce(0) { $0 + ($1 == 9 ? 4 - $0 % 4 : 1) }
    }

    private static func inCode(_ text: NSString, until: Int) -> Bool {
        let prefix = NSRange(location: 0, length: until)
        guard text.range(of: "```", options: .literal, range: prefix).location != NSNotFound ||
              text.range(of: "~~~", options: .literal, range: prefix).location != NSNotFound else { return false }
        var opened: String?
        fence.enumerateMatches(in: text as String, range: prefix) { match, _, _ in
            guard let match else { return }
            let token = text.substring(with: match.range(at: 1))
            let suffix = text.substring(with: match.range(at: 2))
            if let start = opened {
                if token.hasPrefix(start), suffix.trimmingCharacters(in: .whitespaces).isEmpty { opened = nil }
            } else if token.first != "`" || !suffix.contains("`") { opened = token }
        }
        return opened != nil
    }

    private final class Line {
        let start, end, next, textAt: Int
        let indent: String
        var mark = "", gap = "", body: String
        var parent: Line?
        var moved = false, paragraph = false
        var width = 0, offset = 0, prefixLength = 0
        let originalWidth: Int
        var number: Int { Int(mark.dropLast()) ?? 1 }
        var box: Int { task.firstMatch(in: body, range: NSRange(location: 0, length: body.utf16.count))?.range.length ?? 0 }
        var blank: Bool { !paragraph && mark.isEmpty && body.isEmpty }
        var heading: Bool { !mark.isEmpty || paragraph }

        init(_ text: NSString, _ location: Int) {
            var a = 0, b = 0, c = 0
            text.getLineStart(&a, end: &b, contentsEnd: &c, for: NSRange(location: location, length: 0))
            start = a; next = b; end = c
            let raw = text.substring(with: NSRange(location: a, length: c-a))
            let span = NSRange(location: 0, length: c-a)
            let line = raw as NSString
            if let m = marker.firstMatch(in: raw, range: span), rule.firstMatch(in: raw, range: span) == nil {
                indent = line.substring(with: m.range(at: 1))
                mark = line.substring(with: m.range(at: 2))
                gap = line.substring(with: m.range(at: 3))
                textAt = a + m.range.length
                originalWidth = columns(indent + mark + gap)
            } else {
                indent = String(raw.prefix { $0 == " " || $0 == "\t" })
                textAt = a + indent.utf16.count
                originalWidth = columns(indent)
            }
            body = line.substring(from: textAt-a)
        }

        func descends(from ancestor: Line) -> Bool {
            var p = parent
            while let line = p {
                if line === ancestor { return true }
                p = line.parent
            }
            return false
        }
    }

    static func edit(_ text: NSString, selection: NSRange, command: String) -> Edit? {
        guard selection.location >= 0, selection.location <= text.length, selection.length >= 0,
              selection.length <= text.length - selection.location else { return nil }
        let start = selection.location, end = NSMaxRange(selection)
        // Almost every space or backspace is ordinary typing. In particular,
        // avoid scanning or copying the rest of a large one-line SVG block.
        if command == "space" {
            guard start > 0, [41,42,43,45,46].contains(text.character(at: start-1)) else { return nil }
        } else if command == "backspace" {
            guard start > 0, [9,32,41,42,43,45,46,93].contains(text.character(at: start-1)) else { return nil }
        }
        let first = Line(text, start)
        let style = ["paragraph.bullet": "-", "paragraph.ordered": "1.", "paragraph.task": "-"][command]
        if command == "space" || command == "backspace" {
            guard first.heading, start == end else { return nil }
            if command == "backspace", start != first.textAt, start != first.textAt + first.box { return nil }
            if command == "space", start != first.end || first.body.utf16.count > 10 { return nil }
        }
        guard style != nil || first.heading || (!first.indent.isEmpty && !first.blank) else { return nil }
        let last = selection.length == 0 ? first : Line(text, end-1)
        guard !inCode(text, until: first.start) else { return nil }
        // Older notes may contain several nested list markers on the same line.
        // Peel one level without changing the outer line's numbering.
        if command == "shiftTab", first.heading, start == end,
           let inner = marker.firstMatch(in: first.body, range: NSRange(location: 0, length: first.body.utf16.count)) {
            let nested = NSRange(location: first.textAt, length: inner.range.length)
            if start >= NSMaxRange(nested) {
                return (nested, "", NSRange(location: start-nested.length, length: 0))
            }
        }
        let lineBreak: String
        if first.next > first.end { lineBreak = text.substring(with: NSRange(location: first.end, length: first.next-first.end)) }
        else if first.start > 1 && text.character(at: first.start-2) == 13 { lineBreak = "\r\n" }
        else { lineBreak = "\n" }

        // Read just the adjacent list. Preserve blank lines and indented continuation
        // paragraphs, including the spaces used for an explicit Markdown line break.
        var before = [Line](), after = [Line]()
        var at = first.start
        while at > 0 {
            let line = Line(text, at-1)
            if !line.heading && !line.blank && line.indent.isEmpty { break }
            before.append(line)
            at = line.start
        }
        while before.last?.heading == false { before.removeLast() }
        at = first.next
        while at < text.length {
            let line = Line(text, at)
            if at > last.start && !line.heading && !line.blank && line.indent.isEmpty { break }
            after.append(line)
            at = line.next
        }
        while let row = after.last, row.blank, row.start > last.start { after.removeLast() }
        var rows = Array(before.reversed()) + [first] + after
        let a = before.count
        guard let b = rows.lastIndex(where: { $0.start == last.start }) else { return nil }
        let oldStart = rows[0].start, oldEnd = rows.last!.end
        var stack = [Line]()
        for row in rows where !row.blank {
            let indent = columns(row.indent)
            while let previous = stack.last, previous.originalWidth > indent { stack.removeLast() }
            row.parent = stack.last
            if row.heading { stack.append(row) }
            if row.start >= first.start && row.start <= last.start {
                guard indent < (row.parent?.originalWidth ?? 0) + 4 else { return nil }
            }
        }
        let head = first.heading ? first : first.parent
        guard style != nil || head != nil else { return nil }
        var anchor = first, focus = rows[b]
        var left = max(0, start - first.textAt), right = max(0, end - focus.textAt)
        var dirty = Set<ObjectIdentifier?>()
        func identify(_ row: Line?) -> ObjectIdentifier? { row.map(ObjectIdentifier.init) }
        func subtreeEnd(_ index: Int) -> Int {
            var i = index+1
            while i < rows.count && (rows[i].blank || rows[i].descends(from: rows[index])) { i += 1 }
            while i > index+1 && rows[i-1].blank { i -= 1 }
            return i
        }
        func caret(_ line: Line, _ offset: Int) { anchor = line; focus = line; left = offset; right = offset }
        func move(_ items: [Line], out: Bool) -> Bool {
            guard let item = items.first, let tail = items.last, let index = rows.firstIndex(where: { $0 === item }),
                  items.allSatisfy({ $0.parent === item.parent }) else { return false }
            let parent = item.parent
            let dest = out ? parent?.parent : rows[..<index].last { $0.heading && $0.parent === parent }
            if !out && dest == nil { return false }
            dirty.insert(identify(parent)); dirty.insert(identify(dest))
            if out, let parent, let tailIndex = rows.lastIndex(where: { $0 === tail }) {
                // Subsequent children still appear below the lifted item.
                for row in rows[subtreeEnd(tailIndex)...] {
                    if !row.blank && !row.descends(from: parent) { break }
                    if row.parent === parent { row.parent = tail; row.moved = true }
                }
            }
            for row in items {
                row.parent = dest
                row.moved = true
                if out, let parent {
                    row.mark = parent.mark
                    row.gap = parent.gap.isEmpty ? " " : parent.gap
                } else if out {
                    let length = row.box
                    if row === anchor { left = max(0, left-length) }
                    if row === focus { right = max(0, right-length) }
                    row.body = (row.body as NSString).substring(from: length)
                    row.mark = ""; row.gap = ""; row.paragraph = true
                } else if let delimiter = row.mark.last, delimiter == "." || delimiter == ")" {
                    row.mark = "1" + String(delimiter)
                }
            }
            return true
        }

        if let style {
            guard !rows[a...b].contains(where: { row in
                let value = row.body
                return value.hasPrefix("```") || value.hasPrefix("~~~")
            }) else { return nil }
            for row in rows[a...b] where !row.blank || a == b {
                let old = row.body, box = row.box
                let stripped = box > 0 ? (old as NSString).substring(from: box) :
                    old.replacingOccurrences(of: #"^(?:#{1,6}[ \t]+|>[ \t]*)"#, with: "", options: .regularExpression)
                row.body = (command == "paragraph.task" ? (box > 0 ? (old as NSString).substring(to: box) : "[ ] ") : "") + stripped
                row.mark = style; row.gap = " "
                dirty.insert(identify(row.parent))
                if row === first { left = max(0, left + row.body.utf16.count - old.utf16.count) }
            }
        } else if let head, let i = rows.firstIndex(where: { $0 === head }) {
            switch command {
            case "space":
                let body = first.body
                guard !body.isEmpty, let typed = marker.firstMatch(in: body, range: NSRange(location: 0, length: body.utf16.count)),
                      typed.range.length == body.utf16.count else { return nil }
                first.mark = (body as NSString).substring(with: typed.range(at: 2))
                first.gap = " "; first.body = ""
                dirty.insert(identify(first.parent))
                caret(first, 0)
            case "shiftEnter":
                guard a == b, start >= first.textAt else { return nil }
                let value = "  " + lineBreak + String(repeating: " ", count: head.originalWidth)
                return (selection, value, NSRange(location: start+value.utf16.count, length: 0))
            case "tab", "shiftTab":
                var selected = [Line]()
                for row in rows[i...b] where row.heading {
                    if let last = selected.last, row.descends(from: last) { continue }
                    selected.append(row)
                }
                if !move(selected, out: command == "shiftTab") { return (selection, text.substring(with: selection), selection) }
            case "backspace":
                if head.parent != nil || i == 0 {
                    _ = move([head], out: true)
                    caret(head, 0)
                } else if let previous = rows[..<i].lastIndex(where: { !$0.blank }) {
                    let line = rows[previous]
                    caret(line, line.body.utf16.count)
                    line.body += (head.body as NSString).substring(from: head.box)
                    for child in rows where child.parent === head {
                        child.parent = line.heading ? line : line.parent; child.moved = true
                    }
                    rows.removeSubrange((previous+1)...i)
                    dirty.insert(nil)
                }
            case "enter":
                guard start >= first.textAt, end <= focus.end else { return nil }
                let tail = (focus.body as NSString).substring(from: right)
                let taskBox = head.box > 0 ? "[ ] " : ""
                first.body = (first.body as NSString).substring(to: left)
                if a != b {
                    let removed = Set(rows[(a+1)...b].map(ObjectIdentifier.init))
                    rows.removeSubrange((a+1)...b)
                    for line in rows where line.parent.map({ removed.contains(ObjectIdentifier($0)) }) == true {
                        line.parent = head; line.moved = true
                    }
                }
                if first === head && (first.body as NSString).substring(from: first.box).trimmingCharacters(in: .whitespaces).isEmpty && tail.isEmpty {
                    _ = move([head], out: true)
                    caret(first, 0)
                } else {
                    let sibling = Line(text, head.start)
                    sibling.body = taskBox + tail; sibling.parent = head.parent; sibling.gap = " "
                    let insert = first === head && tail.isEmpty ? subtreeEnd(i) : a+1
                    if !tail.isEmpty || first !== head {
                        for row in rows[insert...] where row.parent === head { row.parent = sibling }
                    }
                    rows.insert(sibling, at: insert)
                    if (i > 0 && rows[i-1].blank) || (insert+1 < rows.count && rows[insert+1].blank) {
                        rows.insert(Line("" as NSString, 0), at: insert)
                    }
                    dirty.insert(identify(head.parent))
                    caret(sibling, taskBox.utf16.count)
                }
            default: return nil
            }
        }

        // Width changes (for example 9. → 10.) propagate to descendants and
        // continuation lines. Preserve existing padding whenever it still fits.
        var numbers: [ObjectIdentifier?: (Character, Int)] = [:]
        var output = ""
        var position = oldStart
        func newline() { output += lineBreak; position += lineBreak.utf16.count }
        for (index,row) in rows.enumerated() {
            let prior = index > 0 ? rows[index-1] : nil
            if prior != nil { newline() }
            if let prior, !prior.blank && !row.blank && (row.paragraph || prior.paragraph) { newline() }
            if row.paragraph && index == 0 && oldStart > 0 && Line(text,oldStart-1).blank == false { newline() }
            let parent = identify(row.parent)
            if let kind = row.mark.last, kind == "." || kind == ")" {
                let previous = numbers[parent]
                let n = min(999999999, previous.flatMap { $0.0 == kind ? $0.1+1 : nil } ?? row.number)
                numbers[parent] = (kind, n)
                if dirty.contains(parent) { row.mark = String(n) + String(kind) }
            } else if !row.blank { numbers[parent] = nil }
            let shift = row.parent.map { $0.width - $0.originalWidth } ?? 0
            let indent = row.moved ? row.parent?.width ?? 0 : max(0, columns(row.indent) + shift)
            let padding = row.blank || columns(row.indent) == indent ? row.indent : String(repeating: " ", count: indent)
            if row.mark == "-" && row.body.isEmpty && row.parent != nil && row.parent === prior { newline() }
            let prefix = padding + row.mark + row.gap
            row.width = columns(prefix)
            row.prefixLength = prefix.utf16.count
            output += prefix
            row.offset = position + row.prefixLength
            output += row.body
            position = row.offset + row.body.utf16.count
        }
        if let last = rows.last, last.paragraph, oldEnd < text.length, last.next < text.length,
           !Line(text, last.next).blank { newline() }

        // Give TextKit only the changed slice. This keeps unchanged siblings
        // out of the undo journal and limits invalidation in very long lists.
        let replacement = output as NSString
        var from = 0, to = oldEnd-oldStart, newTo = replacement.length
        while from < min(to,newTo), text.character(at: oldStart+from) == replacement.character(at: from) { from += 1 }
        while from < to, from < newTo, text.character(at: oldStart+to-1) == replacement.character(at: newTo-1) {
            to -= 1
            newTo -= 1
        }
        if from > 0, from < replacement.length, (0xDC00...0xDFFF).contains(replacement.character(at: from)) { from -= 1 }
        if newTo < replacement.length, (0xDC00...0xDFFF).contains(replacement.character(at: newTo)) { to += 1; newTo += 1 }
        let range = NSRange(location: oldStart+from, length: to-from)
        let value = replacement.substring(with: NSRange(location: from, length: newTo-from))
        if style != nil && selection.length > 0 {
            let begin = anchor.offset - anchor.prefixLength, finish = focus.offset + focus.body.utf16.count
            return (range, value, NSRange(location: begin, length: max(0, finish-begin)))
        }
        let begin = anchor.offset + left, finish = focus.offset + right
        return (range, value, NSRange(location: begin, length: selection.length == 0 ? 0 : max(0, finish-begin)))
    }
}
