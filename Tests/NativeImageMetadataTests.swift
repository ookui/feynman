import AppKit

@main @MainActor struct NativeImageMetadataTests {
    static func main() throws {
        let row = UUID().uuidString
        let meta = ImageMetadata(row: row, weight: 1.25, title: "正常细胞 🧪",
            caption: "结构完整；形态稳定。\n%2F | --> <img> ![a](x) **A** ; \"图\"\u{2028}尾")
        precondition(ImageMetadata().suffix.isEmpty)
        precondition(meta.suffix.contains("正常细胞") && !meta.suffix.contains("|"))
        precondition(meta.suffix.rangeOfCharacter(from: .newlines) == nil)
        precondition(meta.suffix.components(separatedBy: "-->").count == 2)
        let markdown = #"![原图](<assets/a b.svg> "原始标题")"#
        let html = #"<img alt="原图" src="assets/a b.svg">"#
        let svg = "<svg xmlns='http://www.w3.org/2000/svg' width='80' height='80'>\n<title>原图</title>\n</svg>"
        let layout = "{width=210}{align=center}"
        for image in [markdown, html, svg] {
            let original = "  " + image + layout + "  "
            let raw = NativeMediaSource(original).withMetadata(meta)
            let source = NativeMediaSource(raw)
            precondition(source.content == image && source.title == "原图" && source.metadata == meta)
            precondition(source.suffix == layout + meta.suffix)
            precondition(source.width == 210 && source.alignment == "center")
            precondition(source.replacingSuffix(source.suffix) == raw)
            precondition(source.withMetadata(ImageMetadata()) == original)
            let resized = NativeMediaSource(source.withLayout(width: 140, alignment: "left"))
            precondition(resized.metadata == meta && resized.content == image && resized.width == 140)
            if let range = source.srcRange {
                precondition((raw as NSString).substring(with: range) == "assets/a b.svg")
            }
            if image == svg {
                let prefix = (raw as NSString).range(of: "  <svg")
                let range = NativeSVGBlock.range(in: raw, storage: NSAttributedString(string: raw), prefix: prefix)
                precondition(range == NSRange(location: 0, length: raw.utf16.count))
            } else {
                let range = NSRange(location: 0, length: raw.utf16.count)
                precondition(NativeNoteBlock.records.firstMatch(in: raw, range: range)?.range == range)
            }
        }
        let captionOnly = ImageMetadata(caption: "说明 👨‍👩‍👧‍👦")
        precondition(NativeMediaSource(markdown + captionOnly.suffix).metadata == captionOnly)
        precondition(ImageMetadata().singleLine.isEmpty && captionOnly.singleLine == captionOnly.caption)
        precondition(ImageMetadata(title: " 图一 ").singleLine == "图一")
        let old = ImageMetadata(row: row, weight: 1.25, title: " 正常细胞 🧪 ", caption: "结构\r\n 完整")
        precondition(old.singleLine == "正常细胞 🧪 · 结构 完整" && ImageMetadata.decode(old.suffix) == old)
        precondition(ImageMetadata(title: "图\t一", caption: " 图 一 ").singleLine == "图 一")
        let updated = old.replacingCaption(" \t新  注释 \r\n\t  🧪\u{2028}\u{2029} 细胞 \n")
        precondition(updated == ImageMetadata(row: row, weight: 1.25, caption: "新  注释 🧪 细胞"))
        precondition(ImageMetadata.decode(updated.suffix).replacingCaption("  ") == ImageMetadata(row: row, weight: 1.25))

        _ = NSApplication.shared
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let project = try Files.create(root, title: "图注", intent: "")
        let model = Workspace(initialRoot: root)
        model.open(project)
        let path = "memo.md"
        let note = try model.documentURL(path)
        let drawing = NativeMediaSource(svg + layout + meta.suffix)
        let proposal = drawing.proposedImageReference(note: note, loaded: nil) ?? ""
        precondition(proposal.hasSuffix(layout) && !proposal.contains("<!--"))
        let saved = try drawing.validatedImageReference(proposal, model: model, path: path, loaded: nil, materialize: true)
        precondition(saved == proposal + meta.suffix)
        let file = NativeMediaSource(saved)
        precondition(file.proposedImageReference(note: note, loaded: nil) == proposal)
        let newReference = "![改名](https://example.org/photo.jpg)"
        let edited = try file.validatedImageReference(newReference, model: model, path: path, loaded: nil)
        precondition(edited == newReference + meta.suffix)
        print("通过图片行与图注往返、特殊字符、原图尺寸、切换引用及 SVG 另存检查")
    }
}
