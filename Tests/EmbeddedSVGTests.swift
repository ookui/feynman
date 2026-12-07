import AppKit
import WebKit

private final class ReaderBridge: NSObject, WKScriptMessageHandler {
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {}
}

@main struct EmbeddedSVGTests {
    struct Failure: Error { let message: String }
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        let resources = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let svg = try CommandLine.arguments.count > 2 ? String(contentsOfFile: CommandLine.arguments[2], encoding: .utf8) : """
        <svg viewBox='0 0 80 40' xmlns='http://www.w3.org/2000/svg'>
        <title>示意图</title>

        <circle r='5'><animate attributeName='r' values='1;5;1' dur='1s'/></circle>
        </svg>
        """
        let config = WKWebViewConfiguration()
        config.userContentController.add(ReaderBridge(), name:"reader")
        let web = WKWebView(frame:CGRect(x:0,y:0,width:900,height:650), configuration:config)
        for page in ["reader","markdown"] {
            web.loadFileURL(resources.appendingPathComponent(page + ".html"), allowingReadAccessTo:resources)
            for _ in 0..<150 {
                if (try? await web.evaluateJavaScript("location.pathname.endsWith('/" + page + ".html') && typeof render === 'function' && document.readyState === 'complete'") as? Bool) == true { break }
                try await Task.sleep(for:.milliseconds(80))
            }
            let script = #"""
                const check = (ok, message) => { if (!ok) throw Error(message); };
                const body = '图前\n\n' + svg + '\n\n图后\n\n```xml\n<svg/>\n```';
                const data = {file:'svg.md',body,marks:[],scroll:0,editable:true};
                const fire = (node,type,extra={}) => node.dispatchEvent(new MouseEvent(type,{bubbles:true,button:0,...extra}));
                if (page === 'reader') {
                    render(data);
                    const image = article.querySelector('img');
                    await image.decode();
                    check(image.naturalWidth && article.querySelector('code').textContent.includes('<svg/>'), '阅读图或代码示例');
                    fire(image,'mousedown'); fire(image,'click');
                    check(!imageLine.hidden && imageLine.readOnly, '阅读时查看图源');
                    fire(image,'mouseout',{relatedTarget:imageLine});
                    check(!imageLine.hidden, '移动到源码栏');
                    fire(imageLine,'mouseout',{relatedTarget:article});
                    check(imageLine.hidden && image.isConnected, '移走后恢复阅读图');
                    fire(image,'mousedown'); fire(image,'click'); fire(article,'mousedown');
                    check(imageLine.hidden && state.body===body, '点击空白处后恢复阅读图');
                } else {
                    render({...data,editID:'svg-edit',editOffset:0});
                    const block = () => document.querySelector('[data-kind="sima_svg"]');
                    const image = () => block()?.querySelector('img');
                    check(image(),'编辑器首次绘图 ' + block()?.outerHTML.slice(0,220));
                    await image().decode();
                    const enter = () => {
                        fire(image(),'click');
                        const input=block().querySelector('textarea');
                        check(input?.value === svg, '点击图显示原始 SVG');
                        return input;
                    };
                    enter();
                    fire(block(),'mouseleave');
                    check(image(),'鼠标移走后的图 ' + block()?.outerHTML.slice(0,220));
                    await image().decode();
                    check(editor.getText()===body, '鼠标移走改变正文');
                    const field=enter();
                    field.value=svg.replace('</svg>','<desc>已编辑</desc></svg>');
                    field.dispatchEvent(new Event('input',{bubbles:true}));
                    fire(document.querySelector('.sima-document'),'click');
                    await Promise.resolve();
                    check(image(),'点击空白后的图 ' + block()?.outerHTML.slice(0,220));
                    await image().decode();
                    check(decodeURIComponent(image().src).includes('<desc>已编辑</desc>') &&
                        editor.getText()===body.replace(svg,field.value), '点击空白后显示编辑结果');
                    check(document.querySelector('pre code').textContent.includes('<svg/>'), '代码示例被误渲染');
                }
                return true;
            """#
            let passed: Bool = try await withCheckedThrowingContinuation { continuation in
                web.callAsyncJavaScript(script, arguments:["page":page,"svg":svg], in:nil, in:.page) { result in
                    continuation.resume(with:result.map { $0 as? Bool == true })
                }
            }
            guard passed else { throw Failure(message:page) }
            print("PASS embedded SVG in " + page)
        }
    }
}
