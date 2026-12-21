import SwiftUI

struct MHTMLPreview: View {
    let url: URL

    static func supports(_ url: URL) -> Bool {
        ["mhtml", "mht"].contains(url.pathExtension.lowercased())
    }

    var body: some View { HTMLAttachmentView(url: url) }
}

// Preserve original bytes (including binary MIME parts) until transfer encoding and
// charset are known. Never fetch resources missing from an archive.
struct NativeAttachmentArchive: Sendable {
    struct Part: Sendable {
        let mime: String
        let location: URL
        let charset: String?
        let bytes: Data

        var text: String {
            if bytes.starts(with: [0xff, 0xfe]) || bytes.starts(with: [0xfe, 0xff]) {
                return String(data: bytes, encoding: .utf16) ?? ""
            }
            let head = String(decoding: bytes.prefix(4096), as: UTF8.self)
            if let name = charset ?? head.capture(#"(?i)charset\s*=\s*["']?([\w.-]+)"#) {
                let cf = CFStringConvertIANACharSetNameToEncoding(name as CFString)
                if cf != kCFStringEncodingInvalidId,
                   let value = String(data: bytes, encoding: .init(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))) {
                    return value
                }
            }
            return String(decoding: bytes, as: UTF8.self)
        }
    }

    let file: URL
    let isArchive: Bool
    private(set) var pages: [Int] = []
    private(set) var titles: [String] = []
    private(set) var parts: [Part] = []
    private(set) var startPage = 0
    private var index: [String: Int] = [:]

    init(url: URL) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        try self.init(data: data, file: url, archived: MHTMLPreview.supports(url))
    }

    init(data: Data, file: URL, archived: Bool) throws {
        self.file = file
        isArchive = archived
        if archived {
            try parse(data, base: URL(string: "https://archive.invalid/")!, depth: 0)
        } else {
            parts = [Part(mime: "text/html", location: file, charset: nil, bytes: data)]
            pages = [0]
        }
        guard !pages.isEmpty else { throw AttachmentProblem.noPage }
        for n in pages {
            try Task.checkCancellation()
            let head = parts[n].text.prefix(65536)
            let title = String(head).capture(#"(?is)<title\b[^>]*>(.*?)</title\s*>"#)?
                .replacingOccurrences(of: "&amp;", with: "&").trimmingCharacters(in: .whitespacesAndNewlines)
            titles.append(title?.isEmpty == false ? String(title!.prefix(160)) : "页面 \(titles.count + 1)")
        }
        // A captured report can live inside one or more otherwise empty frames.
        if pages.count > 1 {
            var seen = Set<Int>()
            func article(_ page: Int) -> Int? {
                guard seen.count < 64, seen.insert(page).inserted else { return nil }
                let part = parts[pages[page]]
                guard let doc = try? NativeAttachmentRenderer.document(part.text) else { return nil }
                var count = 0
                for p in (try? doc.nodes(forXPath: "//p")) ?? [] {
                    count += p.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).utf16.count ?? 0
                    if count >= 240 { return page }
                }
                if count >= 80, (try? doc.nodes(forXPath: "//h1").isEmpty) == false { return page }
                for node in (try? doc.nodes(forXPath: "//iframe/@src | //frame/@src")) ?? [] {
                    if let src = node.stringValue, let id = resolve(src, base: part.location),
                       let child = pages.firstIndex(of: id), let p = article(child) { return p }
                }
                return nil
            }
            startPage = article(startPage) ?? startPage
        }
    }

    enum AttachmentProblem: LocalizedError {
        case noPage, unreadable
        var errorDescription: String? {
            self == .noPage ? "存档中没有可阅读的 HTML 页面。" : "无法解析网页正文。"
        }
    }

    private static func key(_ url: URL) -> String { String(url.absoluteString.prefix { $0 != "#" }) }
    func resolve(_ value: String, base: URL) -> Int? {
        if value.lowercased().hasPrefix("cid:") {
            let id = String(value.dropFirst(4).prefix { $0 != "#" })
            return index["cid:" + (id.removingPercentEncoding ?? id)]
        }
        guard let url = URL(string: value, relativeTo: base)?.absoluteURL else { return nil }
        return index[Self.key(url)]
    }

    func localFile(_ url: URL) -> URL? {
        guard !isArchive, url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost" else { return nil }
        let root = file.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        let target = url.resolvingSymlinksInPath().standardizedFileURL
        guard target.path.hasPrefix(root.path + "/"),
              (try? target.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
        return target
    }

    func resource(_ path: String, base: URL, kind: String) -> Part? {
        if let n = resolve(path, base: base), parts[n].mime.hasPrefix(kind) { return parts[n] }
        guard let url = URL(string: path, relativeTo: base)?.absoluteURL, let safe = localFile(url),
              let bytes = try? Data(contentsOf: safe, options: .mappedIfSafe) else { return nil }
        return Part(mime: kind, location: safe, charset: nil, bytes: bytes)
    }

    private mutating func parse(_ data: Data, base: URL, depth: Int) throws {
        try Task.checkCancellation()
        guard depth < 21 else { return }
        let headerRange = data.startIndex..<min(data.endIndex, data.startIndex + 65536)
        let cuts = [Data([13,10,13,10]), Data([10,10])].compactMap { data.range(of: $0, in: headerRange) }
        guard let divider = cuts.min(by: { $0.lowerBound < $1.lowerBound }) else { return }
        let lines = String(decoding: data[..<divider.lowerBound], as: UTF8.self)
            .replacingOccurrences(of: #"\r?\n[ \t]+"#, with: " ", options: .regularExpression)
        var headers: [String: String] = [:]
        for line in lines.components(separatedBy: .newlines) {
            guard let pos = line.firstIndex(of: ":") else { continue }
            headers[line[..<pos].lowercased()] = line[line.index(after: pos)...].trimmingCharacters(in: .whitespaces)
        }
        let header = headers["content-type"] ?? ""
        let type = header.prefix { $0 != ";" }.trimmingCharacters(in: .whitespaces).lowercased()
        guard !type.isEmpty else { return }
        func param(_ key: String) -> String? {
            header.capture(#"(?i);\s*"# + key + #"\s*=\s*(?:"((?:\\.|[^"\\])*)"|([^;\s]+))"#)?
                .replacingOccurrences(of: #"\\(.)"#, with: "$1", options: .regularExpression)
        }
        let origin = headers["content-base"].flatMap { URL(string: $0, relativeTo: base)?.absoluteURL } ?? base
        let source = headers["content-location"] ?? headers["snapshot-content-location"]
        let location = source.flatMap { URL(string: $0, relativeTo: origin)?.absoluteURL } ?? origin
        let payload = data[divider.upperBound...]
        let brackets = CharacterSet(charactersIn: "<>")
        if type.hasPrefix("multipart/") {
            guard let boundary = param("boundary"), !boundary.isEmpty else { return }
            let pattern = Data(("--" + boundary).utf8)
            var cursor = payload.startIndex, start: Int?
            while cursor < payload.endIndex, let match = payload.range(of: pattern, in: cursor..<payload.endIndex) {
                cursor = match.upperBound
                let loc = match.lowerBound
                guard loc == payload.startIndex || payload[loc - 1] == 10 else { continue }
                let end = payload[cursor...].starts(with: [45,45])
                if end { cursor += 2 }
                while cursor < payload.endIndex && [9,32].contains(payload[cursor]) { cursor += 1 }
                if cursor < payload.endIndex && payload[cursor] == 13 { cursor += 1 }
                guard cursor == payload.endIndex || payload[cursor] == 10 else { continue }
                if let from = start, loc > from {
                    let stop = loc - (loc >= from + 2 && payload[loc - 2] == 13 ? 2 : 1)
                    try parse(payload[from..<stop], base: location, depth: depth + 1)
                }
                if end { start = nil; break }
                if cursor < payload.endIndex { cursor += 1 }
                start = cursor
            }
            if let from = start { try parse(payload[from...], base: location, depth: depth + 1) }
            if depth == 0, let id = param("start")?.trimmingCharacters(in: brackets),
               let n = index["cid:" + id], let page = pages.firstIndex(of: n) { startPage = page }
            return
        }
        let bytes: Data
        switch headers["content-transfer-encoding"]?.lowercased() {
        case "base64":
            guard let value = Data(base64Encoded: payload, options: .ignoreUnknownCharacters) else { return }
            bytes = value
        case "quoted-printable": bytes = Self.quotedPrintable(payload)
        default: bytes = payload
        }
        if let id = headers["content-id"] { index["cid:" + id.trimmingCharacters(in: brackets)] = parts.count }
        if source != nil, index[Self.key(location)] == nil { index[Self.key(location)] = parts.count }
        if ["text/html", "application/xhtml+xml"].contains(type) { pages.append(parts.count) }
        parts.append(Part(mime: type, location: location, charset: param("charset"), bytes: bytes))
    }

    static func quotedPrintable(_ data: Data) -> Data {
        func hex(_ b: UInt8) -> UInt8? {
            switch b {
            case 48...57: return b - 48
            case 65...70: return b - 55
            case 97...102: return b - 87
            default: return nil
            }
        }
        var bytes = Data(capacity: data.count), i = data.startIndex
        while i < data.endIndex {
            let b = data[i]; i += 1
            if b == 61, i < data.endIndex {
                if i + 1 < data.endIndex, let a = hex(data[i]), let b = hex(data[i + 1]) {
                    bytes.append(a * 16 + b); i += 2; continue
                }
                var j = i
                while j < data.endIndex && [9,32].contains(data[j]) { j += 1 }
                if j < data.endIndex && data[j] == 13 { j += 1 }
                if j < data.endIndex && data[j] == 10 { i = j + 1; continue }
            }
            bytes.append(b)
        }
        return bytes
    }
}

extension String {
    fileprivate func capture(_ pattern: String) -> String? {
        guard let exp = try? NSRegularExpression(pattern: pattern),
              let match = exp.firstMatch(in: self, range: NSRange(startIndex..., in: self)) else { return nil }
        for index in 1..<match.numberOfRanges {
            if let range = Range(match.range(at: index), in: self) { return String(self[range]) }
        }
        return nil
    }
}
