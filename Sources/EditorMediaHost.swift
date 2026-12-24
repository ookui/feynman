import AppKit

/// The editor owns presentation and gestures. The host validates paths and
/// commits changes using its own document and attachment lifecycle.
extension Workspace {
    var imageAssetRoot: URL? { nil }
    var doubleClickResetsImageSize: Bool { false }
    static func imageReferencePath(_ path: String) -> String { path }
    func mayMoveImage(_ url: URL) -> Bool {
        guard let key = try? documentKey(for:url) else { return false }
        return !key.hasPrefix("lakehouse:") && !key.hasPrefix("library:")
    }

    func localMediaURL(_ src: String, path: String, wiki: Bool) throws -> URL {
        guard let relative = src.removingPercentEncoding,
              !relative.hasPrefix("/"), !relative.contains("\0"), URL(string:relative)?.scheme == nil else {
            throw Failure("图片或视频路径无效。")
        }
        let directory = try documentURL(path).deletingLastPathComponent()
        let url = directory.appendingPathComponent(relative).standardizedFileURL.resolvingSymlinksInPath()
        let key = try documentKey(for:url)
        if key.hasPrefix("lakehouse:"), !path.hasPrefix("lakehouse:") { throw Failure("媒体超出工作目录。") }
        return url
    }
}

extension NativeReaderView {
    var mediaEditingAllowed: Bool { draft?.needsReview != true }
    func ensureMediaDraft() -> Bool {
        guard ensureDraft(), let draft, !draft.needsReview, draft.mode != .title else { return false }
        return draft.text == storage.string
    }
}

extension NativeMediaView {
    func imageMoveBody() throws -> String? {
        if let draft = model.inlineNote, draft.path == path { return draft.text }
        return Document(try model.text(path) ?? "").body
    }

    func commitImageMove(from source: URL, to target: URL, body: String, range: NSRange, replacement: String) throws {
        guard model.inlineNote.map({ $0.path == path && $0.text == body && !$0.needsReview }) ??
                ((try? model.text(path)).map { Document($0).body == body } ?? false) else { throw Failure("正文已更新，请重新选择图片。") }
        guard model.noteReader?.composing != true else { throw Failure("请先完成输入法选字。") }
        if model.inlineNote == nil { model.beginInlineNote(path,offset:range.location,mode:.paragraph) }
        guard let draft = model.inlineNote, draft.path == path, draft.text == body,
              !draft.needsReview, draft.mode != .title else { throw Failure("无法更新图片引用。") }
        try fm.copyItem(at:source,to:target)
        let previousImage = NoteImageFile(self,in:draft)
        let previousCaret = draft.caret
        draft.text = (body as NSString).replacingCharacters(in:range,with:replacement)
        draft.caret = range.location
        guard model.finishInlineNote() else {
            draft.text = body
            draft.caret = previousCaret
            throw Failure("无法保存图片引用，已保留原文件。")
        }
        if let previousImage, let root = model.root {
            model.noteImages.schedule([previousImage.url:previousImage],library:root,workspace:model)
        }
    }
}

extension NoteImageClipboard {
    static func onDisk(_ source: NativeMediaSource, beside note: URL) -> Bool {
        guard let relative = source.src?.removingPercentEncoding,
              let file = try? Files.child(note.deletingLastPathComponent(),relative) else { return false }
        return fm.fileExists(atPath:file.path)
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
