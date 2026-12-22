import Foundation

/// Only images removed by an actual editor operation can become candidates.
/// Never infer ownership from a missing link or by sweeping an assets folder.
struct NoteImageFile {
    let url: URL
    let identity: Identity

    struct Identity: Equatable {
        let volume: UInt64
        let inode: UInt64
        let size: UInt64
        let date: Date
        init?(_ url: URL) {
            guard let attrs = try? fm.attributesOfItem(atPath:url.path),
                  attrs[.type] as? FileAttributeType == .typeRegular,
                  let volume = attrs[.systemNumber] as? NSNumber,
                  let inode = attrs[.systemFileNumber] as? NSNumber,
                  let size = attrs[.size] as? NSNumber,
                  let date = attrs[.modificationDate] as? Date else { return nil }
            self.volume = volume.uint64Value
            self.inode = inode.uint64Value
            self.size = size.uint64Value
            self.date = date
        }
    }

    @MainActor init?(_ media:NativeMediaView, in note:InlineNoteDraft) {
        guard !media.source.isVideo, let url = media.sourceURL, url.isFileURL,
              let relative = media.source.src?.removingPercentEncoding,
              NativeMediaImage.knownExtensions.contains(url.pathExtension.lowercased()),
              !url.lastPathComponent.hasPrefix(".") else { return nil }
        let root = note.project.url.standardizedFileURL.resolvingSymlinksInPath()
        let expected = note.url.deletingLastPathComponent().appendingPathComponent(relative).standardizedFileURL
        let folder = expected.deletingLastPathComponent()
        guard folder.lastPathComponent == "assets", folder.path.hasPrefix(root.path + "/"),
              !folder.path.hasPrefix(root.appendingPathComponent("references").path + "/"),
              expected.path == url.path, expected.resolvingSymlinksInPath().path == expected.path,
              let identity = media.originalFile, Identity(expected) == identity else { return nil }
        self.url = expected
        self.identity = identity
    }
}

