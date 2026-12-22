import AppKit
import ImageIO
import UniformTypeIdentifiers

class NoteTextView: NSTextView {
    var noteURL: URL?
    var onPasteError: ((Error) -> Void)?

    override func paste(_ sender: Any?) {
        if !pasteMarkdown(from: .general) { super.paste(sender) }
    }
    @discardableResult func pasteMarkdown(from board: NSPasteboard) -> Bool {
        guard let noteURL else { return false }
        do {
            let text = string as NSString
            let range = selectedRange()
            let selection = text.substring(with: range)
            let inCode = range.location < text.length &&
                textStorage?.attribute(NativeMarkdown.codeKey, at: range.location, effectiveRange: nil) != nil
            if let markdown = try NotePaste.markdown(from: board, beside: noteURL, selection: selection, inCode: inCode) {
                let attachments = board.availableType(from: [.fileURL, .png, .tiff, .html, NotePaste.svgType, NotePaste.noteMarkdown]) != nil
                let value = inCode ? markdown : NotePaste.insertion(markdown, in: text, replacing: range, media: attachments)
                insertText(value, replacementRange: range)
                return true
            }
            return false
        } catch { onPasteError?(error); return true }
    }
}

enum NotePaste {
    static let noteMarkdown = NSPasteboard.PasteboardType("app.feynman.markdown-selection")
    static let tableMarkdown = NSPasteboard.PasteboardType("app.feynman.markdown-table")
    static let tableCells = NSPasteboard.PasteboardType("app.feynman.table-cells")
    static let svgType = NSPasteboard.PasteboardType(UTType.svg.identifier)
    private static let tableDivider = #"^ *\|? *:?-+:? *(?:\| *:?-+:? *)*\|? *$"#

    static func isTableBlock(_ block: String?) -> Bool {
        guard let block, block.contains("|") else { return false }
        let lines = block.split(separator: "\n", maxSplits: 2, omittingEmptySubsequences: false)
        return lines.count >= 2 && lines[1].range(of: tableDivider, options: .regularExpression) != nil
    }

    static func insertion(_ markdown: String, in text: NSString, replacing range: NSRange, media: Bool) -> String {
        let blocks = markdown.components(separatedBy: "\n\n")
        func spacing(_ block: String?, first: Bool) -> Int {
            if isTableBlock(block) { return 2 }
            guard media, let block else { return 0 }
            let lines = block.split(separator: "\n", omittingEmptySubsequences: false)
            guard let edge = first ? lines.first : lines.last else { return 0 }
            let line = edge.trimmingCharacters(in:.whitespaces)
            guard
                  line.hasPrefix("![") || line.hasPrefix("<img ") || line.hasPrefix("<video "),
                  NativeMediaSource(line).src != nil else { return 0 }
            // Existing single line breaks already isolate a figure. Leave
            // them untouched, including when replacing the figure in place.
            let index = first ? range.location - 1 : NSMaxRange(range)
            if index >= 0, index < text.length, [10, 13].contains(text.character(at: index)) { return 0 }
            return 2
        }
        let before = spacing(blocks.first, first: true), after = spacing(blocks.last, first: false)
        guard before > 0 || after > 0 else { return markdown }
        return MarkdownSpacing.insertion(markdown, in: text, replacing: range, before: before, after: after).value
    }

