import AppKit

@main @MainActor struct NativeImageReferenceTests {
    static func main() async throws {
        _ = NSApplication.shared
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let project = try Files.create(root, title: "图片引用", intent: "")
        let model = Workspace(initialRoot: root)
        model.open(project)
        let path = "memo.md"
        let note = try model.documentURL(path)
        let assets = note.deletingLastPathComponent().appendingPathComponent("assets")
        let xml = #"<svg width="50" height="40" xmlns="http://www.w3.org/2000/svg"><title>图 / 一</title><rect width="8" height="8"/></svg>"#
        let drawing = NativeMediaSource(xml + "{width=222}{align=center}")
        let image = try await NativeMediaImage.load(drawing, url: nil)
        let external = NativeMediaSource(#"<img alt='图' src="assets/A.svg">{width=83}"#)
        @MainActor func valid(_ s: NativeMediaSource, _ value: String, save: Bool = false) throws -> String {
            try s.validatedImageReference(value, model: model, path: path, loaded: image, materialize: save)
        }
        func check(_ success: Bool, _ message: String) throws { if !success { throw Failure(message) } }
        let suggested = drawing.proposedImageReference(note: note, loaded: nil) ?? ""
        try check(suggested.hasSuffix(".svg){width=222}{align=center}") && !suggested.contains("<"), "内嵌 SVG 预览错误")
        let md = "![图](assets/A.svg){width=222}{align=center}"
        try check(try valid(drawing, md) == md && !fm.fileExists(atPath: assets.path), "预览写入了文件")
        for raw in ["![图](assets/../A.svg)", "![](assets/%2E%2E%2Fescape.svg)", "![](assets/B.png)", "![](https://example.org/A.svg)"] {
            try check((try? valid(drawing, raw, save: true)) == nil, "非法内嵌目标 " + raw)
        }
        _ = try valid(drawing, md, save: true)
        let file = assets.appendingPathComponent("A.svg")
        try check(try Data(contentsOf: file) == Data(xml.utf8), "图片内容被修改")
        try check((try? valid(drawing, md, save: true)) == nil, "覆盖同名文件")
        let html = external.proposedImageReference(note: note, loaded: nil) ?? ""
        for raw in [html, md, #"![另图](assets/A.svg "原始说明"){align=right}"#, "![](https://example.org/image?k=1)"] {
            try check(try valid(external, raw) == raw, "外部引用未保留 " + raw)
        }
        try Data("文字".utf8).write(to: assets.appendingPathComponent("bad.png"))
        for raw in [md + md, html + html, "<img src='assets/A.svg' src='bad'>", "<img src='assets/A.svg'>文字", "<video src='assets/A.svg'>",
                    "![a](assets/bad.png)", "![](../../../../A.svg)", "![](assets/missing.svg)", "![](javascript:alert(1))"] {
            try check((try? valid(external, raw)) == nil, "非法外部目标 " + raw)
        }
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 12, pixelsHigh: 9, bitsPerSample: 8,
                                          samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                          bytesPerRow: 0, bitsPerPixel: 0),
              let png = bitmap.representation(using: .png, properties: [:]) else { throw Failure("位图样本失败") }
        let embedded = NativeMediaSource("![](data:image/jpeg;base64," + png.base64EncodedString() + ")")
        let loaded = try await NativeMediaImage.load(embedded, url: nil)
        let hint = embedded.proposedImageReference(note: note, loaded: loaded) ?? ""
        try check(hint.hasSuffix(".png)") && !hint.contains("base64"), "误信数据 URI 的格式声明")
        _ = try embedded.validatedImageReference("![](assets/test.png)", model: model, path: path, loaded: loaded, materialize: true)
        try check(try Data(contentsOf: assets.appendingPathComponent("test.png")) == png, "位图内容被改写")
        _ = try valid(external, "![](assets/test.png)")
        print("通过外部及内嵌图片引用、预览无写入、原始字节保存、格式与路径检查")
    }
}
