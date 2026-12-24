import AppKit
import ImageIO
import UniformTypeIdentifiers

extension NativeMediaSource {
    var isEmbeddedImage: Bool {
        inlineSVG || (!isVideo && src?.prefix(11).lowercased() == "data:image/")
    }

    private static func bitmapExtension(_ source: CGImageSource) -> String? {
        guard let id = CGImageSourceGetType(source) as String? else { return nil }
        let common = ["public.png":"png", "public.jpeg":"jpg", "com.compuserve.gif":"gif",
                      "public.heic":"heic", "public.heif":"heif", "org.webmproject.webp":"webp",
                      "public.avif":"avif", "public.tiff":"tiff", "com.microsoft.bmp":"bmp"]
        if let ext = common[id] { return ext }
        guard let type = UTType(id), type.conforms(to: .image) else { return nil }
        return type.preferredFilenameExtension
    }

    private func embeddedFile(_ loaded: NativeMediaImage?) -> (data: Data, ext: String)? {
        if inlineSVG && loaded == nil {
            let data = Data(content.utf8)
            guard (try? NativeMediaSVG.presentationData(data)) != nil else { return nil }
            return (data, "svg")
        }
        guard let loaded else { return nil }
        if loaded.svg { return (loaded.data, "svg") }
        guard let image = CGImageSourceCreateWithData(loaded.data as CFData, nil),
              let ext = Self.bitmapExtension(image) else { return nil }
        return (loaded.data, ext)
    }

    @MainActor func proposedImageReference(note: URL, loaded: NativeMediaImage?) -> String? {
        guard isEmbeddedImage else { return content + layoutSuffix }
        guard let file = embeddedFile(loaded) else { return nil }
        let label = String(title.prefix(32)).replacingOccurrences(of: #"[^\p{L}\p{N}_-]+"#, with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-_"))
        let stem = label.isEmpty ? "图片" : label
        // Keep the suggestion stable when inspecting the same picture again.
        // The eventual write still uses .withoutOverwriting to handle races.
        let parent = note.deletingLastPathComponent()
        let name = (1...100).lazy.map { n in
            stem + (n == 1 ? "" : "-\(n)") + "." + file.ext
        }.first { name in
            guard let url = try? Files.child(parent, "assets/" + name) else { return false }
            return !fm.fileExists(atPath:url.path)
        } ?? (stem + "-" + UUID().uuidString.lowercased().prefix(8) + "." + file.ext)
        let layout = NativeMediaSource("").withLayout(width: width, height: height, alignment: alignment)
        return NotePaste.imageMarkdown(stem, "assets/" + name) + layout
    }

    // Reject extra blocks before handing the destination to the reader's own resolver.
    private static let singleImage = try! NSRegularExpression(pattern:
        #"(?i)^(?:!\[(?:\\.|[^\]\\])*\]\(\s*(?:<[^<>]+>|(?:\\.|[^\s()\\<>]|\((?:\\.|[^()\\])*\))+)(?:\s+(?:"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|\([^()]*\)))?\s*\)|<img(?:\s+[\w:.-]+(?:\s*=\s*(?:"[^"<>]*"|'[^'<>]*'|[^\s"'<>]+))?)+\s*/?>)$"#)

    private static let htmlSource = try! NSRegularExpression(pattern:
        #"(?i)"[^"]*"|'[^']*'|(\s+src\s*=\s*(?:"[^"]*"|'[^']*'|[^\s>]+))"#)

    @MainActor func validatedImageReference(_ value: String, model: Workspace, path: String,
                                             loaded: NativeMediaImage?, materialize: Bool = false) throws -> String {
        let candidate = NativeMediaSource(value)
        guard value.rangeOfCharacter(from: .newlines) == nil, candidate.metadataSuffix.isEmpty,
              Self.singleImage.firstMatch(in: candidate.content, range: NSRange(location: 0, length: candidate.content.utf16.count)) != nil,
              let src = candidate.src, !src.clean.isEmpty, !candidate.isEmbeddedImage else {
            throw Failure("请输入单张图片的 Markdown 或 <img> 引用。")
        }
        if candidate.content.hasPrefix("<") {
            let tag = candidate.content as NSString
            let attributes = Self.htmlSource.matches(in: candidate.content, range: NSRange(location: 0, length: tag.length))
                .map { $0.range(at: 1) }.filter { $0.location != NSNotFound }
            guard attributes.count == 1, NativeMediaSource("<img" + tag.substring(with: attributes[0]) + ">").src == src
            else { throw Failure("请为图片指定唯一的 src 地址。") }
        }
        if isEmbeddedImage {
            guard let file = embeddedFile(loaded), let relative = src.removingPercentEncoding,
                  relative.hasPrefix("assets/"), !relative.dropFirst(7).contains("/"),
                  !relative.dropFirst(7).hasPrefix("."), !relative.contains("\\"),
                  relative.rangeOfCharacter(from: .controlCharacters) == nil,
                  (relative as NSString).pathExtension.lowercased() == file.ext else {
                throw Failure("内嵌图片应存入当前文档旁的 assets 目录，并保留原始图片格式。")
            }
            let base = try model.documentURL(path).deletingLastPathComponent().resolvingSymlinksInPath()
            let target = try Files.child(base, relative)
            guard target.path == base.appendingPathComponent(relative).path, !fm.fileExists(atPath: target.path) else {
                throw Failure("目标文件已存在或路径包含符号链接，请换一个文件名。")
            }
            if materialize {
                do {
                    try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try file.data.write(to: target, options: .withoutOverwriting)
                } catch { throw Failure("无法保存图片。" + error.localizedDescription) }
            }
        } else {
            guard let url = try candidate.resolve(in: model, path: path) else { throw Failure("图片地址无效。") }
            if url.isFileURL {
                guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { throw Failure("找不到或无法读取图片。") }
                if data.prefix(8192).range(of: Data("<svg".utf8)) != nil {
                    guard (try? NativeMediaSVG.presentationData(data)) != nil else { throw Failure("SVG 图片格式无效。") }
                } else {
                    guard let image = CGImageSourceCreateWithData(data as CFData, nil),
                          Self.bitmapExtension(image) != nil, CGImageSourceGetCount(image) > 0,
                          CGImageSourceCreateImageAtIndex(image, 0, nil) != nil,
                          CGImageSourceGetStatusAtIndex(image, 0) == .statusComplete else { throw Failure("文件不是有效的图片。") }
                }
            } else if !NativeMediaImage.knownExtensions.contains(url.pathExtension.lowercased()),
                      let type = UTType(filenameExtension: url.pathExtension), !type.isDynamic,
                      !type.conforms(to: .image), !["php","asp","aspx","cgi"].contains(url.pathExtension.lowercased()) {
                throw Failure("在线地址指向了其他文件格式。")
            }
        }
        return candidate.content + candidate.layoutSuffix + metadataSuffix
    }
}