    static func originalMedia(from items: [NSPasteboardItem], beside note: URL) throws -> String? {
        // Finder can advertise both the file and a preview on the same item.
        let images = try items.compactMap { item -> String? in
            if let value = item.string(forType: .fileURL) ?? item.string(forType: .URL),
               let file = URL(string: value), file.isFileURL {
                if file.pathExtension.lowercased() == "svg" || UTType(filenameExtension: file.pathExtension)?.conforms(to: .image) == true {
                    return try storeImage(Data(contentsOf: file), name: file.lastPathComponent, note: note)
                }
                return try PageAttachment.insert(file, name: file.lastPathComponent, beside: note)
            }
            for type in item.types {
                guard let movie = UTType(type.rawValue) ?? UTType(mimeType: type.rawValue),
                      let ext = movie.preferredFilenameExtension, NoteVideo.mime(ext) != nil,
                      let bytes = item.data(forType: type), !bytes.isEmpty else { continue }
                let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                defer { try? fm.removeItem(at: temp) }
                try bytes.write(to: temp, options: .withoutOverwriting)
                return try PageAttachment.insert(temp, name: "视频." + ext, beside: note)
            }
            for type in [svgType, .init("image/svg+xml")] where item.types.contains(type) {
                if let bytes = item.data(forType: type) { return try storeImage(bytes, name: "图片.svg", note: note) }
            }
            return nil
        }
        return images.isEmpty ? nil : images.joined(separator: images.contains { $0.hasPrefix("<video ") } ? "\n\n" : "\n")
    }

    struct WebImage {
        let data: Data
        let mime: String

        init?(dataURL: String) {
            guard dataURL.lowercased().hasPrefix("data:image/"), let comma = dataURL.firstIndex(of: ",") else { return nil }
            let fields = dataURL[..<comma].dropFirst(5).lowercased().split(separator: ";")
            guard let type = fields.first else { return nil }
            mime = String(type)
            let payload = dataURL[dataURL.index(after: comma)...]
            if fields.contains("base64"), let decoded = Data(base64Encoded: String(payload), options: .ignoreUnknownCharacters) {
                data = decoded
            } else if mime == "image/svg+xml", !fields.contains("base64"), let xml = payload.removingPercentEncoding {
                data = Data(xml.utf8)
            } else { return nil }
        }

        init?(resource: [String: Any]) {
            guard let type = resource["WebResourceMIMEType"] as? String, type.lowercased().hasPrefix("image/"),
                  let bytes = resource["WebResourceData"] as? Data else { return nil }
            mime = type
            data = bytes
        }
    }

    private static func svgBytes(_ element: XMLElement) -> Data {
        let root = element.copy() as! XMLElement
        if root.namespace(forPrefix: "") == nil {
            root.addNamespace(XMLNode.namespace(withName: "", stringValue: "http://www.w3.org/2000/svg") as! XMLNode)
        }
        return Data(root.xmlString.utf8)
    }

    private static func webArchiveMarkdown(_ board: NSPasteboard, note: URL) throws -> String? {
        for type in ["com.apple.webarchive", "Apple Web Archive pasteboard type"] {
            guard let archive = board.propertyList(forType: .init(type)) as? [String: Any],
                  let main = archive["WebMainResource"] as? [String: Any] else { continue }
            if let image = WebImage(resource: main) {
                return try storeImage(image.data, name: "图片", note: note, mime: image.mime)
            }
            guard let data = main["WebResourceData"] as? Data, let html = String(data: data, encoding: .utf8),
                  let resources = archive["WebSubresources"] as? [[String: Any]] else { continue }
            var images: [String: WebImage] = [:]
            for resource in resources {
                if let url = resource["WebResourceURL"] as? String, let image = WebImage(resource: resource) {
                    images[url] = image
                }
            }
            if !images.isEmpty {
                let base = (main["WebResourceURL"] as? String).flatMap { URL(string: $0) }
                if let value = try htmlMarkdown(html, beside: note, archivedImages: images, baseURL: base) { return value }
            }
        }
        return nil
    }

