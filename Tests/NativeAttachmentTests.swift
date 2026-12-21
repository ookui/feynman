import AppKit

@main struct NativeAttachmentTests {
    static func main() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let pixel = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMB/ahVM1kAAAAASUVORK5CYII="
        let archive = """
        MIME-Version: 1.0
        Content-Type: multipart/related;
            boundary="parts"; start="<outer>"

        --parts
        Content-Type: text/css
        Content-Location: https://example.org/docs/style.css

        h1 { color: rgb(15, 82, 94); }
        --parts
        Content-Type: image/png
        Content-ID: <figure>
        Content-Transfer-Encoding: base64

        \(pixel)
        --parts
        Content-Type: text/html; charset=utf-8
        Content-ID: <outer>
        Content-Location: https://example.org/docs/report

        <html><title>网页</title><iframe src="cid:report"></iframe></html>
        --parts
        Content-Type: multipart/alternative; boundary=inner

        --inner
        Content-Type: text/plain

        plain
        --inner
        Content-Type: text/html; charset=utf-8
        Content-Transfer-Encoding: quoted-printable
        Content-ID: <report>
        Content-Location: https://example.org/docs/report

        <html><head><title>中文报告</title><link rel=3Dstylesheet href=3Dstyle.css></head>
        <body><h1>=E5=8C=BB=E8=8D=AF</h1><p>\(String(repeating:"临床研究结果。",count:60))</p>
        <img src=3D"cid:figure"><script>document.body.remove()</script></body></html>
        --inner--
        --parts--
        """
        let mht = directory.appendingPathComponent("测试.MHT")
        for eol in ["\n", "\r\n"] {
            try Data(archive.replacingOccurrences(of: "\n", with: eol).utf8).write(to: mht)
            let a = try NativeAttachmentArchive(url: mht)
            precondition(a.titles == ["网页", "中文报告"] && a.startPage == 1)
            let b = try NativeAttachmentRenderer(archive: a, page: a.startPage).render().text
            precondition(b.string.hasPrefix("医药\n临床研究结果。") && !b.string.contains("document.body"))
            let color = (b.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor)?.usingColorSpace(.sRGB)
            precondition(abs((color?.greenComponent ?? 0) * 255 - 82) < 0.1)
            let index = (b.string as NSString).range(of: "\u{fffc}").location
            precondition(index != NSNotFound)
            let image = b.attribute(.attachment, at: index, effectiveRange: nil) as? NSTextAttachment
            precondition(image?.image?.size.width == 1)
            let outer = try NativeAttachmentRenderer(archive: a, page: 0).render().text
            let target = outer.attribute(.link, at: 0, effectiveRange: nil) as? URL
            precondition(target?.scheme == "attachment-page" && target?.lastPathComponent == "1")
            precondition(a.localFile(mht) == nil)
        }

        let page = directory.appendingPathComponent("article.htm")
        let png = directory.appendingPathComponent("a.png")
        try Data(base64Encoded: pixel)!.write(to: png)
        let html = """
        <!doctype html><html><head><style>.hide {display:none}</style><title>测试 &amp; 表格</title></head>
        <body><article><h2 id="detail">附件</h2><p class="hide">不可见</p>
        <a href="#detail">回到顶部</a><p>收入 <strong>12</strong> 亿元</p>
        <table><tr><th>公司</th><th colspan="2">市场</th></tr><tr><td>甲</td><td>香港</td><td>美国</td></tr></table>
        <a href="https://example.org">网址</a> <a href="javascript:bad()">不安全</a>
        <img src="a.png"><svg viewBox="0 0 10 10" width="10" height="10"><rect width="10" height="10" fill="red"/></svg>
        <script>alert('脚本')</script></article></body></html>
        """
        try Data(html.utf8).write(to: page)
        let a = try NativeAttachmentArchive(url: page)
        let rendered = try NativeAttachmentRenderer(archive: a, page: 0).render()
        let b = rendered.text
        precondition(a.titles == ["测试 & 表格"] && b.string.contains("收入 12 亿元") && rendered.anchors["detail"] == 0)
        precondition(!b.string.contains("脚本") && !b.string.contains("不可见"))
        func attr(_ name: NSAttributedString.Key, _ word: String) -> Any? {
            let index = (b.string as NSString).range(of: word).location
            precondition(index != NSNotFound, word)
            return b.attribute(name, at: index, effectiveRange: nil)
        }
        precondition((attr(.link, "网址") as? URL)?.scheme == "https" && attr(.link, "不安全") == nil)
        precondition((attr(.link, "回到顶部") as? URL)?.fragment == "detail")
        let cell = (attr(.paragraphStyle, "市场") as? NSParagraphStyle)?.textBlocks.first as? NSTextTableBlock
        precondition(cell?.columnSpan == 2 && cell?.table.numberOfColumns == 3)
        precondition(b.string.filter { $0 == "\u{fffc}" }.count == 2)
        precondition(a.localFile(png) != nil && a.localFile(URL(fileURLWithPath: "/etc/hosts")) == nil)
        let link = directory.appendingPathComponent("escape")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: URL(fileURLWithPath: "/etc/hosts"))
        precondition(a.localFile(link) == nil)
        let binary = NativeAttachmentArchive.quotedPrintable(Data("=E5=8C=BB=\r\n=E8=8D=AF".utf8))
        precondition(String(decoding: binary, as: UTF8.self) == "医药")
        print("通过原生 HTML、嵌套 MHTML、离线样式、图片与 SVG、中文解码、链接、表格、脚本和目录隔离")
    }
}
