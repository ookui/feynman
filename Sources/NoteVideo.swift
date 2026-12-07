import Foundation
import UniformTypeIdentifiers
import WebKit

enum NoteVideo {
    static func mime(_ ext: String) -> String? {
        switch ext.lowercased() {
        case "mp4", "m4v": return "video/mp4"
        case "mov": return "video/quicktime"
        case "webm": return "video/webm"
        case "ogv": return "video/ogg"
        default:
            guard let type = UTType(filenameExtension: ext), type.conforms(to: .movie) else { return nil }
            return type.preferredMIMEType
        }
    }

}

// Both Finder and WebKit imports go through the same coordinated References registry.
enum PageAttachment {
    static func insert(_ file: URL, name: String, beside note: URL, label: String = "") throws -> String {
        let directory = note.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        var root = directory
        while !fm.fileExists(atPath: root.appendingPathComponent("project.json").path) {
            let parent = root.deletingLastPathComponent()
            guard root.path != "/" && parent != root else { throw Failure("当前页面不属于研究项目。") }
            root = parent
        }
        let ref = try Files.registerAttachment(file, name: name, in: root)
        let title = label.isEmpty ? materialLabel(ref.asset) : label
        let link = NotePaste.link(title, "feynman:" + ref.id)
        guard NoteVideo.mime((ref.asset as NSString).pathExtension) != nil else { return link }
        let depth = directory.pathComponents.count - root.pathComponents.count
        let relative = String(repeating: "../", count: depth) + String(ref.asset.dropFirst("project:".count))
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~/")
        guard let src = relative.addingPercentEncoding(withAllowedCharacters: allowed) else { throw Failure("无法生成视频路径。") }
        return "<video controls playsinline src=\"\(src)\"></video>\n\n" + link
    }
}

// Stage browser file slices on disk until the complete file is ready to register.
final class AttachmentImport {
    let url: URL
    let note: URL
    let name: String
    let size: Int
    let handle: FileHandle
    var written = 0
    init(note: URL, name: String, size: Int) throws {
        self.note = note
        self.name = name
        self.size = size
        url = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data().write(to: url, options: .withoutOverwriting)
        handle = try FileHandle(forWritingTo: url)
    }
    deinit { try? handle.close(); try? fm.removeItem(at: url) }

    func append(_ bytes: Data) throws {
        guard !bytes.isEmpty, bytes.count <= 1024 * 1024, bytes.count <= size - written else { throw Failure("附件数据长度无效。") }
        try handle.write(contentsOf: bytes)
        written += bytes.count
    }
    func finish() throws -> String {
        guard size == written else { throw Failure("附件传输不完整。") }
        try handle.close()
        return try PageAttachment.insert(url, name: name, beside: note)
    }
}

extension Reader.Bridge {
    func receiveAttachment(_ m: [String: Any], note: URL) throws -> Any {
        let action = m["action"] as? String
        if action == "begin" {
            guard let name = m["name"] as? String, !name.isEmpty, let size = m["size"] as? Int, size >= 0
            else { throw Failure("附件信息无效。") }
            let id = UUID().uuidString
            attachmentImports[id] = try AttachmentImport(note: note, name: name, size: size)
            return id
        }
        guard let id = m["id"] as? String, let upload = attachmentImports[id], upload.note == note else { throw Failure("附件导入已结束。") }
        do {
            switch action {
            case "chunk":
                guard let encoded = m["data"] as? String, let bytes = Data(base64Encoded: encoded) else { throw Failure("附件数据无效。") }
                try upload.append(bytes)
            case "finish":
                let markdown = try upload.finish()
                attachmentImports[id] = nil
                return ["markdown": markdown]
            case "cancel": attachmentImports[id] = nil
            default: throw Failure("无法识别附件导入请求。")
            }
            return true
        } catch { attachmentImports[id] = nil; throw error }
    }

    // WebKit probes the first bytes and makes new byte-range requests when the user seeks.
    func serveVideo(_ task: WKURLSchemeTask, url: URL, mime: String) async throws {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        let request = task.request
        var start: UInt64 = 0, end = size
        var status = 200
        var headers = ["Content-Type": mime, "Accept-Ranges": "bytes"]
        if let range = request.value(forHTTPHeaderField: "Range") {
            let parts = range.dropFirst(6).split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
            status = 416
            if range.lowercased().hasPrefix("bytes="), parts.count == 2, size > 0 {
                if parts[0].isEmpty, let suffix = UInt64(parts[1]), suffix > 0 {
                    start = size - min(size, suffix)
                    status = 206
                } else if let first = UInt64(parts[0]), first < size,
                          let last = parts[1].isEmpty ? size - 1 : UInt64(parts[1]), last >= first {
                    start = first
                    end = min(size - 1, last) + 1
                    status = 206
                }
            }
            headers["Content-Range"] = status == 206 ? "bytes \(start)-\(end-1)/\(size)" : "bytes */\(size)"
            if status == 416 { end = start }
        }
        headers["Content-Length"] = String(end - start)
        guard let requestURL = request.url, let response = HTTPURLResponse(url: requestURL, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers) else { throw Failure("视频响应无效。") }
        try Task.checkCancellation()
        task.didReceive(response)
        try handle.seek(toOffset: start)
        var remaining = request.httpMethod == "HEAD" ? 0 : end - start
        while remaining > 0 {
            try Task.checkCancellation()
            guard let bytes = try handle.read(upToCount: Int(min(256 * 1024, remaining))), !bytes.isEmpty else { throw Failure("视频文件读取不完整。") }
            task.didReceive(bytes)
            remaining -= UInt64(bytes.count)
            await Task.yield()
        }
        try Task.checkCancellation()
        task.didFinish()
    }
}
