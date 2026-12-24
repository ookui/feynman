import AppKit

// Project sessions expose only their body to TextKit. The title and header
// are owned by Workspace, including conflict handling and cloud versions.
typealias EditorModel = Workspace

extension NotePaste {
    static let imageFilenamePrefix = ""
    static let preserveDroppedImageFormat = false
}

extension Workspace {
    var language: String { EditorStyle.defaultLanguage }
    var highlightColor: String { EditorStyle.defaultHighlight }
    var assetDirectory: String { "assets" }
    func withAssets<T>(_ action: () throws -> T) rethrows -> T {
        try NotePaste.$workspaceRoot.withValue(nil) {
            try NotePaste.$directory.withValue(assetDirectory, operation:action)
        }
    }
    func menuTitle(_ key: String) -> String {
        switch key {
        case "高亮": return NSLocalizedString("Highlight", comment:"")
        case "高亮颜色…": return NSLocalizedString("Color…", comment:"")
        case "取消高亮": return NSLocalizedString("Clear Highlight", comment:"")
        default: return key
        }
    }
}

extension NativeReaderView {
    var acceptsActiveLine: Bool { draft != nil }
    var editorContentWidth: CGFloat { 748 }
    var hasEditorMarks: Bool { !marks.isEmpty }
    func recordCaret(_ offset: Int) { draft?.caret = offset }
    func pauseEditorSave() { draft?.autosave?.cancel() }
    func editorDidDetach() {
        dismissExtraction()
        editorSlash.close()
    }
    func editorTextDidChange() {
        guard let draft else { return }
        model.scheduleNoteSave(draft)
        model.pageFind.contentsChanged(in:self)
        refreshEditorSlash()
    }
    func commitComposition() {
        finishChange()
        if let draft { model.scheduleNoteSave(draft) }
    }
    func saveEditorChanges() { _ = model.finishInlineNote() }
    func handleEditorKey(_ event: NSEvent) -> Bool { editorSlash.key(event) }
    func prepareEditorCommand(_ command: String) -> Bool {
        guard ensureDraft(command == "open" ? .rich : .paragraph) else { return false }
        if command == "open", draft?.mode == .paragraph {
            let offset = text.selectedRange().location
            guard model.finishInlineNote() else { return false }
            model.beginInlineNote(path, offset:offset, mode:.rich)
        }
        return true
    }
    func passageRange(at index: Int) -> NSRange? {
        passages.last(where:{ NSLocationInRange(index, $0.0) })?.0
    }
    func extractSelection(_ selection: NSRange) {
        if extract { showExtraction(for:selection) }
    }
    func appendEditorMenu(to menu: NSMenu, selection: NSRange) {
        addExtractionItems(to:menu,selection:selection)
    }
    func drop(_ link: PageLink, at point: CGPoint) -> Bool {
        let pt = NSPoint(x:point.x+contentView.bounds.minX,y:point.y+contentView.bounds.minY)
        let p = min(storage.length,text.characterIndexForInsertion(at:pt))
        return insertLink(link,range:NSRange(location:p,length:0))
    }
    func trackSourceChange(_ note: InlineNoteDraft, previous: NSRange, delta: Int,
                           replacement: String, flags: inout UInt32) {
        // Undo and input methods may bypass shouldChangeText. Capture removed
        // markers before applying this same UTF-16 edit to the project draft.
        if !changingBlock, !pendingStructural, NSMaxRange(previous) <= note.editingSource.length {
            let oldRows = NativeMarkdown.paragraphs(note.editingSource, touching:previous)
            flags |= NativeMarkdown.flags(note.editingSource, in:oldRows)
        }
        if !note.replaceText(start:previous.location, length:previous.length, with:replacement) {
            note.text = storage.string
            pendingStructural = true
        }
    }
}
