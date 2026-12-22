import AppKit

// Only immutable text and image data leave the parsing task. The preview never
// installs a document scripting context, requests a URL or evaluates HTML events.
struct NativeAttachmentPage: @unchecked Sendable {
    let text: NSAttributedString
    let anchors: [String: Int]
}

final class NativeAttachmentRenderer {
    private typealias Attributes = [NSAttributedString.Key: Any]
    private let archive: NativeAttachmentArchive
    private let part: NativeAttachmentArchive.Part
    private var base: URL
    private let result = NSMutableAttributedString()
    private var anchors: [String: Int] = [:]
    private var rules: [String: String] = [:]
    private var lists: [Int?] = []
    private var pendingSpace = false

    init(archive: NativeAttachmentArchive, page: Int) {
        self.archive = archive
        part = archive.parts[archive.pages[page]]
        base = part.location
    }

    static func document(_ html: String) throws -> XMLDocument {
        // HTML Tidy predates semantic sections and inline SVG. Preserve their block
        // boundaries, IDs and case-sensitive SVG attributes before repairing HTML.
        var markup = html.replacingOccurrences(of: #"(?is)<(script|template|object)\b[^>]*>.*?</\1\s*>"#,
                                               with: "", options: .regularExpression)
        if markup.range(of: "<svg", options: .caseInsensitive) != nil {
            let original = markup as NSString
            let svg = try NSRegularExpression(pattern: #"(?is)<svg\b[^>]*>.*?</svg\s*>"#)
            let output = NSMutableString(string: markup)
            for m in svg.matches(in: markup, range: NSRange(location: 0, length: original.length)).reversed() {
                var tag = original.substring(with: m.range)
                if !tag.contains("xmlns=") { tag.insert(contentsOf: " xmlns=\"http://www.w3.org/2000/svg\"", at: tag.index(tag.startIndex, offsetBy: 4)) }
                let data = Data(tag.utf8).base64EncodedString()
                output.replaceCharacters(in: m.range, with: "<img alt=\"SVG\" src=\"data:image/svg+xml;base64,\(data)\">")
            }
            markup = output as String
        }
        markup = markup.replacingOccurrences(of: #"(?i)<(/?)(?:section|article|main|aside|header|footer|figure|figcaption|details|summary|nav)\b"#,
                                              with: "<$1div", options: .regularExpression)
        return try XMLDocument(xmlString: markup, options: [.documentTidyHTML, .nodeLoadExternalEntitiesNever])
    }

    func render() throws -> NativeAttachmentPage {
        try Task.checkCancellation()
        let doc = try Self.document(part.text)
        guard let body = (try? doc.nodes(forXPath: "//body").first) ?? doc.rootElement() else {
            throw NativeAttachmentArchive.AttachmentProblem.unreadable
        }
        if let href = try? doc.nodes(forXPath: "//base/@href").first?.stringValue,
           let url = URL(string: href, relativeTo: part.location)?.absoluteURL { base = url }
        for case let style as XMLElement in try doc.nodes(forXPath: "//style | //link[@href]") {
            if style.name == "style" { try styleSheet(style.stringValue ?? "") }
            else if style.attr("rel")?.lowercased() == "stylesheet", let href = style.attr("href"),
                    let css = archive.resource(href, base: base, kind: "text/css") { try styleSheet(css.text) }
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 4
        paragraph.paragraphSpacing = 8
        try withExtendedLifetime(doc) {
            try walk(body, [.font: NSFont.systemFont(ofSize: 15), .foregroundColor: NSColor.labelColor,
                            .paragraphStyle: paragraph], pre: false)
        }
        if result.length == 0 { throw NativeAttachmentArchive.AttachmentProblem.unreadable }
        return NativeAttachmentPage(text: result.copy() as! NSAttributedString, anchors: anchors)
    }

    private func styleSheet(_ text: String) throws {
        let css = text.replacingOccurrences(of: #"(?s)/\*.*?\*/"#, with: "", options: .regularExpression)
        let pattern = try NSRegularExpression(pattern: #"([^{}]+)\{([^{}]*)\}"#)
        let ns = css as NSString
        for m in pattern.matches(in: css, range: NSRange(location: 0, length: ns.length)) {
            let declarations = ns.substring(with: m.range(at: 2))
            for selector in ns.substring(with: m.range(at: 1)).split(separator: ",") {
                let key = selector.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !key.contains(where: { $0.isWhitespace }), !key.isEmpty else { continue }
                rules[key, default: ""] += declarations + ";"
            }
        }
    }

    private static func color(_ string: String) -> NSColor? {
        let s = string.lowercased()
        if s.hasPrefix("#") {
            var digits = String(s.dropFirst())
            if digits.count == 3 { digits = digits.map { "\($0)\($0)" }.joined() }
            guard digits.count == 6, let n = Int(digits, radix: 16) else { return nil }
            return NSColor(srgbRed: CGFloat(n >> 16) / 255, green: CGFloat(n >> 8 & 255) / 255,
                           blue: CGFloat(n & 255) / 255, alpha: 1)
        }
        if s.hasPrefix("rgb") {
            let values = s.split { !"0123456789.".contains($0) }.compactMap { Double($0) }
            if values.count >= 3 {
                let rgb = values.prefix(3).map { max(0, min(255, $0)) / 255 }
                return NSColor(srgbRed: rgb[0], green: rgb[1], blue: rgb[2], alpha: 1)
            }
        }
        return ["red": .systemRed, "blue": .systemBlue, "green": .systemGreen, "gray": .systemGray,
                "black": .labelColor, "white": .white, "teal": .systemTeal][s]
    }

    private func applyStyle(_ e: XMLElement, _ tag: String, _ a: inout Attributes) -> Bool {
        var selectors = [tag]
        for c in (e.attr("class") ?? "").split(whereSeparator: { $0.isWhitespace }) {
            selectors += ["." + c, tag + "." + c]
        }
        if let id = e.attr("id") { selectors += ["#" + id, tag + "#" + id] }
        let css = (selectors.compactMap { rules[$0] } + [e.attr("style") ?? ""]).joined(separator: ";")
        for item in css.split(separator: ";") {
            let pair = item.split(separator: ":", maxSplits: 1)
            guard pair.count == 2 else { continue }
            let value = pair[1].replacingOccurrences(of: "!important", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
            switch pair[0].trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "color": if let color = Self.color(value) { a[.foregroundColor] = color }
            case "background-color", "background": if let color = Self.color(value) { a[.backgroundColor] = color }
            case "display" where value == "none", "visibility" where value == "hidden": return false
            case "font-weight" where value == "bold" || (Int(value) ?? 0) >= 600:
                if let font = a[.font] as? NSFont { a[.font] = NSFont.boldSystemFont(ofSize: font.pointSize) }
            case "text-align":
                let p = style(a)
                if value == "right" { p.alignment = .right }
                if value == "center" { p.alignment = .center }
                a[.paragraphStyle] = p
            default: break
            }
        }
        return true
    }

    private var newLine: Bool { result.length == 0 || result.mutableString.character(at: result.length - 1) == 10 }
    private func line(_ a: Attributes) {
        if !newLine { write("\n", a) }
        pendingSpace = false
    }
    private func write(_ text: String, _ a: Attributes) {
        result.append(NSAttributedString(string: text, attributes: a))
        pendingSpace = false
    }
    private func style(_ a: Attributes) -> NSMutableParagraphStyle {
        (a[.paragraphStyle] as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
    }

    private func link(_ href: String) -> URL? {
        if href.hasPrefix("#") {
            var c = URLComponents()
            c.scheme = "attachment-anchor"; c.host = "section"
            c.fragment = String(href.dropFirst()).removingPercentEncoding ?? String(href.dropFirst())
            return c.url
        }
        if let id = archive.resolve(href, base: base), let page = archive.pages.firstIndex(of: id) {
            var c = URLComponents()
            c.scheme = "attachment-page"
            c.host = "page"; c.path = "/\(page)"
            c.fragment = URL(string: href)?.fragment
            return c.url
        }
        guard let url = URL(string: href, relativeTo: base)?.absoluteURL else { return nil }
        if let local = archive.localFile(url), ["htm","html","mht","mhtml"].contains(local.pathExtension.lowercased()) { return local }
        return ["https", "http"].contains(url.scheme?.lowercased() ?? "") && url.host != "archive.invalid" ? url : nil
    }

    private func walk(_ node: XMLNode, _ parent: Attributes, pre: Bool, depth: Int = 0) throws {
        try Task.checkCancellation()
        guard depth < 128 else { return }
        guard let e = node as? XMLElement else {
            guard node.kind == .text, let value = node.stringValue else { return }
            if pre { write(value, parent); return }
            let text = value.split(whereSeparator: { $0.isWhitespace && $0 != "\u{a0}" }).joined(separator: " ")
            if !text.isEmpty {
                let prefix = (pendingSpace || value.first?.isWhitespace == true) && !newLine ? " " : ""
                write(prefix + text, parent)
            }
            pendingSpace = value.last?.isWhitespace == true
            return
        }
        let tag = e.localName?.lowercased() ?? ""
        guard !["script","head","style","template","object","embed","input","button","select"].contains(tag),
              e.attr("hidden") == nil else { return }
        var a = parent
        let heading = ["h1","h2","h3","h4","h5","h6"].firstIndex(of: tag)
        let block = heading != nil || ["div","p","li","ol","ul","pre","blockquote","table","dl","dt","dd","hr","iframe","frame"].contains(tag)
        if block { line(parent) }
        if let id = e.attr("id") ?? e.attr("name") { anchors[id] = result.length }
        let size = (a[.font] as? NSFont)?.pointSize ?? 15
        if let n = heading {
            a[.font] = NSFont.boldSystemFont(ofSize: [25,21,18,16,15,14][n])
            let p = style(a); p.paragraphSpacingBefore = 14; a[.paragraphStyle] = p
        }
        switch tag {
        case "b","strong","dt","th": a[.font] = NSFont.boldSystemFont(ofSize: size)
        case "em","i": a[.obliqueness] = 0.18
        case "code","pre","kbd":
            a[.font] = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
            a[.backgroundColor] = NSColor.quaternaryLabelColor
        case "s","del","strike": a[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
        case "u","ins": a[.underlineStyle] = NSUnderlineStyle.single.rawValue
        case "small": a[.font] = NSFont.systemFont(ofSize: max(10, size - 2))
        case "mark": a[.backgroundColor] = NSColor.systemYellow.withAlphaComponent(0.45)
        case "sub","sup":
            a[.baselineOffset] = tag == "sup" ? 4 : -4
            a[.font] = NSFont.systemFont(ofSize: max(9, size - 3))
        case "blockquote","dd":
            let p = style(a); p.headIndent += 18; p.firstLineHeadIndent = p.headIndent
            a[.paragraphStyle] = p; a[.foregroundColor] = NSColor.secondaryLabelColor
        case "a": if let href = e.attr("href"), let url = link(href) { a[.link] = url }
        default: break
        }
        guard applyStyle(e, tag, &a) else { return }
        switch tag {
        case "br": write("\n", a); return
        case "hr": write("────────────\n", a); return
        case "img":
            if let image = image(e) {
                let attachment = NativeAttachmentImage()
                attachment.image = image
                attachment.bounds = CGRect(origin: .zero, size: image.size)
                a[.attachment] = attachment
                write("\u{fffc}", a)
            } else { write(e.attr("alt") ?? "〔图片未随文件保存〕", a) }
            return
        case "iframe","frame":
            if let href = e.attr("src"), let url = link(href) {
                a[.link] = url
                write(e.attr("title") ?? "打开嵌入页面", a)
            }
        case "table": try table(e, a, depth); return
        case "ol","ul": lists.append(tag == "ol" ? Int(e.attr("start") ?? "") ?? 1 : nil)
        case "li":
            let p = style(a); p.firstLineHeadIndent = CGFloat(max(0, lists.count - 1)) * 20; p.headIndent = p.firstLineHeadIndent + 20
            a[.paragraphStyle] = p
            if let n = lists.last ?? nil {
                write("\(n). ", a); lists[lists.count - 1] = n == Int.max ? n : n + 1
            } else { write("•  ", a) }
        default: break
        }
        for child in e.children ?? [] { try walk(child, a, pre: pre || tag == "pre", depth: depth + 1) }
        if tag == "ol" || tag == "ul" { lists.removeLast() }
        if block { line(a) }
    }

    private func image(_ e: XMLElement) -> NSImage? {
        guard let src = e.attr("src") ?? e.attr("data-src") else { return nil }
        var bytes: Data
        if src.lowercased().hasPrefix("data:image/"), let comma = src.firstIndex(of: ",") {
            let payload = src[src.index(after: comma)...]
            if src[..<comma].lowercased().contains(";base64") {
                guard let data = Data(base64Encoded: String(payload), options: .ignoreUnknownCharacters) else { return nil }
                bytes = data
            } else {
                guard let text = payload.removingPercentEncoding else { return nil }
                bytes = Data(text.utf8)
            }
        } else if let part = archive.resource(src, base: base, kind: "image/") { bytes = part.bytes }
        else { return nil }
        if String(decoding: bytes.prefix(1024), as: UTF8.self).lowercased().contains("<svg") {
            let svg = String(decoding: bytes, as: UTF8.self)
            if svg.range(of: #"(?i)<(?:script|foreignObject|!entity)\b|(?:href\s*=\s*['"]|url\(\s*['"]?)(?:https?:|file:|//)"#,
                         options: .regularExpression) != nil { return nil }
            if let prepared = try? NativeMediaSVG.presentationData(bytes) { bytes = prepared }
        }
        guard let image = NSImage(data: bytes), image.size.width > 0, image.size.height > 0 else { return nil }
        if let width = Double(e.attr("width") ?? ""), width.isFinite, width > 0, width < 65536 {
            image.size = .init(width: width, height: width * image.size.height / image.size.width)
        }
        return image
    }

    private func table(_ e: XMLElement, _ parent: Attributes, _ depth: Int) throws {
        for caption in try e.nodes(forXPath: "./caption") {
            try walk(caption, parent, pre: false, depth: depth + 1); line(parent)
        }
        let rows = try e.nodes(forXPath: "./tr | ./thead/tr | ./tbody/tr | ./tfoot/tr")
        let grid = NSTextTable()
        grid.collapsesBorders = true
        grid.setContentWidth(100, type: .percentageValueType)
        var occupied = [Int: Int]()
        var cells: [(XMLElement, NSTextTableBlock)] = []
        var count = 1
        for (r, row) in rows.enumerated() {
            var c = 0
            for case let cell as XMLElement in try row.nodes(forXPath: "./td | ./th") {
                while occupied[c, default: 0] > r { c += 1 }
                let w = max(1, min(256, Int(cell.attr("colspan") ?? "") ?? 1))
                let h = max(1, min(rows.count - r, Int(cell.attr("rowspan") ?? "") ?? 1))
                let block = NSTextTableBlock(table: grid, startingRow: r, rowSpan: h, startingColumn: c, columnSpan: w)
                block.setWidth(5, type: .absoluteValueType, for: .padding)
                block.setWidth(0.5, type: .absoluteValueType, for: .border)
                block.setBorderColor(.separatorColor)
                if cell.name == "th" { block.backgroundColor = .controlBackgroundColor }
                cells.append((cell, block))
                if h > 1 { for col in c..<(c+w) { occupied[col] = r + h } }
                c += w; count = max(c, count)
            }
        }
        grid.numberOfColumns = count
        for (cell, block) in cells {
            var a = parent
            let p = style(a)
            p.textBlocks += [block]; p.paragraphSpacing = 0; p.lineSpacing = 2
            a[.paragraphStyle] = p; a[.font] = NSFont.systemFont(ofSize: 12)
            let start = result.length
            try walk(cell, a, pre: false, depth: depth + 1)
            if start == result.length { write("\n", a) } else { line(a) }
        }
    }
}

private extension XMLElement {
    func attr(_ key: String) -> String? { attribute(forName: key)?.stringValue }
}

private final class NativeAttachmentImage: NSTextAttachment {
    override func attachmentBounds(for textContainer: NSTextContainer?, proposedLineFragment line: CGRect,
                                   glyphPosition position: CGPoint, characterIndex index: Int) -> CGRect {
        guard let size = image?.size, size.width > 0 else { return bounds }
        let ratio = min(1, max(1, line.width) / size.width)
        return CGRect(x: 0, y: 0, width: size.width * ratio, height: size.height * ratio)
    }
}
