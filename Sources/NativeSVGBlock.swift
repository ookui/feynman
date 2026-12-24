import Foundation

/// Locate one complete SVG without treating the next figure's closing tag
/// as the end of an unfinished one. All positions stay in TextKit UTF-16.
enum NativeSVGBlock {
    private static let token = try! NSRegularExpression(pattern:
        #"(?s)<!--.*?-->|<!\[CDATA\[.*?\]\]>|<\?.*?\?>|<(/?)svg(?=[\s/>])(?:[^"'<>]++|"[^"]*"|'[^']*')*>"#)
    private static let layout = try! NSRegularExpression(pattern:
        #"^(?:\{width=\d+\})?(?:\{align=(?:left|right|center)\})?(?:\#(ImageMetadata.pattern))?[ \t]*$"#)

    static func range(in value: String, storage: NSAttributedString, prefix: NSRange) -> NSRange? {
        guard storage.attribute(NativeMarkdown.codeKey, at: prefix.location, effectiveRange: nil) == nil else { return nil }
        let source = value as NSString
        let start = NSMaxRange(prefix) - 4 // '<svg', following the Markdown indent
        var depth = 0
        var result: NSRange?
        let scan = NSRange(location: start, length: source.length - start)
        token.enumerateMatches(in: value, range: scan) { match, _, stop in
            guard let match else { return }
            if depth == 0 && match.range.location != start { stop.pointee = true; return }
            let slash = match.range(at: 1)
            guard slash.location != NSNotFound else { return } // comment, CDATA or processing instruction
            let end = NSMaxRange(match.range)
            if slash.length > 0 { depth -= 1 }
            else if source.character(at: end - 2) != 47 { depth += 1 }
            guard depth <= 0 else { return }
            stop.pointee = true
            var lineEnd = 0
            source.getLineStart(nil, end: nil, contentsEnd: &lineEnd, for: NSRange(location: end - 1, length: 0))
            let suffix = source.substring(with: NSRange(location: end, length: lineEnd - end))
            guard layout.firstMatch(in: suffix, range: NSRange(location: 0, length: lineEnd - end)) != nil else { return }
            let xml = source.substring(with: NSRange(location: start, length: end - start))
            // A malformed figure has no authority to hide or replace any part of the note.
            guard !xml.contains("<!ENTITY"), !xml.contains("<!DOCTYPE") else { return }
            let parser = XMLParser(data: Data(xml.utf8))
            parser.shouldResolveExternalEntities = false
            parser.shouldProcessNamespaces = true
            let validator = Root()
            parser.delegate = validator
            guard parser.parse(), parser.parserError == nil, validator.valid == true else { return }
            result = NSRange(location: prefix.location, length: lineEnd - prefix.location)
        }
        return result
    }

    private final class Root: NSObject, XMLParserDelegate {
        var valid: Bool?
        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes attributeDict: [String: String]) {
            guard valid == nil else { return }
            valid = elementName == "svg" && ((namespaceURI ?? "").isEmpty || namespaceURI == "http://www.w3.org/2000/svg")
        }
    }
}
