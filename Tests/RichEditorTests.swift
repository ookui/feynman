import AppKit
import SwiftUI
import WebKit

@main struct RichEditorTests {
    static func checkSVGClipboard() throws {
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let bytes = Data(#"<svg xmlns="http://www.w3.org/2000/svg" width="60" height="30"><circle r="8"/></svg>"#.utf8)
        let source = folder.appendingPathComponent("价值 链.SVG")
        try bytes.write(to: source)
        let file = NSPasteboardItem(), vector = NSPasteboardItem(), text = NSPasteboardItem()
        file.setString(source.absoluteString, forType: .fileURL)
        file.setString("预览", forType: .html)
        vector.setData(Data([0]), forType: .tiff)
        vector.setData(bytes, forType: NotePaste.svgType)
        text.setString(source.path, forType: .string)
        let note = folder.appendingPathComponent("note.md")
        let result = try NotePaste.originalMedia(from: [file, vector, text], beside: note) ?? ""
        let links = result.components(separatedBy: "\n")
        guard links.count == 2, links[0].hasPrefix("![价值 链.SVG](assets/"),
              links[1].hasPrefix("![图片.svg](assets/") else { throw Failure("SVG 文件或矢量剪贴板识别失败") }
        try fm.removeItem(at: source)
        for link in links {
            guard let start = link.range(of: "](assets/"), link.hasSuffix(".svg)"),
                  try Data(contentsOf: folder.appendingPathComponent("assets/" + link[start.upperBound...].dropLast())) == bytes
            else { throw Failure("保存后的 SVG 与原文件不一致") }
        }
        let path = try NotePaste.storeImageFile(bytes, name: "image", note: note, mime: "image/svg+xml")
        guard path.hasSuffix(".svg"), try Data(contentsOf: folder.appendingPathComponent(path)) == bytes
        else { throw Failure("无扩展名的 SVG 导入失败") }
        print("PASS SVG 文件粘贴、矢量优先、纯文本路径、无扩展名 SVG 与原始字节回读")
    }

    static func checkWebClipboard() throws {
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let note = folder.appendingPathComponent("note.md")
        let svg = #"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 240 120"><defs><linearGradient id="fill"/></defs><text x="4" y="20">Tempus 与 Natera</text></svg>"#
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/aV0AAAAASUVORK5CYII=")!
        func pasted(_ item: NSPasteboardItem, ext: String) throws -> (String, Data) {
            board.clearContents()
            guard board.writeObjects([item]) else { throw Failure("无法写入测试专用剪贴板") }
            let markdown = try NotePaste.markdown(from: board, beside: note) ?? ""
            guard let match = markdown.range(of: #"assets/[0-9a-f-]+\.[a-z]+"#, options: .regularExpression) else {
                throw Failure("网页图片未保存为附件：" + String(markdown.prefix(180)))
            }
            let url = folder.appendingPathComponent(String(markdown[match]))
            guard url.pathExtension == ext else { throw Failure("附件格式错误：" + url.pathExtension) }
            return (markdown, try Data(contentsOf: url))
        }
        let inline = NSPasteboardItem()
        inline.setString("<meta charset='utf-8'><div>图前" + svg + "图后</div>", forType: .html)
        let (caption, bytes) = try pasted(inline, ext: "svg")
        let xml = try XMLDocument(data: bytes, options: [.nodeLoadExternalEntitiesNever])
        guard caption.contains("图前"), caption.contains("图后"), xml.rootElement()?.uri == "http://www.w3.org/2000/svg",
              xml.rootElement()?.attribute(forName: "viewBox")?.stringValue == "0 0 240 120",
              try xml.nodes(forXPath: "//*[local-name()='linearGradient']").count == 1 else {
            throw Failure("内嵌 SVG 几何、渐变或图注缺失")
        }
        let text = NSPasteboardItem()
        text.setString(svg, forType: .string)
        guard try pasted(text, ext: "svg").1 == Data(svg.utf8) else { throw Failure("SVG 文本内容改变") }
        let uri = NSPasteboardItem()
        uri.setString("<img src='data:image/svg+xml;charset=utf-8," +
            svg.addingPercentEncoding(withAllowedCharacters: .alphanumerics)! + "'>", forType: .html)
        guard try pasted(uri, ext: "svg").1 == Data(svg.utf8) else { throw Failure("编码 SVG 导入失败") }
        let preview = "<p>竞争格局</p><a href='blob:https://chatgpt.com/preview'><img alt='对照图' src='blob:https://chatgpt.com/preview'></a>"
        let image = NSPasteboardItem()
        image.setString(preview, forType: .html)
        image.setData(png, forType: .png)
        let (body, stored) = try pasted(image, ext: "png")
        guard body.contains("竞争格局"), body.contains("![对照图]"), !body.contains("blob:"), stored == png else {
            throw Failure("带临时网址的网页预览丢失图片或图注")
        }
        let archive = NSPasteboardItem()
        archive.setPropertyList(["WebMainResource": ["WebResourceData": Data(preview.utf8), "WebResourceMIMEType": "text/html"],
            "WebSubresources": [["WebResourceURL": "blob:https://chatgpt.com/preview", "WebResourceMIMEType": "image/png",
                                 "WebResourceData": png]]], forType: .init("com.apple.webarchive"))
        guard try pasted(archive, ext: "png").1 == png else { throw Failure("网页归档中的原图未导入") }
        print("PASS 网页内嵌 SVG、SVG 源码、百分号编码、PNG 预览与归档附件回读")
    }

    @MainActor static func main() async throws {
        try checkSVGClipboard()
        if CommandLine.arguments.contains("--svg-clipboard") { return }
        try checkWebClipboard()
        if CommandLine.arguments.contains("--web-clipboard") { return }
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: directory) }
        UserDefaults.standard.set(directory.path, forKey: "workspace")
        let project = try Files.create(directory, title: "编辑回归", intent: "")
        let path = "reports/base-v1.md"
        let content = "首段有原文引文。\n\n1. 苹果\n2. 香蕉\n\n| 公司 | 市场 |\n| --- | --- |\n| 甲 | 台北 |\n\n原文有 ==重点== 和 $x^2$。"
        try Files.save(Files.child(project.url, path), content, expected: nil)
        var entity = Entry(kind: .entities, title: "引文实体")
        entity.anchors = [Anchor(report: path, quote: "原文引文")]
        try Files.write(entity, in: project.url)
        let model = Workspace()
        model.open(project)
        model.go(.doc(path))
        let window = NSWindow(contentRect: .init(x:0,y:0,width:850,height:600), styleMask:.titled, backing:.buffered, defer:false)
        window.contentView = NSHostingView(rootView: ProjectDetail(m:model,p:project))
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }

        func wait(_ expression: String) async throws {
            for _ in 0..<180 {
                if (try? await model.readerWeb?.evaluateJavaScript(expression) as? Bool) == true { return }
                try await Task.sleep(for: .milliseconds(50))
            }
            throw Failure("超时 " + expression + " " + (model.error ?? ""))
        }
        func run(_ script: String) async throws {
            guard let web = model.readerWeb else { throw Failure("阅读器未就绪") }
            _ = try await web.evaluateJavaScript(script + ";true")
        }
        if let attachment = ProcessInfo.processInfo.environment["FEYNMAN_TEST_LPP"] {
            // Exercise the same reference-page route used by the sidebar, using a temporary project.
            let id = try Files.registerFile(URL(fileURLWithPath: attachment), mode: .copy, ownerID: nil, in: project.url)
            model.refresh()
            model.go(.entry(id))
            func attachmentWeb(in view: NSView?) -> WKWebView? {
                if let web = view as? WKWebView, web.navigationDelegate is HTMLAttachmentView.Coordinator { return web }
                return view?.subviews.lazy.compactMap { attachmentWeb(in: $0) }.first
            }
            var attachmentView: WKWebView?
            for _ in 0..<150 {
                if let web = attachmentWeb(in: window.contentView),
                   (try? await web.evaluateJavaScript("!!document.querySelector('#scene ellipse')") as? Bool) == true {
                    attachmentView = web
                    break
                }
                try await Task.sleep(for: .milliseconds(60))
            }
            guard let web = attachmentView else { throw Failure("HTML 附件未绘制首帧") }
            let passed = try await web.callAsyncJavaScript("""
                const play = document.querySelector('#play'), seek = document.querySelector('#seek'), scene = document.querySelector('#scene');
                // A locked or occluded desktop suspends WebKit's display clock. In that case
                // feed the page the same ordered frame callbacks without changing the attachment.
                const hidden = document.hidden;
                let frame, ticket = 0;
                if (hidden) {
                    window.requestAnimationFrame = callback => { frame = callback; return ++ticket };
                    window.cancelAnimationFrame = id => { if (id === ticket) frame = null };
                }
                const advance = now => { const callback = frame; frame = null; callback?.(now) };
                const start = scene.innerHTML;
                play.click();
                if (hidden) { advance(0); advance(100); advance(200) }
                else await new Promise(resolve => setTimeout(resolve, 500));
                if (+seek.value === 0 || start === scene.innerHTML) return 'play';
                play.click();
                const paused = scene.innerHTML;
                if (hidden) advance(300);
                else await new Promise(resolve => setTimeout(resolve, 200));
                if (paused !== scene.innerHTML) return 'pause';
                seek.value = '900';
                seek.dispatchEvent(new Event('input'));
                if (scene.innerHTML === paused || document.querySelector('#count').textContent !== '5 / 5') return 'seek';
                return hidden ? 'PASS controlled frames' : 'PASS display clock';
                """, arguments: [:], in: nil, contentWorld: .page)
            guard let result = passed as? String, result.hasPrefix("PASS ") else { throw Failure("HTML 附件 " + String(describing: passed)) }
            print(result + " LPP 附件首帧、播放、暂停、进度跳转")
            model.go(.doc(path))
            try await wait("!!state?.editable")
            guard let note = model.readerWeb as? NoteWebView else { throw Failure("缺少正文视图") }
            try await run("""
                const testRange=document.createRange();testRange.selectNodeContents(article.querySelector('p'));
                getSelection().removeAllRanges();getSelection().addRange(testRange);
                document.dispatchEvent(new Event('selectionchange'))
                """)
            try await wait("!Array.from(bar.querySelectorAll('button')).some(b=>['高亮','颜色…'].includes(b.textContent))")
            let menu = NSMenu()
            menu.addItem(withTitle: "Copy", action: NSSelectorFromString("copy:"), keyEquivalent: "")
            let press = NSEvent.mouseEvent(with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
                                           windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
            note.willOpenMenu(menu, with: press)
            guard let color = menu.item(withTitle: "颜色…"), let action = color.action,
                  menu.item(withTitle: "高亮") != nil, NSApp.sendAction(action, to: color.target, from: color) else {
                throw Failure("选区右键菜单缺少高亮命令")
            }
            try await wait("!!document.querySelector('.highlight-picker[open]')")
            try await run("document.querySelector('.highlight-picker [data-hl=org]').click()")
            try await wait("!!article.querySelector('mark[data-hl=org]')")
            print("PASS 左键划选、原生右键菜单选色与应用到原选区")
            return
        }
        if let fixture = ProcessInfo.processInfo.environment["FEYNMAN_TEST_VIDEO"] {
            let movie = URL(fileURLWithPath: fixture)
            let bytes = try Data(contentsOf: movie)
            let report = try Files.child(project.url, path)
            for (raw, title) in [("---\ntitle: 正式报告\n---\n# 摘要", "正式报告"),
                                 ("示例\n\n```md\n# 示例中的标题\n```\n\n# 行业深研", "行业深研"),
                                 ("行业分析\n========", "行业分析"), ("尚无标题。", "base-v1")] {
                try Files.save(report, raw, expected: try Files.contents(report))
                guard try Files.scan(project.url).pageTitle(path) == title else { throw Failure("报告标题解析失败") }
            }
            try Files.save(report, content, expected: try Files.contents(report))
            print("PASS 报告标题、代码块排除、标题回退")
            try await wait("typeof article !== 'undefined' && !!state?.editable")
            guard let web = model.readerWeb, let bridge = web.navigationDelegate as? Reader.Bridge else { throw Failure("缺少阅读器") }
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            bridge.pasteboard = board
            let item = NSPasteboardItem()
            item.setString(movie.absoluteString, forType: .fileURL)
            guard board.writeObjects([item]) else { throw Failure("测试剪贴板写入失败") }
            try await run("article.querySelector('li').click()")
            try await wait("typeof editor !== 'undefined' && !!editor")
            try await run("editor.locate(editor.getText().length)")
            let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: "v", charactersIgnoringModifiers: "v", isARepeat: false, keyCode: 9)!
            web.keyDown(with: key)
            try await wait("editor.getText().includes('<video controls') && document.querySelector('video')?.readyState >= 1")
            try await run("window.v = document.querySelector('video'); v.currentTime = v.duration / 2")
            try await wait("v.videoWidth > 0 && !v.seeking && v.currentTime > 0")
            try await run("v.muted = true; v.play().catch(e => window.playError = String(e))")
            try await wait("!v.paused && v.currentTime > v.duration / 2")
            try await run("v.pause()")
            guard model.finishInlineNote() else { throw Failure("视频粘贴保存失败") }
            try await wait("typeof article !== 'undefined' && article.querySelector('video')?.readyState >= 1")
            let script = """
              const data = Uint8Array.from(atob(payload), c => c.charCodeAt(0));
              const transfer = new DataTransfer();
              transfer.items.add(new File([data], name, {type: mime}));
              article.dispatchEvent(new DragEvent('drop', {bubbles:true, cancelable:true, dataTransfer:transfer}));
              return true;
            """
            let _: Any? = try await web.callAsyncJavaScript(script, arguments:["payload": bytes.base64EncodedString(),
                "name":movie.lastPathComponent, "mime":NoteVideo.mime(movie.pathExtension)!], in:nil,contentWorld:.page)
            try await wait("typeof editor !== 'undefined' && document.querySelectorAll('video').length === 2")
            guard model.finishInlineNote() else { throw Failure("视频拖入保存失败") }
            try await wait("typeof article !== 'undefined' && [...article.querySelectorAll('video')].filter(v => v.readyState >= 1 && v.videoWidth > 0).length === 2")
            let videoReference = model.snapshot.entries.filter { $0.kind == .references && $0.title == movie.lastPathComponent }
            guard videoReference.count == 1, let ref = videoReference.first, let key = ref.assets.first,
                  key.hasPrefix("project:references/files/"), model.snapshot.citations[ref.id]?.contains(path) == true,
                  try Data(contentsOf: model.assetURL(key)) == bytes else { throw Failure("视频副本或页面关联错误") }
            let memo = try Files.child(project.url, "memo.md")
            let again = try PageAttachment.insert(movie, name: movie.lastPathComponent, beside: memo)
            let playerOnly = again.components(separatedBy: "\n\n")[0]
            try Files.save(memo, playerOnly, expected: try Files.contents(memo))
            let second = try Files.scan(project.url)
            guard second.citations[ref.id]?.isSuperset(of: [path, "memo.md"]) == true else { throw Failure("两个页面引用同一视频失败") }
            try Files.save(memo, "", expected: playerOnly)
            guard try Files.scan(project.url).citations[ref.id]?.contains("memo.md") == false else { throw Failure("已删除的页面引用仍存在") }

            let name = "成本 [一] 100% #.txt"
            let _: Any? = try await web.callAsyncJavaScript(script, arguments:["payload":Data("甲".utf8).base64EncodedString(),
                "name":name, "mime":"text/plain"], in:nil,contentWorld:.page)
            try await wait("typeof editor !== 'undefined' && editor.getText().includes('.txt](')")
            guard model.finishInlineNote() else { throw Failure("附件未保存") }
            guard let doc = model.snapshot.entries.first(where: { $0.title == name }), let asset = doc.assets.first,
                  model.snapshot.citations[doc.id]?.contains(path) == true,
                  try Data(contentsOf: model.assetURL(asset)) == Data("甲".utf8) else { throw Failure("普通附件或反向引用错误") }
            let other = directory.appendingPathComponent(name)
            try Data("乙".utf8).write(to: other)
            let otherLink = try PageAttachment.insert(other, name: name, beside: memo)
            guard !otherLink.contains(doc.id), try Files.scan(project.url).entries.filter({ $0.title == name }).count == 2
            else { throw Failure("同名不同内容被覆盖") }
            print("PASS 视频粘贴与拖放、播放、References 去重、双页反链、删除引用、普通文件和同名不同内容")
            return
        }
        try await wait("document.querySelector('mark[role=button]')?.textContent==='原文引文'")
        try await wait("document.querySelector('.sima-tex svg') != null")
        try await run("article.querySelector('li').click()")
        try await wait("typeof editor !== 'undefined' && !!document.querySelector('.sima-block-input')")
        if CommandLine.arguments.contains("--web-paste-window") {
            guard let web = model.readerWeb, let bridge = web.navigationDelegate as? Reader.Bridge else { throw Failure("缺少编辑器") }
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            bridge.pasteboard = board
            board.setString("<div><svg xmlns='http://www.w3.org/2000/svg' width='128' height='64'><rect width='128' height='64' fill='blue'/></svg></div>", forType: .html)
            func commandV() {
                let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    characters: "v", charactersIgnoringModifiers: "v", isARepeat: false, keyCode: 9)!
                web.keyDown(with: key)
            }
            try await run("editor.locate(0)")
            commandV()
            try await wait("editor.getText().startsWith('![图片](assets/') && editor.getText().includes('.svg)')")
            if let input = ProcessInfo.processInfo.environment["FEYNMAN_TEST_PNG"] {
                let png = try Data(contentsOf: URL(fileURLWithPath: input))
                let item = NSPasteboardItem()
                item.setString("<p>图注</p><img alt='肿瘤检测' src='blob:https://chatgpt.com/preview'>", forType: .html)
                item.setData(png, forType: .png)
                board.clearContents()
                guard board.writeObjects([item]) else { throw Failure("测试图片未复制") }
                try await run("editor.locate(editor.getText().length)")
                commandV()
                try await wait("editor.getText().includes('![肿瘤检测](assets/') && editor.getText().includes('.png)')")
            }
            guard model.finishInlineNote() else { throw Failure("图片粘贴后保存失败") }
            try await wait("typeof article !== 'undefined' && article.querySelector('img[src*=svg]')?.naturalWidth === 128")
            if ProcessInfo.processInfo.environment["FEYNMAN_TEST_PNG"] != nil {
                try await wait("article.querySelector('img[src*=png]')?.naturalWidth > 0")
            }
            print("PASS 原生 WebKit 正文 ⌘V、保存及重新渲染")
            return
        }
        try await run("""
          window.key = (name, extra={}) => document.activeElement.dispatchEvent(
            new KeyboardEvent('keydown', {key:name, bubbles:true, cancelable:true, ...extra}));
          editor.locate(editor.getText().indexOf('香蕉')+2); key('Tab');
        """)
        try await wait("editor.getText().includes('   1. 香蕉')")
        try await run("key('Tab',{shiftKey:true})")
        try await wait("!editor.getText().includes('   1. 香蕉')")
        try await run("editor.action('edit.undo');editor.action('edit.undo')")
        try await wait("editor.getText().includes('2. 香蕉')")
        try await run("editor.locate(editor.getText().indexOf('苹果')+2);key('Enter')")
        try await wait("editor.getText().includes('1. 苹果\\n2. \\n3. 香蕉')")
        try await run("editor.action('edit.undo');editor.locate(1);key('Enter')")
        try await wait("editor.getText().startsWith('首\\n\\n段')")
        try await run("editor.action('edit.undo');editor.locate(1);key('Enter',{shiftKey:true})")
        try await wait("editor.getText().startsWith('首  \\n段')")
        try await run("editor.action('edit.undo');editor.locate(0,2)")
        model.editorCommand("format.bold")
        try await wait("editor.getText().startsWith('**首段**')")
        try await wait("document.querySelector('.sima-table-block table') != null")
        try await run("editor.locate(editor.getText().indexOf('台北')+1)")
        model.editorCommand("table.columnRight")
        try await wait("document.querySelectorAll('.sima-table th').length === 3")
        try await run("editor.action('edit.undo');editor.locate(editor.getText().indexOf('台北')+1);key('a',{metaKey:true});key('Backspace')")
        try await wait("!editor.getText().includes('| 台北 |')")
        try await run("editor.action('edit.undo')")
        try await wait("editor.getText().includes('| 台北 |')")
        try await run("""
          const transfer = new DataTransfer();
          transfer.items.add(new File(['<svg xmlns="http://www.w3.org/2000/svg" width="60" height="30"/>'],'价值链.svg',{type:'image/svg+xml'}));
          document.querySelector('.sima-end-entry').dispatchEvent(new DragEvent('drop',{bubbles:true,cancelable:true,dataTransfer:transfer}));
        """)
        try await wait("editor.getText().includes('![价值链.svg](assets/') && document.querySelector('.sima-sized-image img')?.naturalWidth > 0")
        guard model.finishInlineNote(), let saved = try model.text(path), saved.contains("**首段**"), saved.contains("![价值链.svg](assets/") else {
            throw Failure("保存后回读失败")
        }
        try await wait("typeof article !== 'undefined' && !!article.querySelector('mark[role=button]') && !!article.querySelector('img')")
        try await run("article.querySelector('td').click()")
        try await wait("document.activeElement.classList.contains('sima-table-cell-input')")
        guard model.finishInlineNote() else { throw Failure("单元格编辑退出失败") }
        try await wait("typeof article !== 'undefined' && !!article.querySelector('mark[role=button]')")
        try await run("article.querySelector('mark[role=button]').click()")
        for _ in 0..<100 where model.place != .entry(entity.id) { try await Task.sleep(for:.milliseconds(30)) }
        guard model.place == .entry(entity.id) else { throw Failure("引文跳转失败") }
        // Exercise the shipping rich editor with AppKit mouse drags and the Delete key.
        let first = "前段保留。这几十个中文字用于验证编辑状态下的鼠标拖选，可以一次删除选中的全部文字。"
        let middle = "第二段在这里继续。"
        let last = "末段保留原文。"
        let original = [first, middle, last].joined(separator: "\n\n")
        let selectionNote = Entry(kind: .concepts, title: "编辑选区", body: original)
        try model.store(selectionNote)
        model.go(.entry(selectionNote.id))
        try await wait("typeof article !== 'undefined' && article.querySelectorAll('p').length===3")
        try await run("article.querySelector('p').click()")
        try await wait("typeof editor !== 'undefined' && document.activeElement.tagName==='TEXTAREA'")
        guard let web = model.readerWeb else { throw Failure("缺少选区测试视图") }
        func gesture(_ points: [Double]) async throws {
            guard let web = model.readerWeb else { throw Failure("缺少鼠标测试视图") }
            // Synthesized AppKit drags do not set the hardware button mask.
            // Supply the held left button only during this test gesture.
            _ = try await web.evaluateJavaScript("""
              (() => {
                const held = event => {
                  if (!event.buttons) Object.defineProperty(event,'buttons',{value:1});
                };
                window.addEventListener('mousemove',held,true);
                window.addEventListener('mouseup',()=>window.removeEventListener('mousemove',held,true),
                  {capture:true,once:true});
              })()
              """)
            let types: [NSEvent.EventType] = [.leftMouseDown,.leftMouseDragged,.leftMouseDragged,.leftMouseUp]
            for (i,type) in types.enumerated() {
                let t = [0.0,0.5,1.0,1.0][i]
                let x = points[0]+(points[2]-points[0])*t, y = points[1]+(points[3]-points[1])*t
                let at = web.convert(NSPoint(x:x,y:web.isFlipped ? y : web.bounds.height-y),to:nil)
                let event = NSEvent.mouseEvent(with:type,location:at,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
                                               windowNumber:window.windowNumber,context:nil,eventNumber:i+1,clickCount:1,pressure:1)!
                switch type {
                case .leftMouseDown: web.mouseDown(with:event)
                case .leftMouseDragged: web.mouseDragged(with:event)
                default: web.mouseUp(with:event)
                }
                try await Task.sleep(for:.milliseconds(75))
            }
        }
        func drag(_ start: (Int,Int), _ end: (Int,Int)) async throws {
            let points = try await web.evaluateJavaScript("""
                (() => {
                  const nodes = [...document.querySelectorAll('.sima-block')].filter(b=>b.dataset.kind!=='blank');
                  function point(n, offset) {
                    const el = nodes[n].querySelector('.sima-text-mirror,p');
                    const r = document.createRange();
                    r.setStart(el.firstChild,offset);r.collapse(true);
                    const box = r.getBoundingClientRect();
                    return [box.x,box.y+box.height/2];
                  }
                  return [...point(\(start.0),\(start.1)), ...point(\(end.0),\(end.1))];
                })()
                """) as! [Double]
            try await gesture(points)
        }
        func deleteAndCheck(_ start: Int, _ end: Int) async throws {
            try await wait("Math.min(editor.getState().selection.anchor,editor.getState().selection.head)===\(start) && Math.max(editor.getState().selection.anchor,editor.getState().selection.head)===\(end)")
            let key = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
                windowNumber:window.windowNumber,context:nil,characters:"\u{7f}",charactersIgnoringModifiers:"\u{7f}",isARepeat:false,keyCode:51)!
            web.keyDown(with:key)
            let expected = (original as NSString).replacingCharacters(in:NSRange(location:start,length:end-start),with:"")
            try await wait("editor.getText()===\(try json(expected))")
            try await run("editor.action('edit.undo')")
            try await wait("editor.getText()===\(try json(original))")
        }
        try await drag((0,5),(0,36))
        try await deleteAndCheck(5,36)
        try await run("editor.locate(3)")
        try await drag((0,3),(2,2))
        let lastOffset = original.utf16.count-last.utf16.count+2
        try await deleteAndCheck(3,lastOffset)
        try await run("editor.locate(2)")
        try await drag((2,2),(0,3))
        try await deleteAndCheck(3,lastOffset)
        try await run("editor.locate(1)")
        try await drag((1,1),(2,2))
        try await deleteAndCheck(first.utf16.count+3,lastOffset)
        guard model.finishInlineNote(), try Files.scan(project.url).resolve(selectionNote.id)?.body == original else {
            throw Failure("拖选删除并撤销后正文回读失败")
        }
        print("PASS 原生 WebKit 段内、跨段、反向拖选删除与撤销")
        let rows = ["- 第一，**它不需要免疫动物**。这是截图中带有行内粗体的长列表项。点击第一行或已经换行的文字，都只应该编辑这一项，后面的项目继续保留排版。",
                    "- 第二，**它的难点和 AbCellera 正好相反**。这里继续使用正文的字号。",
                    "- 第三，**比较结果**。" + String(repeating:"这一段中文用于测试自动换行后的列表行首位置。",count:4),
                    "- 第四，**其余文字**保留原来的格式。"]
        let loose = "## AbCellera 和 Absci 的异同\n\n几点区别：\n\n" + rows.joined(separator:"\n\n\n")
        let listNote = Entry(kind:.concepts,title:"列表行距",body:loose)
        try model.store(listNote)
        model.go(.entry(listNote.id))
        try await wait("typeof article !== 'undefined' && article.querySelectorAll('li').length===4")
        func mousePoints(_ script: String) async throws -> [Double] {
            guard let points = try await model.readerWeb?.evaluateJavaScript("(() => {" + script + "})()") as? [Double]
            else { throw Failure("无法定位列表项") }
            return points
        }
        // Enter through the reading view, then click the gutter of a different item.
        try await gesture(mousePoints("""
          const r=article.querySelectorAll('li')[1].getBoundingClientRect();
          return [r.left-2,r.top+10,r.left-1,r.top+10];
        """))
        try await wait("typeof editor !== 'undefined' && document.activeElement.value===\(try json(rows[1]))")
        try await run("""
          editor.goToBeginning();
          window.glyph=(el,word,skip=0)=>{
            const tree=document.createTreeWalker(el,NodeFilter.SHOW_TEXT);
            while(tree.nextNode()){
              const n=tree.currentNode,i=n.data.indexOf(word);
              if(i<0)continue;
              const r=document.createRange();r.setStart(n,i+skip);r.setEnd(n,i+skip+1);
              return r.getBoundingClientRect();
            }
            throw Error('找不到 '+word);
          };
          window.thirdPosition=()=>{
            const b=glyph(document.querySelectorAll('.sima-block li')[2],'第三');
            const doc=document.querySelector('.sima-document').getBoundingClientRect();
            return [b.x-doc.x,b.y-doc.y];
          };
          window.beforePosition=thirdPosition();
          window.rowGap=()=>{const rows=document.querySelectorAll('.sima-block li');
            return rows[2].getBoundingClientRect().top-rows[0].getBoundingClientRect().top};
          window.gapBefore=rowGap();
        """)
        try await gesture(mousePoints("""
          const r=document.querySelectorAll('.sima-block li')[2].getBoundingClientRect();
          return [r.left-3,r.top+9,r.left+1,r.top+10];
        """))
        try await wait("document.activeElement.value===\(try json(rows[2])) && editor.getState().selection.anchor===editor.getState().selection.head")
        try await wait("document.querySelectorAll('.sima-block li strong').length===3 && Math.abs(rowGap()-gapBefore)<2")
        try await wait("thirdPosition().every((v,i)=>Math.abs(v-beforePosition[i])<2) && getComputedStyle(document.querySelectorAll('.sima-block li')[2]).listStyleType==='none' && getComputedStyle(document.querySelectorAll('.sima-block li')[1]).listStyleType!=='none'")
        try await run("editor.action('insertText','测');editor.action('edit.undo')")
        try await wait("editor.getText()===\(try json(loose))")
        try await run("""
          editor.goToBeginning();
          window.typeMetrics=()=>['h2','.sima-block p','li p','li strong'].map(s=>{
            const style=getComputedStyle(document.querySelector(s));
            return [style.fontSize,style.fontWeight,style.lineHeight].join('/');
          }).join(',');
          window.beforeMetrics=typeMetrics();
          editor.locate(3);
        """)
        try await gesture(mousePoints("""
          const h=glyph(document.querySelector('.sima-text-mirror'),'AbCellera'),
                p=glyph(document.querySelectorAll('.sima-block li')[1],'第二');
          return [h.left+.1,h.top+h.height/2,p.right-.1,p.top+p.height/2];
        """))
        try await wait("document.activeElement.classList.contains('sima-range-input') && typeMetrics()===beforeMetrics && document.querySelectorAll('.sima-block li strong').length===4 && CSS.highlights.get('sima-selection').size===1")
        try await wait("editor.getState().selection.anchor===3 && editor.getState().selection.head===editor.getText().indexOf('第二')+1")
        try await run("""
          editor.action('insertText','替换');
          editor.action('edit.undo');
        """)
        try await wait("typeMetrics()===beforeMetrics && editor.getText()===\(try json(loose))")
        try await run("editor.locate(editor.getText().indexOf('第二'))")
        try await wait("document.activeElement.value===\(try json(rows[1])) && document.querySelectorAll('.sima-block li strong').length===3")
        guard model.finishInlineNote(), try Files.scan(project.url).resolve(listNote.id)?.body == loose else {
            throw Failure("单击或撤销改变了列表的原始空行")
        }
        print("PASS 原生 WebKit 列表行首轻拖、单项编辑、相邻项间距与 Markdown 回读")
        print("PASS WebKit 正文、Tab/Shift-Tab、段落拆分与软换行、格式、表格、撤销、SVG 拖入、文件回读与原文引文导航")
    }
}
