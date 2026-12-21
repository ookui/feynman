import Foundation

/// Only supply missing separators at an edit boundary. Never normalize the
/// surrounding document or the inside of a pasted Markdown fragment.
enum MarkdownSpacing {
    static func separator(_ left: String, _ right: String, breaks: Int = 2) -> String {
        guard !left.isEmpty, !right.isEmpty, breaks > 0 else { return "" }
        let before = left.reversed().prefix(breaks).prefix(while: \.isNewline).count
        let after = right.prefix(breaks).prefix(while: \.isNewline).count
        return String(repeating: "\n", count: max(0, breaks - before - after))
    }

    static func appending(_ block: String, to body: String) -> String {
        body + separator(body, block) + block
    }

    static func memo(_ body: String, appending reference: String) -> String {
        guard !reference.isEmpty else { return body }
        return appending(reference, to: body) + (reference.last?.isNewline == true ? "" : "\n")
    }

    /// AppKit selections are UTF-16 offsets. Four units cover two CRLF pairs.
    private static func edges(of range: NSRange, in text: NSString) -> (String, String) {
        let a = range.location, b = NSMaxRange(range)
        return (text.substring(with: NSRange(location: max(0, a-4), length: min(4, a))),
                text.substring(with: NSRange(location: b, length: min(4, text.length-b))))
    }

    static func insertion(_ block: String, in text: NSString, replacing range: NSRange,
                          before: Int = 2, after: Int = 2) -> (value: String, start: Int) {
        let (left, right) = edges(of: range, in: text)
        let prefix = separator(left, block, breaks: before)
        let suffix = separator(block, right, breaks: after)
        return (prefix + block + suffix, range.location + prefix.utf16.count)
    }

    /// Removing a standalone figure/table brings two paragraph separators
    /// together. Consume only their overlap, at most one standard separator.
    static func removal(of block: NSRange, in text: NSString) -> NSRange {
        let a = block.location, b = NSMaxRange(block)
        let (left, right) = edges(of: block, in: text)
        let prior = left.reversed().prefix(2).prefix(while: \.isNewline)
        let next = right.prefix(2).prefix(while: \.isNewline)
        if b + next.utf16.count == text.length {
            // Keep a writable final line after the preceding paragraph or image.
            let start = a - String(prior.dropLast()).utf16.count
            return NSRange(location: start, length: text.length - start)
        }
        let count = a == 0 ? 2 : prior.count
        return NSRange(location: a, length: block.length + next.prefix(count).utf16.count)
    }
}
