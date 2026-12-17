import AppKit
import WebKit

// Uses the production WebKit bridge and a disposable project, without an NSWindow.
@main @MainActor struct EditorInputTests {
    static func main() async throws {
        _ = NSApplication.shared
        let resources = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let project = try Files.create(root, title: "输入与保存", intent: "")
        let images = (0..<16).map { "<svg xmlns='http://www.w3.org/2000/svg'><title>图\($0)</title><circle r='5'/></svg>" }
        let paragraphs = (0..<500).map { "第\($0)段正文。" }
        let tail = (paragraphs + images + ["公式 $x^2$", "| 公司 | 进度 |\n| --- | --- |\n| 甲 | 计划 |"]).joined(separator: "\n\n")
        let original = "甲😀乙\n\n" + tail
        let entry = Entry(kind: .concepts, title: "图文", body: original)
        try Files.write(entry, in: project.url)
        let model = Workspace(initialRoot: root)
        model.open(project, at: .entry(entry.id))
        model.beginInlineNote(entry.path, mode: .rich)
        guard let draft = model.inlineNote else { throw Failure("无法打开草稿") }
        let bridge = Reader.Bridge(model)
        bridge.rich = true
        bridge.data = ReaderData(file: entry.path, body: original, marks: [], extract: false, scroll: 0,
            deletedIDs: [], deletedPaths: [], editID: draft.id, editOffset: 1, editable: true)
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.add(bridge, name: "reader")
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 960, height: 720), configuration: configuration)
        web.loadFileURL(resources.appendingPathComponent("markdown.html"), allowingReadAccessTo: resources)
        func wait(_ reason: String, _ condition: () async throws -> Bool) async throws {
            for _ in 0..<200 {
                if try await condition() { return }
                try await Task.sleep(for: .milliseconds(50))
            }
            throw Failure(reason + " " + (model.error ?? draft.status))
        }
        try await wait("加载编辑器超时") {
            (try? await web.evaluateJavaScript("typeof render === 'function' && document.readyState === 'complete'") as? Bool) == true
        }
        bridge.ready = true
        bridge.render(web)
        try await wait("图文或公式没有渲染") {
            try await web.evaluateJavaScript("document.querySelectorAll('[data-kind=sima_svg] img').length===16 && !!document.querySelector('.sima-tex svg')") as? Bool == true
        }
        let result = try await web.callAsyncJavaScript(#"""
            const field = document.querySelector('.sima-block-input');
            const last = document.querySelector('.sima-table-block');
            const observer = new MutationObserver(() => {});
            observer.observe(last, {attributes:true});
            const originalParse = SimaRender.parse;
            let parses = 0;
            SimaRender.parse = (...args) => {parses++; return originalParse(...args)};
            function compose(target,value) {
                target.dispatchEvent(new CompositionEvent('compositionstart',{bubbles:true}));
                target.setRangeText(value,target.selectionStart,target.selectionEnd,'end');
                target.dispatchEvent(new InputEvent('input',{bubbles:true,isComposing:true}));
                target.dispatchEvent(new CompositionEvent('compositionend',{bubbles:true,data:value}));
            }
            field.setSelectionRange(1,3);
            compose(field,'😁');
            compose(field,'中文');
            for (let i=0;i<30;i++) {
                field.setRangeText('字',field.selectionStart,field.selectionEnd,'end');
                field.dispatchEvent(new InputEvent('input',{bubbles:true}));
            }
            if (observer.takeRecords().length || !last.isConnected) throw Error('普通输入改写了后续节点');
            observer.disconnect();
            await new Promise(r=>setTimeout(r,400));
            SimaRender.parse = originalParse;
            if (parses) throw Error('普通输入触发全文解析');
            editor.action('edit.undo');
            editor.action('edit.redo');
            editor.locate(editor.getText().lastIndexOf('计划'));
            const cell = document.activeElement;
            if (!cell.matches('.sima-table-cell-input')) throw Error('表格偏移失效');
            cell.select();
            compose(cell,'已完成');
            return editor.getText();
        """#, arguments: [:], in: nil, contentWorld: .page)
        let expected = "甲😁中文" + String(repeating: "字", count: 30) + "乙\n\n" + tail.replacingOccurrences(of: "计划", with: "已完成")
        guard result as? String == expected else { throw Failure("编辑器正文与预期不一致") }
        try await wait("中文提交后未自动保存或索引未更新") {
            draft.text == expected && model.snapshot.resolve(entry.id)?.body == expected
        }
        guard try model.text(entry.path).map({ Document($0).body }) == expected else { throw Failure("磁盘回读错误") }
        // Simulate a refresh racing the final keystroke and navigation.
        model.scheduleNoteRefresh()
        await Task.yield()
        draft.text += "末字"
        model.go(.doc("memo.md"))
        try await Task.sleep(for: .milliseconds(200))
        guard model.inlineNote == nil, model.snapshot.resolve(entry.id)?.body == expected + "末字",
              try model.text(entry.path).map({ Document($0).body }) == expected + "末字" else { throw Failure("切页后旧索引覆盖了最新正文") }
        model.beginInlineNote("memo.md", mode: .rich)
        model.inlineNote?.text = "草稿"
        try Files.save(Files.child(project.url, "memo.md"), "外部修改", expected: "")
        guard !model.finishInlineNote(), model.inlineNote?.diskVersion == "外部修改",
              model.inlineNote?.text == "草稿", try model.text("memo.md") == "外部修改" else { throw Failure("并发保存覆盖了外部更改") }
        print("PASS 长文连续输入、中文与表情、公式、表格、撤销重做、自动保存、切页与冲突保护")
    }
}