    static func markdown(from board: NSPasteboard, beside note: URL, selection: String = "", htmlFallback: String? = nil,
                         plainFallback: String? = nil, inCode: Bool = false) throws -> String? {
        if let text = board.string(forType: noteMarkdown) {
            if !inCode, let data = board.data(forType: NoteImageClipboard.type) {
                return try NoteImageClipboard.paste(data, markdown:text, beside:note)
            }
            return text
        }
        if let table = board.string(forType: tableMarkdown) { return table }
        if let images = try originalMedia(from: board.pasteboardItems ?? [], beside: note) { return images }
        if let archived = try webArchiveMarkdown(board, note: note) { return archived }
        let plain = board.string(forType: .string) ?? plainFallback
        if let value = plain?.clean {
            if let image = WebImage(dataURL: value) { return try storeImage(image.data, name: "图片", note: note, mime: image.mime) }
            if value.hasPrefix("<svg") || value.hasPrefix("<?xml"),
               let root = (try? XMLDocument(xmlString: value, options: [.nodeLoadExternalEntitiesNever]))?.rootElement(),
               root.localName == "svg" {
                let bytes = root.namespace(forPrefix: "") == nil ? svgBytes(root) : Data(value.utf8)
                return try storeImage(bytes, name: "图片.svg", note: note)
            }
        }
        if let html = board.string(forType: .html) ?? htmlFallback, !html.isEmpty {
            let bitmapType = board.types?.first(where: isImageType)
            if let value = try htmlMarkdown(html, beside: note, plain: plain, selection: selection, bitmap: { bitmapType.flatMap { board.data(forType: $0) } }) { return value }
        }
        for type in board.types ?? [] {
            if isImageType(type), let data = board.data(forType: type) {
                return try storeImage(data, name: "图片", note: note)
            }
        }
        if let pairs = board.propertyList(forType: .init(DroppedReference.safariLinks)) as? [[String]], pairs.count == 2 {
            let links = pairs[0].enumerated().compactMap { index, url -> String? in
                guard MaterialLinks.isWeb(url) else { return nil }
                let title = pairs[1].indices.contains(index) ? pairs[1][index] : url
                return link(selection.isEmpty || pairs[0].count > 1 ? title : selection, url)
            }
            if !links.isEmpty { return links.joined(separator: "\n") }
        }
        if let url = board.string(forType: .URL), MaterialLinks.isWeb(url) {
            return link(selection.isEmpty ? board.string(forType: .init("public.url-name")) ?? url : selection, url)
        }
        if let data = board.data(forType: .rtf),
           let rich = NSAttributedString(rtf: data, documentAttributes: nil) {
            if let table = richTable(rich) { return table }
            var result = ""
            rich.enumerateAttribute(.link, in: NSRange(location: 0, length: rich.length)) { value, range, _ in
                let label = (rich.string as NSString).substring(with: range)
                let href = (value as? URL)?.absoluteString ?? value as? String
                result += href.map { link(label, $0) } ?? label
            }
            if result != rich.string { return tabularText(result) ?? result }
        }
        return plain.map { tabularText($0) ?? plainMarkdown($0, selection: selection) }
    }

    // A block requests space at a boundary. Its neighbour can share the same
    // separator, including any line endings already supplied by rich text.
    // Never search/replace the fragment itself (e.g. code or explicit breaks).
    private struct PasteText {
        var text = ""
        var pending = 0

        mutating func append(_ value: String, spacing: Int = 0) {
            guard !value.isEmpty else { return }
            // Count an entire run of explicit <br> elements or empty RTF
            // paragraphs before deciding whether anything is missing.
            if pending > 0, spacing == 0, value.allSatisfy(\.isNewline) {
                text += value
                return
            }
            let needed = spacing > 0 ? spacing : pending
            if needed > 0 { text += MarkdownSpacing.separator(text, value, breaks: needed) }
            text += value
            pending = spacing
        }
    }

