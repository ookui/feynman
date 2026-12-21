import AppKit
import WebKit

@MainActor private final class TestReaderBridge: NSObject, WKScriptMessageHandler {
    var received: [String:Any]?
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        received = message.body as? [String:Any]
    }
}

@main struct MacSmoke {
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        let resources = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let bridge = TestReaderBridge()
        let config = WKWebViewConfiguration()
        config.userContentController.add(bridge, name:"reader")
        let web = WKWebView(frame: CGRect(x:0,y:0,width:800,height:600), configuration:config)
        web.loadFileURL(resources.appendingPathComponent("reader.html"), allowingReadAccessTo:resources)
        var ready = false
        for _ in 0..<80 {
            try await Task.sleep(nanoseconds:150_000_000)
            if (try? await web.evaluateJavaScript("typeof render === 'function' && typeof marked === 'object'") as? Bool) == true { ready=true; break }
        }
        guard ready else { throw Failure("WebKit 阅读器未加载") }
        let readerResult = try await web.evaluateJavaScript("""
          (() => {
            if ([...bar.querySelectorAll('button[data-kind]')].map(b=>b.textContent).join(',') !== '概念,实体,事件,问题') return '划选类型不正确';
            const a = {report:'reports/base-v1.md',section:'研究',quote:'合约',prefix:'先例，',suffix:'确认。'};
            const view = {file:a.report,body:'# 研究\\n\\n早期合约。\\n\\n先例，**合约**确认。\\n\\n| 公司 | 事件 |\\n|---|---|\\n| 甲 | 签约 |',marks:[{id:'1',kind:'concepts',title:'概念',anchor:a}],focus:a,extract:true,scroll:0};
            render(view);
            const mark=article.querySelector('mark.focus'),table=article.querySelector('table');
            if(!mark || mark.textContent!=='合约' || !table) return '高亮、表格或原文定位失败';
            mark.click();
            const paragraphs=article.querySelectorAll('p');
            const range=document.createRange();range.setStart(paragraphs[0].firstChild,2);range.setEnd(paragraphs[1].firstChild,3);
            const d=makeDraft(positionForRange(range),'selection');
            if(!d || !d.quote.includes('。\\n先例，') || locate(index,d)===null) return '跨段标注失败';
            render({...view, focus:null, marks:[], deletedIDs:['gone'], deletedPaths:['entities/old.md'],
              body:'[正文](feynman:gone) [带章节](feynman:gone#section) [旧文](../entities/old.md#section) [保留](feynman:live#section)'});
            if(article.querySelector('mark') || article.querySelectorAll('a').length!==1 ||
              article.querySelector('a').getAttribute('href')!=='feynman:live#section' ||
              !article.textContent.includes('正文 带章节 旧文 保留')) return '删除后的正文链接不正确';
            return 'WebKit 已验证报告渲染、重复原文定位、跨段选取与表格';
          })()
        """)
        guard let result=readerResult as? String, result.hasPrefix("WebKit") else { throw Failure(String(describing:readerResult)) }
        guard bridge.received?["action"] as? String == "show",
              bridge.received?["ids"] as? [String] == ["1"],
              let anchors = bridge.received?["anchors"] as? [[String:String]], anchors.first?["prefix"] == "先例，" else {
            throw Failure("点击高亮未带回对应的出处")
        }
        print(result)
        let search = try await web.evaluateJavaScript(#"""
          (() => {
            const word='炬光科技';
            const body=[
              '| 环节 | 炬光科技 |', '| --- | --- |',
              '| 😀 | 炬光科技、炬光科技 |',
              '| 光源 | A\\|B &amp; [**炬光科技**](company.md) |',
              '', '| 企业 | 状态 |', '| --- | --- |', '| ==炬光科技== | 已记录 |',
              '', '普通段落也有炬光科技。'
            ].join('\n');
            render({file:'questions/search.md',body,marks:[],scroll:0});
            const table=article.querySelector('table');
            const targets=[table.rows[0].cells[1],table.rows[1].cells[1],table.rows[1].cells[1],
                           table.querySelector('td strong'),article.querySelectorAll('table')[1].rows[1].cells[0],
                           article.querySelector('p')];
            let start=-1;
            for (const [i,target] of targets.entries()) {
              start=body.indexOf(word,start+1);
              revealSearchHit({start,length:word.length});
              const ranges=Array.from(CSS.highlights.get('search-active') || []);
              if (ranges.length!==1 || ranges[0].toString()!==word || !target.contains(ranges[0].startContainer) ||
                  (i===2 && ranges[0].startOffset!==word.length+1)) return '命中位置错误：'+i;
            }
            performEditorCommand('edit.find');
            const form=document.querySelector('#document-find'), input=form.querySelector('input');
            input.value=word; input.dispatchEvent(new Event('input'));
            for (const target of targets) {
              const range=Array.from(CSS.highlights.get('document-find-active') || [])[0];
              if (range?.toString()!==word || !target.contains(range.startContainer)) return '文档内查找位置错误';
              form.requestSubmit();
            }
            form.querySelector('button:last-child').click();
            if (CSS.highlights.has('document-find-active')) return '关闭查找后仍有高亮';
            return true;
          })()
        """#)
        guard search as? Bool == true else { throw Failure(String(describing:search)) }
        let manual = try await web.evaluateJavaScript(#"""
          (() => {
            const file='reports/base-v1.md', body='一段 **合约** 和[原文](feynman:other)。';
            const anchor={report:file,section:'',quote:'合约',prefix:'一段 ',suffix:' 和原文。'};
            const view={file,body,editable:true,extract:true,marks:[{id:'item',kind:'concepts',title:'合约',anchor}],scroll:0};
            render(view);
            const range=document.createRange();
            range.selectNodeContents(article.querySelector('p'));
            getSelection().removeAllRanges(); getSelection().addRange(range);
            performEditorCommand('format.highlight.choose');
            document.querySelector('.highlight-picker [data-hl=org]').click();
            render({...view,editID:'highlight',editOffset:pendingClick.offset});
            if (!article.querySelector('mark[data-hl=org] mark.concepts[role=button]') ||
                article.querySelector('a')?.getAttribute('href')!=='feynman:other' ||
                index.text!=='一段 合约 和原文。') return '引用与链接渲染异常';
            const saved=state.body;
            if (!replayManualHighlight(false) || state.body!==body || !replayManualHighlight(true) ||
                state.body!==saved) return '撤销重做异常';
            render({...view,body:saved});
            if (!article.querySelector('a mark[data-hl=org]')) return '重新打开时链接高亮缺失';
            return true;
          })()
        """#)
        guard manual as? Bool == true else { throw Failure(String(describing:manual)) }
        print("手动高亮通过：选色、基础报告引文、链接、撤销重做与重新打开")
        let historyResult = try await web.evaluateJavaScript("""
          (() => {
            const data = {file:'questions/history.md',body:'整合后的总结。',marks:[],extract:false,scroll:0,deletedIDs:[],deletedPaths:[],
              questionHistory:[{id:'one',date:'2026-11-18T00:00:00Z',question:'谁负责？',answer:'由**医院**负责。'},
                {id:'two',date:'2026-11-18T01:00:00Z',question:'依据？<script>bad()</script>',answer:'见[合同](feynman:contract)。<img src=x onerror=bad()>'}]};
            render(data);
            let history=article.querySelector('.question-history');
            if(!history || history.open || history.previousElementSibling.textContent!=='整合后的总结。') return '历史默认收起或位置错误';
            if(history.querySelectorAll('.history-turn').length!==2 || !history.querySelector('strong') || history.querySelector('script,[onerror]')) return '历史顺序或 Markdown 安全渲染错误';
            history.querySelector('summary').click();
            if(!history.open || !history.textContent.includes('谁负责？') || !history.textContent.includes('依据？')) return '历史无法展开';
            const rounds=history.querySelectorAll('.history-turn');
            if([...rounds].some(turn=>turn.classList.contains('expanded'))) return '每轮记录未默认收起';
            rounds[1].querySelector('button').click();
            if(!rounds[1].classList.contains('expanded') || rounds[0].classList.contains('expanded')) return '单轮展开影响其他记录';
            if(!rounds[1].querySelector('.history-answer').getBoundingClientRect().height) return '回答无法显示';
            render({...data,body:'自动刷新后的总结。'});
            if(!article.querySelector('.question-history').open || !article.querySelector('[data-turn-id="two"]').classList.contains('expanded') || article.querySelector('[data-turn-id="one"]').classList.contains('expanded')) return '刷新丢失展开状态';
            article.querySelector('.question-history a').click();
            render({...data,file:'questions/other.md'});
            if(article.querySelector('.question-history').open || article.querySelector('.history-turn.expanded')) return '新问题未默认收起';
            render({...data,questionHistory:[]});
            if(!article.querySelector('.history-empty')) return '旧问题空记录错误';
            return '追问记录已验证';
          })()
        """)
        guard historyResult as? String == "追问记录已验证", bridge.received?["action"] as? String == "link",
              bridge.received?["href"] as? String == "feynman:contract" else { throw Failure(String(describing:historyResult)) }
        print("追问记录通过：默认折叠、展开、时间顺序、Markdown、来源链接、刷新与切换问题")
        let leadingLineResult = try await web.evaluateJavaScript(#"""
          (() => {
            const key = key => activeBlock.field.dispatchEvent(new KeyboardEvent('keydown',{key,bubbles:true,cancelable:true}));
            const pointer = (el,type) => el.dispatchEvent(new PointerEvent(type,{pointerType:'mouse'}));
            for (const first of ['','原文','## 标题','- 列表项','\n\n已有前导换行']) {
              const body = first ? first+'\n\n第二段。' : '', start = Math.max(0,first.search(/\S/));
              render({file:'memo.md',editID:'test-'+first,editOffset:start,editable:true,body,marks:[],scroll:0});
              const top = activeBlock.field.getBoundingClientRect().top;
              key('Enter');
              const line = article.querySelector('.leading-line');
              if (!line || Math.abs(activeBlock.field.getBoundingClientRect().top-top-line.offsetHeight)>1 ||
                  activeBlock.field.selectionStart!==0 || paragraphBody(activeBlock)!==body) return '回车没有将首段下移一行：'+first;
              key('Enter');
              if (article.querySelectorAll('.leading-line').length!==2) return '连续回车没有再次下移';
              key('Backspace');
              pointer(line,'pointermove');
              if (document.activeElement!==activeBlock.field || activeBlock.field.value!=='') return '移入首行后无法输入';
              document.execCommand('insertText',false,'　 ');
              pointer(activeBlock.holder,'pointerleave');
              if (article.querySelector('.leading-line') || blockValue(activeBlock)!==first.trimStart() ||
                  activeBlock.field.getBoundingClientRect().top!==top || state.body!==body) return '移出后首行未复原';
            }
            key('Enter');
            key('ArrowUp');
            document.execCommand('insertText',false,'新写的首段');
            pointer(activeBlock.holder,'pointerleave');
            if (activeBlock.field.value!=='新写的首段') return '移出时丢失已输入的正文';
            closeBlock(false,false);
            if (state.body!=='\n\n新写的首段\n\n已有前导换行\n\n第二段。' ||
                article.querySelector('p').textContent!=='新写的首段') return '新首段的保存或排版错误';
            return true;
          })()
        """#)
        guard leadingLineResult as? Bool == true, bridge.received?["action"] as? String == "change",
              bridge.received?["value"] as? String == "新写的首段\n\n" else { throw Failure(String(describing:leadingLineResult)) }
        print("正文首行通过：回车下移、悬停输入、移出收起与保存")
        let lists = try await web.evaluateJavaScript(#"""
          (() => {
            let session=0;
            const edit=(body,offset=body.length)=>render({file:'lists.md',editID:String(++session),
              editOffset:offset,editable:true,body,marks:[],scroll:0});
            const key=(key,shiftKey=false)=>activeBlock.field.dispatchEvent(new KeyboardEvent('keydown',{key,shiftKey,bubbles:true,cancelable:true}));
            const type=text=>document.execCommand('insertText',false,text);
            const check=(condition,message)=>{ if (!condition) throw Error(message+' / '+JSON.stringify(state.body)); };
            const depth=()=>{let n=0; for(let el=activeBlock.holder;el;el=el.parentElement) if(el.matches('ul,ol')) n++; return n;};
            for (const [marker,next] of [['- ','- '],['* ','* '],['+ ','+ '],['9. ','10. '],['1) ','2) ']]) {
              edit('');
              for (const char of marker) type(char);
              check(depth()===1 && activeBlock.listPrefix===marker && activeBlock.field.value==='','输入符号未生成顶层列表');
              type('第一项');
              key('Enter');
              check(depth()===1 && activeBlock.listPrefix===next && activeBlock.field.value==='','回车后新项未对齐');
              const previous=activeBlock.holder.previousElementSibling;
              const range=document.createRange();
              range.selectNodeContents(previous);
              const x=caretLayout.measure(activeBlock.field,at=>at(0).left);
              check(Math.abs(x-range.getBoundingClientRect().left)<1.5,'新项编辑文字和上一项未对齐');
              type('第二项');
              key('Tab');
              check(depth()===2,'Tab 未进入子级');
              key('Enter');
              check(depth()===2,'子项回车后层级改变');
              type('第三项');
              key('Tab',true);
              check(depth()===1,'Shift+Tab 未减少一级');
              key('Tab',true);
              check(depth()===0 && activeBlock.field.value==='第三项' && activeBlock.field===document.activeElement,'顶层未恢复为可编辑正文');
            }
            for (const tail of ['', '\n', '\n\n后文']) {
              const body='- 一\n  - 二'+tail;
              edit(body,body.indexOf('二')+1);
              key('Enter');
              check(depth()===2 && activeBlock.listPrefix==='  - ' && activeBlock.field.value==='','空子项范围错误');
              key('Tab',true);
              check(depth()===1 && activeBlock.listPrefix==='- ' && activeBlock.field.value==='','空项反缩进失败');
              type('三');
              closeBlock(false,false);
              check(state.body==='- 一\n  - 二\n- 三'+tail,'修改空项影响了邻文');
            }
            edit('  1. 原文');
            key('Tab',true);
            check(depth()===0 && activeBlock.field.value==='原文','带前导空格的顶层项需一次退出');
            edit('- 原文\n  - 子项',4);
            key('Enter');
            check(state.body==='- 原文\n  - 子项\n- ' && depth()===1,'新增同级项改变了原有子项的归属');
            type('1'); type('.'); type(' '); type('新项');
            closeBlock(false,false);
            check(state.body==='- 原文\n  - 子项\n1. 新项' && article.querySelector(':scope > ol > li')?.textContent==='新项','手动输入的编号未替换当前空项符号');
            edit('1. 中芯国际');
            key('Enter');
            for (const ch of '2. 2. 华虹半导体') type(ch);
            key('Enter'); type('-'); type(' '); type('圆点'); key('Tab');
            check(depth()===2 && paragraphBody(activeBlock)==='1. 中芯国际\n2. 华虹半导体\n   - 圆点','重复输入编号或改圆点后产生多余层级');
            key('Tab',true); key('Enter'); type('末项');
            closeBlock(false,false);
            check(state.body==='1. 中芯国际\n2. 华虹半导体\n3. 圆点\n4. 末项' && article.querySelectorAll('li').length===4,'退级未恢复编号');
            return true;
          })()
        """#)
        guard lists as? Bool == true else { throw Failure("列表编辑测试失败") }
        print("列表通过：输入符号、同级回车、编辑文字对齐、缩进、退回正文和子项归属")
        let quoteSelection = try await web.evaluateJavaScript(#"""
          (() => {
            const quote='> **片段库（Fragment Library）** 是一组分子。\n> 其中有重复文字。\n>还有重复文字。';
            const body='前文\n\n'+quote+'\n\n后文';
            render({file:'quote.md',editable:true,body,marks:[],scroll:0});
            const p=article.querySelector('blockquote p'), node=p.lastChild;
            const range=document.createRange();
            for (const word of ['片段','一组','其中','还有']) {
              const n=word==='片段' ? p.querySelector('strong').firstChild : node;
              const i=n.data.indexOf(word), at=body.indexOf(word);
              if (sourcePoint(n,i,true)!==at) return '引用定位错误 '+word;
              range.setStart(n,i); range.setEnd(n,i+word.length);
              const step=deletionForRange(range);
              if (step?.value!==quote.replace(word,'') || step.caret!==at) return '引用删除错误 '+word;
            }
            range.setStart(node,node.data.indexOf('分子'));
            range.setEnd(node,node.data.indexOf('其中')+2);
            const step=deletionForRange(range);
            return step?.value===quote.replace('分子。\n> 其中','') && step.caret===body.indexOf('分子');
          })()
        """#)
        guard quoteSelection as? Bool == true else { throw Failure(String(describing:quoteSelection)) }
        try await checkTableLayout(web)
        web.loadFileURL(resources.appendingPathComponent("markdown.html"), allowingReadAccessTo:resources)
        for _ in 0..<100 {
            if (try? await web.evaluateJavaScript("typeof SimaEditor === 'object' && typeof performEditorCommand === 'function'") as? Bool) == true { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        let quoteLayout = try await web.evaluateJavaScript(#"""
          (() => {
            const body='前文\n\n> **片段库（Fragment Library）** '+ '一段会自动换行的中文。'.repeat(12)+'结束。\n\n后文';
            const at=body.indexOf('结束');
            render({file:'quote.md',editID:'quote',editable:true,body,editOffset:at});
            const field=document.activeElement, mirror=document.querySelector('.sima-text-mirror');
            const doc=document.querySelector('.sima-document');
            for (const width of [720,350,580]) {
              doc.style.width=width+'px';
              const m=mirror.getBoundingClientRect(), f=field.getBoundingClientRect();
              const start=el=>el.getBoundingClientRect().left+parseFloat(getComputedStyle(el).paddingLeft);
              if (Math.abs(start(mirror)-start(field))>.5 || Math.abs(m.right-f.right)>.5 ||
                  Math.abs(m.top-f.top)>.5 || field.scrollHeight>field.clientHeight+1 ||
                  mirror.scrollHeight>mirror.clientHeight+1) return '引用光标或换行错位 '+width;
            }
            if (!document.execCommand('delete') || editor.getText()!==body.slice(0,at-1)+body.slice(at)) return '引用退格错误';
            editor.action('edit.undo');
            return editor.getText()===body && editor.getState().selection.head===at;
          })()
        """#)
        guard quoteLayout as? Bool == true else { throw Failure(String(describing:quoteLayout)) }
        print("引用通过：粗体与多行定位、划选删除、改变栏宽、退格和撤销")
        let richHighlight = try await web.evaluateJavaScript(#"""
          (() => {
            const body='第一段。\n\n- 第二段含有[链接](feynman:live)。';
            render({file:'memo.md',editID:'memo',editable:true,body,editOffset:0,highlightColor:'books'});
            editor.locate(0,body.length);
            performEditorCommand('format.highlight');
            if (document.querySelectorAll('.sima-block mark[data-hl=books]').length<3 ||
                !document.querySelector('.sima-block li a[href="feynman:live"] mark')) return '富文本高亮与链接';
            const marked=editor.getText();
            performEditorCommand('edit.undo');
            if (editor.getText()!==body) return '富文本撤销';
            performEditorCommand('edit.redo');
            if (editor.getText()!==marked) return '富文本重做';
            editor.locate(marked.indexOf('第一段'),2);
            performEditorCommand('format.highlight.choose');
            document.querySelector('.highlight-picker [data-hl=event]').click();
            if (!editor.getText().includes('<mark data-hl="event">第一</mark><mark data-hl="books">段。')) return '局部换色';
            return true;
          })()
        """#)
        guard richHighlight as? Bool == true else { throw Failure(String(describing:richHighlight)) }
        print("富文本编辑通过：跨段高亮、保留链接、撤销重做、已选颜色和局部换色")
        let richSearch = try await web.evaluateJavaScript(#"""
          (() => {
            const body='| 名称 | 事件 |\n|---|---|\n| [甲](目标) | &amp; **目标**、目标 |\n\n正文目标';
            render({file:'table.md',editID:'table',editable:true,body,editOffset:0});
            performEditorCommand('edit.find');
            const form=document.querySelector('#document-find'), input=form.querySelector('input');
            input.value='目标'; input.dispatchEvent(new Event('input'));
            form.requestSubmit(); // The first source match is a link destination.
            const current=()=>host.querySelector('mark.md-search-select');
            if (current()?.textContent!=='目标' || !current().closest('td strong') ||
                getComputedStyle(current()).backgroundColor==='rgba(0, 0, 0, 0)') return '表内加粗文字高亮错误';
            form.requestSubmit();
            if (current()?.textContent!=='目标' || !current().closest('td') || current().closest('strong')) return '表内重复词高亮错误';
            form.requestSubmit();
            if (!current()?.closest('p') || current().closest('td')) return '正文高亮错误';
            form.querySelector('button:last-child').click();
            return !host.querySelector('[data-editor-hit]') && editor.getText()===body;
          })()
        """#)
        guard richSearch as? Bool == true else { throw Failure(String(describing:richSearch)) }
        print("表格搜索通过：项目搜索跳转、阅读与编辑模式的文档内查找")
        try await checkTableLayout(web)
        print("表格布局通过：阅读、原位编辑、全文编辑、窄栏滚动、宽栏换行和手动调宽")
        try await checkGraphRedraw(web, resources: resources)
        if CommandLine.arguments.contains("--terminal") {
            let root=fm.temporaryDirectory.appendingPathComponent("Feynman-Smoke-" + UUID().uuidString)
            try fm.createDirectory(at:root,withIntermediateDirectories:true)
            defer { try? fm.removeItem(at:root) }
            let p=try Files.create(root,title:"终端往返 ' 样例",intent:"临时验证")
            let fake=root.appendingPathComponent("fixture-cli")
            let fixture = #"""
            #!/usr/bin/python3
            import json, os, sys
            from pathlib import Path
            assert sys.argv[1] == '-C' and os.path.samefile(sys.argv[2], os.getcwd())
            assert os.tcgetpgrp(1) == os.getpgrp()
            if 'exec' in sys.argv:
                assert sys.argv[-1] == '-' and sys.argv[sys.argv.index('--sandbox') + 1] == 'read-only'
                prompt = sys.stdin.buffer.read()
                Path('submitted.bin').write_bytes(prompt)
                print('This is a progress log, not the answer.')
                assert Path(sys.argv[sys.argv.index('--output-schema') + 1]).is_file()
                output = Path(sys.argv[sys.argv.index('--output-last-message') + 1])
                if '全新空白问题' in prompt.decode():
                    assert Path(sys.argv[sys.argv.index('--output-schema') + 1]).name == 'question-response-schema.json'
                    output.write_text(json.dumps({'answer':'首轮完整回答。','edits':[]}))
                    sys.exit(0)
                if '原合同何时到期？' in prompt.decode():
                    assert '完整原文' in prompt.decode() and '融入相应论点' in prompt.decode()
                    output.write_text(json.dumps({'edits':[{'original':'合同于六月到期。','revised':'原合同于六月到期，双方已将其续至十二月。'}]}))
                    sys.exit(0)
                if '本轮追问' in prompt.decode():
                    print('Processing follow-up', flush=True)
                    if '中途退出' in prompt.decode():
                        import time
                        time.sleep(60)
                    output.write_text(json.dumps({'answer':'证据来自[采购合同](feynman:contract)，由医院签署。','edits':[{'original':'由医院负责续约。','revised':'由医院负责续约，依据是[采购合同](feynman:contract)。'}]}))
                    sys.exit(0)
                output.write_text(json.dumps({'answer':'由医院负责续约，合同期限为三年。','edits':[{'original':'续约责任待核实。','revised':'由医院负责续约。'}]}))
            else:
                assert sys.argv[3] == '--'
                Path('submitted.bin').write_bytes(sys.argv[4].encode())
            """#
            try Data(fixture.utf8).write(to:fake)
            try fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:fake.path)
            var item = Entry(kind:.questions, title:"谁负责续约？", body:"合同为期三年。[来源](feynman:term)\n\n续约责任待核实。")
            item.anchors = [Anchor(report:"reports/base-v1.md", section:"测试", quote:"续约")]
            try Files.write(item, in:p.url)
            item = try Files.scan(p.url).resolve(item.id)!
            let reference = try Terminal.prompt(.question, project:p, root:root, context:item.path, entry:item)
            guard reference.hasPrefix(item.title), reference.contains(item.body), !reference.contains("preflight.done"), !reference.contains("sling-thematic-study") else { throw Failure("追问使用了错误的模板") }
            let window = NSWindow(contentRect:CGRect(x:0,y:0,width:800,height:320),styleMask:[.titled],backing:.buffered,defer:false)
            let sent = p.url.appendingPathComponent("submitted.bin")
            var concept = Entry(kind:.concepts, title:"续约机制", body:"审批权限归采购部门。\n\n合同于六月到期。")
            try Files.write(concept, in:p.url)
            concept = try Files.scan(p.url).resolve(concept.id)!
            let revision = try Terminal.prompt(.revise, project:p, root:root, context:concept.path, entry:concept)
            for action in [Action.preflight, .revise, .question] {
                let draft = action == .question ? reference : action == .revise ? revision : "请核验数据。\n第二段 $() ' 🧪"
                let selected = action == .question ? item : action == .revise ? concept : nil
                let session = ResearchSession(project:p, root:root, action:action, context:selected?.path, cli:fake, draft:draft, target:selected.map(ResearchTarget.entry), resources:resources)
                defer { session.closeSession() }
                let console = session.view()
                window.contentView = console; window.orderFront(nil)
                var loaded = false
                for _ in 0..<100 {
                    if (try? await console.evaluateJavaScript("document.querySelector('#draft').value") as? String) == draft { loaded = true; break }
                    try await Task.sleep(nanoseconds:100_000_000)
                }
                guard loaded, !fm.fileExists(atPath:sent.path) else { throw Failure("没有显示完整可编辑草稿，或草稿已提前发送") }
                let submitted = draft + (action == .revise ? "\n原合同何时到期？" : "手工修改")
                _ = try await console.evaluateJavaScript("editor.value = " + (try json(submitted)) + "; send.click()")
                for _ in 0..<100 {
                    if session.exited || session.phase == .followUp { break }
                    try await Task.sleep(nanoseconds:100_000_000)
                }
                guard (action == .question ? session.phase == .followUp : session.exited), try String(contentsOf:sent, encoding:.utf8).hasPrefix(submitted) else { throw Failure("CLI 未收到修改后的提示词") }
                try fm.removeItem(at:sent)
                if action == .revise {
                    guard try Files.scan(p.url).resolve(concept.id)?.body == "审批权限归采购部门。\n\n原合同于六月到期，双方已将其续至十二月。" else { throw Failure("条目修订未整合补充问题") }
                }
                if action == .question {
                    let written = try Files.scan(p.url).resolve(item.id)!
                    let answer = "合同为期三年。[来源](feynman:term)\n\n由医院负责续约。"
                    guard !written.answered, written.body == answer, written.anchors == item.anchors, written.questionHistory.count == 1, written.questionHistory[0].question == submitted, written.questionHistory[0].answer == "由医院负责续约，合同期限为三年。" else { throw Failure("最终回复未原样保存到原问题：" + session.status) }
                    let conflicting = try? ResearchTarget.entry(item).save("另一轮回答", in:p)
                    guard conflicting == nil, try Files.scan(p.url).resolve(item.id)?.body == answer else { throw Failure("写入覆盖了更新的答案") }
                    let followUp = "证据来自哪里？"
                    let composerReady = try await console.evaluateJavaScript("!document.querySelector('#composer').hidden && editor.value === '' && document.querySelector('#hint').textContent.includes('Esc')") as? Bool
                    guard composerReady == true else { throw Failure("保存后未显示空白追问框和 Esc 提示") }
                    _ = try await console.evaluateJavaScript("editor.value='证据来自哪里？'; submit()")
                    for _ in 0..<100 {
                        if fm.fileExists(atPath:sent.path), session.phase == .followUp { break }
                        try await Task.sleep(nanoseconds:100_000_000)
                    }
                    let next = try Files.scan(p.url).resolve(item.id)!
                    let followPrompt = try String(contentsOf: sent, encoding: .utf8)
                    guard next.body == "合同为期三年。[来源](feynman:term)\n\n由医院负责续约，依据是[采购合同](feynman:contract)。",
                          followPrompt.contains(followUp), followPrompt.contains(item.path), next.anchors == item.anchors,
                          next.questionHistory.count == 2, next.questionHistory[0] == written.questionHistory[0],
                          next.questionHistory[1].question == followUp, next.questionHistory[1].answer == "证据来自[采购合同](feynman:contract)，由医院签署。"
                    else { throw Failure("第二轮回答没有融入已有正文") }
                    let workspace = Workspace()
                    workspace.selectedConsole = session.id
                    _ = try await console.evaluateJavaScript("editor.value='中途退出'; submit()")
                    for _ in 0..<50 where session.phase != .running { try await Task.sleep(nanoseconds:100_000_000) }
                    workspace.escapeConsole(session)
                    for _ in 0..<50 where !session.exited { try await Task.sleep(nanoseconds:100_000_000) }
                    guard session.exited, workspace.selectedConsole == session.id,
                          (try await console.evaluateJavaScript("document.querySelector('#exit').textContent.includes('按 Esc 收起终端')") as? Bool) == true,
                          try Files.scan(p.url).resolve(item.id)?.body == next.body,
                          try Files.scan(p.url).resolve(item.id)?.questionHistory == next.questionHistory else { throw Failure("退出未保留已完成的问答和收起提示") }
                    workspace.escapeConsole(session)
                    guard workspace.selectedConsole == nil else { throw Failure("第二次 Esc 未收起终端") }
                }
            }
            var blank = Entry(kind:.questions, title:"全新空白问题")
            try Files.write(blank, in:p.url)
            blank = try Files.scan(p.url).resolve(blank.id)!
            let blankDraft = try Terminal.prompt(.question, project:p, root:root, context:blank.path, entry:blank)
            let fresh = ResearchSession(project:p, root:root, action:.question, context:blank.path, cli:fake, draft:blankDraft, target:.entry(blank), resources:resources)
            defer { fresh.closeSession() }
            let freshWeb = fresh.view()
            window.contentView = freshWeb
            for _ in 0..<100 {
                if (try? await freshWeb.evaluateJavaScript("editor.value") as? String) == blankDraft { break }
                try await Task.sleep(nanoseconds:100_000_000)
            }
            _ = try await freshWeb.evaluateJavaScript("send.click()")
            for _ in 0..<100 {
                if fresh.phase == .followUp || fresh.exited { break }
                try await Task.sleep(nanoseconds:100_000_000)
            }
            let blankSaved = try Files.scan(p.url).resolve(blank.id)!
            guard fresh.phase == .followUp, blankSaved.body == "首轮完整回答。",
                  blankSaved.questionHistory.count == 1, blankSaved.questionHistory[0].question == blank.title,
                  blankSaved.questionHistory[0].answer == blankSaved.body else { throw Failure("空白问题首答及原始问题记录失败") }
            let source = "project:references/files/经典报告.pdf"
            let original = try Files.child(p.url, "references/files/经典报告.pdf")
            try Data("original file bytes".utf8).write(to: original)
            var ref = Entry(kind: .references, title: "经典报告", body: "[新闻](<https://example.org/news/2026>)")
            ref.assets = [source]
            ref.links = [item.id]
            ref.reportLinks = ["reports/base-v1.md"]
            try Files.write(ref, in: p.url)
            let report = try Files.child(p.url, "reports/base-v1.md")
            try "[新闻](https://example.org/news/2026)".write(to: report, atomically: true, encoding: .utf8)
            var owner = try Files.scan(p.url).resolve(item.id)!
            owner.assets = [source]
            try Files.write(owner, in: p.url)
            let target = ResearchTarget.archive(id: ref.id, source: source, localFile: original, lakehouse: root, prefix: "library:")
            let receipt = #"{"libraryPath":"Library/reports/经典报告.pdf"}"#
            guard (try? target.save(receipt, in: p)) == nil else { throw Failure("不应更新尚未落盘的资料") }
            let archiveFixture = #"""
            #!/usr/bin/python3
            import json, sys
            from pathlib import Path
            args = sys.argv
            assert args[args.index('--sandbox') + 1] == 'workspace-write'
            root = Path(args[args.index('-C') + 1])
            destination = root / 'Library/reports/经典报告.pdf'
            destination.parent.mkdir(parents=True)
            destination.write_bytes(Path(sys.stdin.read()).read_bytes())
            Path(args[args.index('--output-last-message') + 1]).write_text(json.dumps({'libraryPath': 'Library/reports/经典报告.pdf'}))
            """#
            try Data(archiveFixture.utf8).write(to: fake)
            let archive = ResearchSession(project:p, root:root, action:.archive, context:ref.path, cli:fake, draft:original.path, target:target, resources:resources)
            defer { archive.closeSession() }
            window.contentView = archive.view()
            for _ in 0..<150 where !archive.exited { try await Task.sleep(nanoseconds: 100_000_000) }
            let snapshot = try Files.scan(p.url)
            let canonical = "library:Library/reports/经典报告.pdf"
            guard archive.exited, snapshot.resolve(ref.id)?.assets == [canonical], snapshot.resolve(owner.id)?.assets == [canonical],
                  snapshot.reference(for: source, from: owner.path)?.id == ref.id,
                  snapshot.citations[ref.id]?.contains("reports/base-v1.md") == true,
                  snapshot.reference(for: "https://example.org/news/2026", from: "reports/base-v1.md")?.id == ref.id,
                  snapshot.looseAssets.isEmpty, snapshot.unlistedMaterials.isEmpty,
                  snapshot.related(to: ref).contains(where: { $0.id == owner.id }) else {
                throw Failure("自动入库、核验、引用替换或反链失败：" + archive.status)
            }
            print("通过：单击自动启动归档、校验 Library 文件、共享附件更新、报告与问题反链、旧链接定位")
            window.orderOut(nil)
            print("内嵌终端通过：可编辑草稿、手动发送、首答回填、追问整合、运行中退出、二次 Esc 收起、出处保留、冲突保护")
        }
    }
    @MainActor private static func checkTableLayout(_ web: WKWebView) async throws {
        let size = web.frame.size
        defer { web.setFrameSize(size) }
        let setup = try await web.evaluateJavaScript(#"""
          (() => {
            const rich = typeof SimaEditor !== 'undefined';
            const note = '这段说明包含多个地区的市场规模和未来几年的增长预期。'.repeat(4);
            const body = [
              '| 分部 | 2025 收入（亿元） | 占比 | 增速 | 毛利率 | 本期收入 | 本期增速 | 本期毛利率 | 市场空间 |',
              '|---|---|---|---|---|---|---|---|---|',
              '| 甲 | 1.23 | 5% | +4.5% | 45% | 3.45 | −4.2% | 44% | '+note+' |',
              '| 乙 | 4.56 | 8% | +3.4% | 37% | 6.78 | +5.6% | 33% | 同上 |',
              '', '| 名称 | 说明 | 数量 |', '|---|---|---|',
              '| [来源](https://example.org/'+'long'.repeat(90)+') | '+note+' | 2 |',
              '', '| 年份 | 数量 |', '|---|---|', '| 2025 | 1 |'
            ].join('\n');
            const view = {file:'layout.md',body,editable:true,marks:[],scroll:0};
            const edit = {...view,editID:'layout',editOffset:body.indexOf('甲')};
            render(rich ? edit : view);
            const tables = () => [...document.querySelectorAll('.note-table-scroll>table,.sima-table')];
            const width = (t,c) => t.rows[0].cells[c].getBoundingClientRect().width;
            const [wide,middle,small] = tables();
            if (width(wide,8)<200 || width(wide,8)<3*width(wide,2)) return '说明列太窄';
            if (width(middle,1)<2*width(middle,0)) return '链接地址挤占中间说明列';
            if (small.parentElement.scrollWidth>small.parentElement.clientWidth+1) return '短表多出滚动条';
            const before = width(wide,8);
            if (!rich) render(edit);
            const grid = tables()[0];
            if (!document.activeElement.matches('.sima-table-cell-input') ||
                Math.abs(width(grid,8)-before)>1) return '点击编辑后列宽改变';
            return true;
          })()
        """#)
        guard setup as? Bool == true else { throw Failure(String(describing:setup)) }
        for width in [450,1100,450] {
            web.setFrameSize(.init(width: width, height: 600))
            let result = try await web.evaluateJavaScript(#"""
              (() => {
                const table = document.querySelector('.sima-table'), box = table.parentElement;
                const pane = document.querySelector('.sima-editor') || document.documentElement;
                const last = table.rows[0].cells[8];
                const grip=last.querySelector('.sima-table-resize'), before=last.offsetWidth;
                if (pane.scrollWidth>pane.clientWidth+1) return '表格撑宽正文';
                if (innerWidth<500) {
                  if (box.scrollWidth<=box.clientWidth || last.offsetWidth<200) return '窄栏没有保留说明列宽';
                  if (table.dataset.manualWidth) {
                    if (Math.abs(before-Number(table.dataset.manualWidth))>1) return '缩窄窗口后丢失手动列宽';
                    grip.dispatchEvent(new KeyboardEvent('keydown',{key:'ArrowRight',bubbles:true}));
                    return Math.abs(last.offsetWidth-before-16)<=1 ? true : '窄栏无法手动加宽';
                  }
                  table.dataset.narrowHeight=table.offsetHeight;
                  return true;
                }
                if (table.offsetWidth<850 || table.offsetHeight>=Number(table.dataset.narrowHeight) ||
                    box.scrollWidth>box.clientWidth+1) return '宽栏未利用两侧空间或行高未收缩';
                grip.dispatchEvent(new KeyboardEvent('keydown',{key:'ArrowLeft',bubbles:true}));
                table.dataset.manualWidth=last.offsetWidth;
                const widths = typeof editor==='undefined' ? activeBlock.grid.getWidths() : editor.getState().tableWidths[0];
                return Math.abs(last.offsetWidth-before+16)<=1 && widths[8] && !widths.slice(0,8).some(Boolean)
                  ? true : '手动列宽被覆盖或自动列宽混入记录';
              })()
            """#)
            guard result as? Bool == true else { throw Failure("\(width) \(String(describing:result))") }
        }
    }

    @MainActor private static func checkGraphRedraw(_ web: WKWebView, resources: URL) async throws {
        web.loadFileURL(resources.appendingPathComponent("graph.html"), allowingReadAccessTo: resources)
        for _ in 0..<80 {
            if (try? await web.evaluateJavaScript("typeof projectGraph === 'object'") as? Bool) == true { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        let result = try await web.evaluateJavaScript("""
          (() => {
            const canvas = document.querySelector('canvas');
            const ctx = canvas.getContext('2d');
            const red = {path:'a.md', title:'A', color:'#ff0000'};
            const blue = {path:'b.md', title:'B', color:'#0000ff'};
            const both = {nodes:[red, blue], edges:[[0,1]]};
            const one = {nodes:[red], edges:[]}, empty = {nodes:[], edges:[]};
            // Offscreen WebKit can throttle frames. Run only callbacks requested by the graph.
            projectGraph.pause(true);
            const original = window.requestAnimationFrame;
            let pending;
            window.requestAnimationFrame = callback => { pending = callback; return 1; };
            function paint() {
              while (pending) { const frame = pending; pending = null; frame(); }
              const pixels = ctx.getImageData(0, 0, canvas.width, canvas.height).data;
              const colors = new Set();
              for (let i = 0; i < pixels.length; i += 4) {
                if (!pixels[i+3]) continue;
                if (pixels[i] === 255 && !pixels[i+1] && !pixels[i+2]) colors.add('red');
                if (pixels[i+1] === 255 && !pixels[i] && !pixels[i+2]) colors.add('edge');
                if (pixels[i+2] === 255 && !pixels[i] && !pixels[i+1]) colors.add('blue');
                colors.add('ink');
              }
              return [...colors].sort().join(' ');
            }
            try {
              canvas.style.outlineColor = '#00ff00';
              projectGraph.pause(false);
              projectGraph.update(both);
              // A newly visible web view may not receive an animation frame yet.
              function hasInk() {
                const {data} = ctx.getImageData(0, 0, canvas.width, canvas.height);
                return data.some((value, index) => index % 4 === 3 && value !== 0);
              }
              if (!hasInk()) return '首帧等待动画回调时关系图为空';
              projectGraph.pause(true);
              canvas.width = canvas.width;
              projectGraph.pause(false);
              if (!hasInk()) return '切回图页后未恢复画布';
              document.querySelector('[data-zoom="in"]').click();
              if (paint() !== 'blue edge ink red') return '初始节点或连线未绘制';
              const camera = JSON.stringify(projectGraph.state());
              projectGraph.update(one);
              if (paint() !== 'ink red') return '取消选择后仍显示旧节点或连线';
              projectGraph.update(both);
              if (paint() !== 'blue edge ink red') return '重新选择后节点或连线缺失';
              if (JSON.stringify(projectGraph.state()) !== camera) return '筛选改变了手动视图';
              document.querySelector('[data-zoom="fit"]').click();
              paint();
              projectGraph.update(empty);
              if (paint() !== '') return '隐藏全部类别后仍有残留像素';
              projectGraph.update(both);
              projectGraph.update(one);
              return paint() === 'ink red' ? 'PASS' : '快速切换未显示最终选择';
            } finally {
              projectGraph.pause(true);
              window.requestAnimationFrame = original;
            }
          })()
          """)
        guard result as? String == "PASS" else { throw Failure(String(describing: result)) }
        print("通过：关系图筛选在无鼠标事件时重绘节点与连线")
    }
}
