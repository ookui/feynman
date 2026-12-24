import AppKit

@main @MainActor struct NativeSlashTests {
    static func main() async throws {
        _ = NSApplication.shared
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at:root) }
        let project = try Files.create(root,title:"命令测试",intent:"")
        let entry = Entry(kind:.concepts,title:"命令",body:"正文😀\n\n")
        try Data(entry.encoded().utf8).write(to:project.url.appendingPathComponent(entry.path))
        let model = Workspace(initialRoot:root)
        model.open(project,at:.entry(entry.id))
        let reader = NativeReaderView(model:model)
        model.noteReader = reader
        let shell = NSWindow(contentRect:NSRect(x:0,y:0,width:800,height:600),styleMask:[.titled],backing:.buffered,defer:false)
        shell.isReleasedWhenClosed = false
        shell.contentView = reader
        defer { reader.draft?.autosave?.cancel(); reader.detach(); shell.close() }
        reader.present(path:entry.path,body:entry.body,editable:true)
        precondition(reader.ensureDraft())
        reader.focusText(at:reader.storage.length)
        func key(_ code: UInt16, _ value: String) -> NSEvent {
            NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:0,
                             windowNumber:shell.windowNumber,context:nil,characters:value,
                             charactersIgnoringModifiers:value,isARepeat:false,keyCode:code)!
        }
        func type(_ value:String) async throws {
            reader.text.insertText(value,replacementRange:reader.text.selectedRange())
            try await Task.sleep(for:.milliseconds(30))
        }
        try await type("/h2")
        precondition(reader.editorSlash.visible && shell.firstResponder === reader.text)
        reader.text.keyDown(with:key(36,"\r"))
        precondition(!reader.editorSlash.visible && reader.text.string.hasSuffix("## "))
        try await type("标题\n\n/")
        precondition(reader.editorSlash.visible)
        reader.text.keyDown(with:key(53,"\u{1b}"))
        precondition(!reader.editorSlash.visible && reader.text.string.hasSuffix("/") && reader.draft != nil)
        try await type("h1")
        precondition(reader.editorSlash.visible)
        reader.text.setSelectedRange(NSRange(location:0,length:0))
        precondition(!reader.editorSlash.visible && reader.text.string.hasSuffix("/h1"))
        print("通过项目正文斜杠命令、回车执行、Esc 保留原文、移动光标关闭及输入焦点")
    }
}