    // Decode the AppKit table blocks directly. Exporting RTF through an
    // HTML document writer would load a browser framework just to paste cells.
    static func richTable(_ text: NSAttributedString) -> String? {
        var result = PasteText(), rows = [[String]](), cursor = 0
        var table: NSTextTable?
        let source = text.string as NSString
        func flush() {
            if let grid = markdownTable(rows) { result.append(grid, spacing: 2) }
            rows = []
            table = nil
        }
        var found = false
        while cursor < text.length {
            let r = source.paragraphRange(for: NSRange(location:cursor,length:0))
            let style = text.attribute(.paragraphStyle,at:cursor,effectiveRange:nil) as? NSParagraphStyle
            let value = NSMutableString()
            text.enumerateAttribute(.link,in:r) { destination, span, _ in
                let label = source.substring(with: span)
                let href = (destination as? URL)?.absoluteString ?? destination as? String
                value.append(href.map { link(label, $0) } ?? label)
            }
            if let cell = style?.textBlocks.first(where: { $0 is NSTextTableBlock }) as? NSTextTableBlock {
                if table !== cell.table { flush(); table = cell.table }
                let row = cell.startingRow, col = cell.startingColumn
                guard row >= 0, row < 10000, col >= 0, col < 1000 else { return nil }
                found = true
                while rows.count <= row { rows.append([]) }
                while rows[row].count <= col { rows[row].append("") }
                if !rows[row][col].isEmpty { rows[row][col] += "<br>" }
                rows[row][col] += (value as String).clean
            } else {
                if table != nil { flush() }
                result.append(value as String)
            }
            cursor = NSMaxRange(r)
        }
        flush()
        return found ? result.text.clean : nil
    }

    private static func isImageType(_ type: NSPasteboard.PasteboardType) -> Bool {
        type == .png || type == .tiff || type.rawValue.hasPrefix("image/") || UTType(type.rawValue)?.conforms(to: .image) == true
    }

    private static func htmlMarkdown(_ html: String, beside note: URL, plain: String? = nil,
                                     selection: String = "", bitmap: () -> Data? = { nil },
                                     archivedImages: [String: WebImage] = [:], baseURL: URL? = nil) throws -> String? {
        // HTML Tidy drops inline SVG. Preserve its case-sensitive geometry and paint definitions
        // before converting the surrounding HTML to Markdown.
        var markup = html
        if html.contains("<svg"), let fragment = try? XMLDocument(xmlString: "<div>" + html + "</div>",
                options: [.documentTidyXML, .nodeLoadExternalEntitiesNever]),
           let elements = try? fragment.nodes(forXPath: "//*[local-name()='svg' and not(ancestor::*[local-name()='svg'])]") {
            for case let svg as XMLElement in elements {
                guard let parent = svg.parent as? XMLElement else { continue }
                let img = XMLElement(name: "img")
                img.setAttributesWith(["alt": svg.attribute(forName: "aria-label")?.stringValue ?? "图片",
                                       "src": "data:image/svg+xml;base64," + svgBytes(svg).base64EncodedString()])
                parent.replaceChild(at: svg.index, with: img)
            }
            if !elements.isEmpty { markup = fragment.rootElement()?.xmlString ?? html }
        }
        guard let document = try? XMLDocument(xmlString: markup, options: [.documentTidyHTML, .nodeLoadExternalEntitiesNever]),
              let root = document.rootElement() else { return nil }
        // XPath on a detached XMLNode silently loses its document context.
        return try withExtendedLifetime(document) {
            let body = (try? root.nodes(forXPath: "//body").first) ?? root
            let base = (try? root.nodes(forXPath: "//base/@href").first?.stringValue).flatMap { URL(string: $0) } ?? baseURL
            let images = (try? body.nodes(forXPath: ".//img")) as? [XMLElement] ?? []
            for img in images {
                guard let src = img.attribute(forName: "src"), let url = src.stringValue,
                      let image = archivedImages[url] ?? archivedImages[URL(string: url, relativeTo: base)?.absoluteString ?? url] else { continue }
                src.stringValue = "data:" + image.mime + ";base64," + image.data.base64EncodedString()
            }
            if images.count == 1, let src = images[0].attribute(forName: "src"),
               src.stringValue?.lowercased().hasPrefix("data:image/") != true, let data = bitmap() {
                // Clipboards can carry a bitmap alongside a private preview URL and a caption.
                // ImageIO identifies the actual format from the bytes.
                src.stringValue = "data:image/unknown;base64," + data.base64EncodedString()
            }
            // Some copy buttons wrap plain Markdown or tabular text in a rich-text span.
            if images.isEmpty, let plain, (try? body.nodes(forXPath: "descendant-or-self::table | descendant-or-self::pre | descendant-or-self::code | descendant-or-self::ul | descendant-or-self::ol").isEmpty) == true {
                if let table = tabularText(plain) { return table }
                if plain.components(separatedBy: "\n\n").contains(where: { isTableBlock($0) }) {
                    return plainMarkdown(plain, selection: selection)
                }
            }
            let value = try convert(body, base: base, note: note).clean
            return value.isEmpty ? nil : value
        }
    }

