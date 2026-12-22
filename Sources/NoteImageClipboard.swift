import AppKit
import CryptoKit
import ImageIO

/// A cut can outlive the source file. Carry the bytes with the selection,
/// never a path to read later from an untrusted pasteboard.
struct NoteImageClipboard: Codable {
    static let type = NSPasteboard.PasteboardType("app.feynman.image-selection")
    private struct Picture: Codable {
        let range: NSRange
        let data: Data?
        let svg: Bool
    }
    private let page: Data
    private let pictures: [Picture]

    private static func pageID(_ note: URL) -> Data {
        Data(SHA256.hash(data:Data(note.standardizedFileURL.resolvingSymlinksInPath().path.utf8)))
    }

    @MainActor static func write(_ item: NSPasteboardItem, to board: NSPasteboard, markdown: String,
                                 images: [(NativeMediaView, Int)]) throws {
        guard item.setString(markdown,forType:NotePaste.noteMarkdown) else { throw Failure("无法复制正文。") }
        if let (first, _) = images.first {
            let page = try first.model.documentURL(first.path)
            let pictures = try images.map { media, offset -> Picture in
                let range = NSRange(location:offset,length:media.raw.utf16.count)
                guard let indices = Range(range,in:markdown), markdown[indices] == media.raw else {
                    throw Failure("图片位置已更改，请重新选择。")
                }
                // Inline SVG and data URLs already carry their bytes in the Markdown.
                if media.source.isEmbeddedImage {
                    return Picture(range:range,data:nil,svg:media.source.declaresSVG)
                }
                if let image = media.loaded { return Picture(range:range,data:image.data,svg:image.svg) }
                guard let url = media.sourceURL, url.isFileURL, let data = try? Data(contentsOf:url),
                      CGImageSourceCreateWithData(data as CFData,nil).flatMap({ CGImageSourceGetType($0) }) != nil ||
                      (try? NativeMediaSVG.presentationData(data)) != nil else {
                    throw Failure("无法读取选中的图片，请检查原文件或等图片加载后重试。")
                }
                return Picture(range:range,data:data,svg:media.source.declaresSVG)
            }
            let payload = Self(page:pageID(page),pictures:pictures)
            guard item.setData(try PropertyListEncoder().encode(payload),forType:type) else { throw Failure("无法复制图片。") }
        }
        board.clearContents()
        guard board.writeObjects([item]) else { throw Failure("无法写入剪贴板。") }
    }

    static func paste(_ data: Data, markdown: String, beside note: URL) throws -> String {
        let payload = try PropertyListDecoder().decode(Self.self,from:data)
        let samePage = payload.page == pageID(note)
        let output = NSMutableString(string:markdown)
        var end = output.length
        var created: [URL] = []
        do {
            for item in payload.pictures.reversed() {
                let range = item.range
                guard range.location >= 0, range.location < end, range.length > 0, range.length <= end - range.location,
                      let indices = Range(range,in:markdown) else { throw Failure("剪贴板中的图片位置无效。") }
                end = range.location
                let raw = String(markdown[indices])
                let source = NativeMediaSource(raw)
                guard !source.isVideo, source.inlineSVG || source.srcRange != nil else { throw Failure("图片引用无效。") }
                if samePage {
                    if source.isEmbeddedImage || source.src.map(MaterialLinks.isWeb) == true { continue }
                    if let relative = source.src?.removingPercentEncoding,
                       let file = try? Files.child(note.deletingLastPathComponent(),relative),
                       fm.fileExists(atPath:file.path) { continue }
                }
                let bytes: Data
                if source.inlineSVG { bytes = Data(source.content.utf8) }
                else if let data = item.data { bytes = data }
                else if let src = source.src, let embedded = NotePaste.WebImage(dataURL:src) { bytes = embedded.data }
                else { throw Failure("剪贴板中缺少图片原件。") }
                let path = try NotePaste.storeImageFile(bytes,name:item.svg ? "图片.svg" : "图片",note:note,preserveOriginal:true)
                created.append(note.deletingLastPathComponent().appendingPathComponent(path))
                let address: NSRange
                let value: String
                if let destination = source.srcRange {
                    address = destination
                    value = path
                } else {
                    let length = source.content.utf16.count
                    address = NSRange(location:source.suffixRange.location-length,length:length)
                    let title = source.title.components(separatedBy:.newlines).joined(separator:" ")
                    value = NotePaste.imageMarkdown(title,path)
                }
                output.replaceCharacters(in:NSRange(location:range.location+address.location,length:address.length),with:value)
            }
            return output as String
        } catch {
            // Roll back only files just created by this paste, never an existing image.
            for url in created { try? fm.removeItem(at:url) }
            throw error
        }
    }
}