/// A reference may be a Markdown link, an HTML attribute, or an asset recorded
/// in metadata. Include other projects and unindexed notes. Err on the side of
/// keeping a file when a reference is ambiguous or a document cannot be read.
private enum NoteImageReferences {
    static let types: Set<String> = ["md","markdown","mdown","html","htm","json","css","txt","svg"]
    static let escapes = try! NSRegularExpression(pattern:#"(?:%[a-fA-F0-9]{2})+"#)
    static func normalized(_ value:String) -> String {
        var text = value
        if text.contains("%") {
            let decoded = NSMutableString(string:text)
            for match in escapes.matches(in:text,range:NSRange(location:0,length:decoded.length)).reversed() {
                if let part = decoded.substring(with:match.range).removingPercentEncoding {
                    decoded.replaceCharacters(in:match.range,with:part)
                }
            }
            text = decoded as String
        }
        if text.contains("\\") {
            text = text.replacingOccurrences(of:#"\\([/\\\[\]() ])"#,with:"$1",options:.regularExpression)
        }
        if text.contains("&") {
            text = text.replacingOccurrences(of:"&amp;",with:"&").replacingOccurrences(of:"&quot;",with:"\"")
                .replacingOccurrences(of:"&#39;",with:"'").replacingOccurrences(of:"&lt;",with:"<")
                .replacingOccurrences(of:"&gt;",with:">")
        }
        return text.lowercased()
    }

    // A bare assets/name is relative to the referencing note. Do not let
    // an unrelated image with the same name in another topic keep it alive.
    static func mentions(_ file:URL, in text:String, beside document:URL) -> Bool {
        let name = file.lastPathComponent.lowercased()
        guard text.contains(name) else { return false }
        let dir = document.deletingLastPathComponent()
        if dir.path == file.deletingLastPathComponent().path { return true }
        let local = dir.appendingPathComponent("assets").resolvingSymlinksInPath().path
        let token = "assets/" + name
        var part = text[...]
        while let match = part.range(of:token) {
            let prefix = part[..<match.lowerBound]
            if local == file.deletingLastPathComponent().path || prefix.last == "/" || prefix.last == ":" {
                return true
            }
            part = part[match.upperBound...]
        }
        // Keep noncanonical paths (e.g. assets/./file) and ambiguous URLs.
        return !text.contains(token) && text.contains("/" + name)
    }

    static func unreferenced(_ files:Set<URL>, library:URL) throws -> Set<URL> {
        let base = try Files.child(library,"Feynman")
        guard files.allSatisfy({ $0.path.hasPrefix(base.path + "/") }) else { return [] }
        var failed = false
        let keys: Set<URLResourceKey> = [.isRegularFileKey,.isSymbolicLinkKey,.isDirectoryKey]
        guard let items = fm.enumerator(at:base,includingPropertiesForKeys:Array(keys),options:[],
                                        errorHandler:{ _,_ in failed = true; return false }) else { return [] }
        var unused = files
        for case let url as URL in items {
            if unused.isEmpty { break }
            if url.lastPathComponent == ".git" { items.skipDescendants(); continue }
            if url.pathExtension == "icloud", types.contains(url.deletingPathExtension().pathExtension.lowercased()) {
                throw Failure("有页面尚未从 iCloud 下载。")
            }
            let flags = try url.resourceValues(forKeys:keys)
            if flags.isSymbolicLink == true {
                unused.remove(url.resolvingSymlinksInPath())
                continue
            }
            guard flags.isRegularFile == true, types.contains(url.pathExtension.lowercased()) else { continue }
            try autoreleasepool {
                let text: String
                if let utf8 = try? String(contentsOf:url,encoding:.utf8) { text = utf8 }
                else {
                    var encoding = String.Encoding.utf8
                    text = try String(contentsOf:url,usedEncoding:&encoding)
                }
                guard text.contains("/") || text.contains("%") || url.pathExtension == "json" ||
                      url.deletingLastPathComponent().lastPathComponent == "assets" else { return }
                let value = normalized(text)
                for file in unused where file.path != url.path && mentions(file,in:value,beside:url) {
                    unused.remove(file)
                }
            }
        }
        if failed { throw Failure("部分目录无法检查，已保留原图。") }
        return unused
    }
}

@MainActor final class NoteImageFiles {
    private var pending: [URL:UUID] = [:]
    private var recycled: [URL:(trash:URL, identity:NoteImageFile.Identity)] = [:]
    private(set) var cleanup: Task<Void,Never>?
    var moveToTrash: (URL) throws -> URL? = { file in
        var result: NSURL?
        try fm.trashItem(at:file,resultingItemURL:&result)
        return result as URL?
    }

    // Re-inserting a reference (e.g. Undo after autosave) cancels in-flight
    // cleanup or restores the actual trashed file. Never overwrite a new file.
    func retainImage(at file:URL) throws {
        pending.removeValue(forKey:file)
        guard let record = recycled[file] else { return }
        guard !fm.fileExists(atPath:file.path) else { recycled[file] = nil; return }
        guard file.deletingLastPathComponent().resolvingSymlinksInPath().path == file.deletingLastPathComponent().path,
              NoteImageFile.Identity(record.trash) == record.identity else { return }
        try fm.moveItem(at:record.trash,to:file)
        recycled[file] = nil
    }

    func schedule(_ candidates:[URL:NoteImageFile], library:URL, workspace:Workspace) {
        let token = UUID()
        for file in candidates.keys { pending[file] = token }
        let prior = cleanup
        cleanup = Task { [weak self, weak workspace] in
            await prior?.value
            guard let self, let workspace else { return }
            defer {
                for file in candidates.keys where self.pending[file] == token { self.pending[file] = nil }
                if self.pending.isEmpty { self.cleanup = nil }
            }
            do {
                let unused = try await Task.detached(priority:.utility) {
                    try NoteImageReferences.unreferenced(Set(candidates.keys),library:library)
                }.value
                let open = workspace.inlineNote.map { ($0.url, NoteImageReferences.normalized($0.text)) }
                for file in unused where self.pending[file] == token {
                    guard let record = candidates[file], file.resolvingSymlinksInPath().path == file.path,
                          open.map({ NoteImageReferences.mentions(file,in:$0.1,beside:$0.0) }) != true,
                          NoteImageFile.Identity(file) == record.identity else { continue }
                    if let location = try self.moveToTrash(file) {
                        self.recycled[file] = (location,record.identity)
                    }
                }
            } catch {
                workspace.notice = "正文已保存，部分图片未能移到废纸篓。" + error.localizedDescription
            }
        }
    }
}

extension Workspace {
    func recycleRemovedImages(in note: InlineNoteDraft) {
        guard let root, !note.removedImages.isEmpty else { return }
        noteImages.schedule(note.removedImages,library:root,workspace:self)
        note.removedImages.removeAll()
    }
}