    private static func label(_ value: String) -> String {
        value.replacingOccurrences(of: #"([\\\[\]])"#, with: #"\\$1"#, options: .regularExpression)
    }
    private static func destination(_ value: String) -> String {
        value.replacingOccurrences(of: " ", with: "%20").replacingOccurrences(of: "(", with: "%28")
            .replacingOccurrences(of: ")", with: "%29").replacingOccurrences(of: "<", with: "%3C")
            .replacingOccurrences(of: ">", with: "%3E")
    }
    static func link(_ name: String, _ href: String) -> String { "[" + label(name) + "](" + destination(href) + ")" }

    static func imageMarkdown(_ name: String, _ href: String) -> String { "!" + link(name, href) }

    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
    private static let markup = try! NSRegularExpression(pattern: [
        #"(?ms)^ {0,3}(`{3,}|~{3,})[^\n]*\n.*?(?:^ {0,3}\1[ \t]*(?:\n|$)|\z)"#,
        #"`+[^`\n]*`+"#,
        #"!?\[(?:\\.|[^\]\n])*\]\((?:\\.|[^()\n]|\([^()\n]*\))*\)"#,
        #"<[^>\n]+>"#,
        #"(?m)^ {0,3}\[[^\]\n]+\]:[^\n]*"#
    ].joined(separator: "|"))
    static func plainMarkdown(_ text: String, selection: String) -> String {
        let range = NSRange(text.startIndex..., in: text)
        let protected = markup.matches(in: text, range: range)
        let output = NSMutableString(string: text)
        for match in (detector?.matches(in: text, range: range) ?? []).reversed() {
            let value = (text as NSString).substring(with: match.range)
            guard MaterialLinks.isWeb(value), !protected.contains(where: { NSIntersectionRange($0.range, match.range).length > 0 }) else { continue }
            output.replaceCharacters(in: match.range, with: link(match.range == range && !selection.isEmpty ? selection : value, value))
        }
        return output as String
    }

    private static func markdownTable(_ rows: [[String]]) -> String? {
        guard let columns = rows.map(\.count).max(), columns > 0 else { return nil }
        func row(_ values: [String]) -> String {
            let cells = values.map { value in
                let text = value.clean.replacingOccurrences(of: #"\s*\n\s*"#, with: "<br>", options: .regularExpression)
                var escaped = ""
                var slash = false
                for character in text {
                    if character == "|", !slash { escaped.append("\\") }
                    escaped.append(character)
                    slash = character == "\\" && !slash
                }
                return escaped
            }
            return "| " + (cells + Array(repeating: "", count: columns - cells.count)).joined(separator: " | ") + " |"
        }
        var lines = rows.map(row)
        lines.insert(row(Array(repeating: "---", count: columns)), at: 1)
        return lines.joined(separator: "\n")
    }

    // Only infer a table from plain text when tabs identify the same columns in multiple rows.
    private static func tabularText(_ text: String) -> String? {
        guard text.contains("\t"), !text.contains("```"), !text.contains("~~~") else { return nil }
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var input = normalized.makeIterator()
        var next = input.next()
        var quoted = false
        var field = ""
        var fields: [String] = []
        var rows: [[String]] = []
        while let ch = next {
            next = input.next()
            switch ch {
            case "\"" where quoted && next == "\"":
                field.append(ch)
                next = input.next()
            case "\"" where quoted || field.isEmpty: quoted.toggle()
            case "\t" where !quoted: fields.append(field); field = ""
            case "\n" where !quoted:
                fields.append(field)
                rows.append(fields)
                fields = []
                field = ""
            default: field.append(ch)
            }
        }
        guard !quoted else { return nil }
        if !field.isEmpty || !fields.isEmpty { rows.append(fields + [field]) }
        guard rows.count > 1, let columns = rows.first?.count, columns > 1,
              rows.allSatisfy({ $0.count == columns }) else { return nil }
        return markdownTable(rows.map { $0.map { plainMarkdown($0, selection: "") } })
    }

    private static func convertTable(_ table: XMLElement, base: URL?, note: URL) throws -> String {
        let elements = try table.nodes(forXPath: "./tr | ./thead/tr | ./tbody/tr | ./tfoot/tr")
        var occupiedUntil: [Int: Int] = [:]
        var rows: [[String]] = []
        for (index, element) in elements.enumerated() {
            var row: [String] = []
            for case let cell as XMLElement in try element.nodes(forXPath: "./td | ./th") {
                while occupiedUntil[row.count, default: 0] > index { row.append("") }
                let column = row.count
                let content = try convertChildren(cell, base: base, note: note)
                row.append(content)
                let width = min(1000, max(1, Int(cell.attribute(forName: "colspan")?.stringValue ?? "") ?? 1))
                let height = min(elements.count - index, max(1, Int(cell.attribute(forName: "rowspan")?.stringValue ?? "") ?? 1))
                row += Array(repeating: "", count: width - 1)
                if height > 1 { for c in column..<(column + width) { occupiedUntil[c] = index + height } }
            }
            rows.append(row)
        }
        let caption = try table.nodes(forXPath: "./caption").map { try convert($0, base: base, note: note).clean }
        return (caption + [markdownTable(rows)].compactMap { $0 }).filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    private static func convertChildren(_ parent: XMLElement, base: URL?, note: URL) throws -> String {
        var result = PasteText()
        for child in parent.children ?? [] {
            let value = try convert(child, base: base, note: note)
            // Ignore indentation between elements, but keep spaces between inline runs.
            if result.pending > 0, value == " " { continue }
            let spacing: Int
            switch child.name?.lowercased() {
            case "ul", "ol": spacing = parent.name?.lowercased() == "li" ? 1 : 2
            case "p", "div", "section", "article", "figure", "figcaption", "table", "blockquote", "pre",
                 "h1", "h2", "h3", "h4", "h5", "h6": spacing = 2
            default: spacing = 0
            }
            result.append(value, spacing: spacing)
        }
        return result.text
    }

    private static func convert(_ node: XMLNode, base: URL?, note: URL) throws -> String {
        guard let el = node as? XMLElement else {
            guard node.kind == .text else { return "" }
            let value = (node.stringValue ?? "").replacingOccurrences(of: #"[\t\r\n ]+"#, with: " ", options: .regularExpression)
            return value.contains("://") ? plainMarkdown(value, selection: "") : value
        }
        func attribute(_ name: String) -> String? { el.attribute(forName: name)?.stringValue }
        func resolved(_ path: String) -> String { URL(string: path, relativeTo: base)?.absoluteString ?? path }
        let tag = el.name?.lowercased() ?? ""
        switch tag {
        case "script", "style", "head", "noscript": return ""
        case "ol", "ul":
            var number = min(999_999_999, max(0, Int(attribute("start") ?? "") ?? 1))
            var items: [String] = []
            for child in el.children ?? [] {
                guard let item = child as? XMLElement, item.name?.lowercased() == "li" else { continue }
                let marker = tag == "ol" ? "\(number). " : "- "
                let indent = String(repeating: " ", count: marker.count)
                let text = try convertChildren(item, base: base, note: note)
                let lines = text.clean.components(separatedBy: "\n")
                items.append(marker + (lines.first ?? "").clean + lines.dropFirst().map { $0.isEmpty ? "\n" : "\n" + indent + $0 }.joined())
                number = number < 999_999_999 ? number + 1 : 999_999_999
            }
            return items.joined(separator: "\n")
        case "table": return try convertTable(el, base: base, note: note)
        case "input" where attribute("type")?.lowercased() == "checkbox":
            return attribute("checked") == nil ? "[ ] " : "[x] "
        case "br": return "\n"
        case "pre":
            var code = el.stringValue ?? ""
            // Tidy appends a newline to the final text node of <pre>. A
            // nested <code> node, in contrast, retains its exact contents.
            if el.children?.last?.kind == .text, code.hasSuffix("\n\n") { code.removeLast() }
            return "```\n" + code + (code.last?.isNewline == true ? "" : "\n") + "```"
        case "code": return "`" + (el.stringValue ?? "") + "`"
        case "img":
            let alt = attribute("alt") ?? "图片"
            guard let src = attribute("src") else { return "" }
            if let image = WebImage(dataURL: src) {
                return try storeImage(image.data, name: alt, note: note, mime: image.mime)
            }
            let url = resolved(src)
            return MaterialLinks.isWeb(url) ? "!" + link(alt, url) : ""
        default: break
        }
        let inner = try convertChildren(el, base: base, note: note)
        switch tag {
        case "a":
            guard let href = attribute("href"), !href.isEmpty else { return inner }
            let target = resolved(href)
            if inner.hasPrefix("![") {
                if ["blob", "data", "sandbox"].contains(URL(string: target)?.scheme?.lowercased() ?? "") { return inner }
                return "[" + inner + "](" + destination(target) + ")"
            }
            let title = (el.stringValue ?? "").clean
            return link(title.isEmpty ? target : title, target)
        case "b", "strong": return "**" + inner + "**"
        case "em", "i": return "*" + inner + "*"
        case "h1", "h2", "h3", "h4", "h5", "h6": return String(repeating: "#", count: Int(tag.suffix(1))!) + " " + inner.clean
        case "blockquote": return inner.clean.components(separatedBy: "\n").map { "> " + $0 }.joined(separator: "\n")
        case "td", "th": return inner + "\t"
        case "tr": return inner + "\n"
        case "p", "div", "section", "article", "figure", "figcaption": return inner.clean
        default: return inner
        }
    }

    static func storeImage(_ data: Data, name: String, note: URL, mime: String? = nil) throws -> String {
        imageMarkdown(name, try storeImageFile(data, name: name, note: note, mime: mime))
    }

    static func storeImageFile(_ data: Data, name: String, note: URL, mime: String? = nil, preserveOriginal: Bool = false) throws -> String {
        let folder = try Files.child(note.deletingLastPathComponent(), "assets")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        if (name as NSString).pathExtension.lowercased() == "svg" || mime?.lowercased() == "image/svg+xml" {
            guard let xml = try? XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever]),
                  xml.rootElement()?.localName == "svg" else { throw Failure("无法读取 SVG 图片。") }
            let filename = UUID().uuidString.lowercased() + ".svg"
            try data.write(to: Files.child(folder, filename), options: .withoutOverwriting)
            return "assets/" + filename
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let identifier = CGImageSourceGetType(source) as String?, let type = UTType(identifier) else {
            throw Failure("无法读取剪贴板中的图片。")
        }
        let bytes: Data
        let ext: String
        if preserveOriginal, type.conforms(to:.image), let original = type.preferredFilenameExtension {
            bytes = data
            ext = original
        } else if [.png, .jpeg, .gif, .webP].contains(type) {
            bytes = data
            ext = type.preferredFilenameExtension ?? "png"
        } else {
            guard let cg = CGImageSourceCreateImageAtIndex(source, 0, nil),
                  let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else { throw Failure("无法转换剪贴板图片。") }
            bytes = png
            ext = "png"
        }
        let filename = UUID().uuidString.lowercased() + "." + ext
        try bytes.write(to: Files.child(folder, filename), options: .withoutOverwriting)
        return "assets/" + filename
    }
}
