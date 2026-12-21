import Foundation
import UniformTypeIdentifiers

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

// Finder drops and clipboard imports go through the same coordinated References registry.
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
