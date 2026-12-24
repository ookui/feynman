import AppKit

@MainActor final class NativeNoteText: NoteTextView {
    weak var owner: NativeReaderView?
    private let fileDrop = ImageFileDrop()
    private var linkTracking: NSTrackingArea?
    private var hoveredLink: NSRange?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let linkTracking { removeTrackingArea(linkTracking) }
        let area = NSTrackingArea(rect:.zero, options:[.activeInKeyWindow, .inVisibleRect,
            .mouseEnteredAndExited, .mouseMoved, .cursorUpdate], owner:self, userInfo:nil)
        addTrackingArea(area)
        linkTracking = area
    }

    // An insertion point can fall after the last letter of a link, or before
    // the first letter while the pointer is still in the margin.
    private func linkHit(at point: NSPoint) -> (index: Int, range: NSRange, href: String?)? {
        guard let owner, let layout = layoutManager, let container = textContainer,
              owner.storage.length > 0, !hasMarkedText() else { return nil }
        let p = NSPoint(x:point.x - textContainerOrigin.x, y:point.y - textContainerOrigin.y)
        let glyph = layout.glyphIndex(for:p, in:container)
        guard glyph != NSNotFound, layout.isValidGlyphIndex(glyph) else { return nil }
        let index = layout.characterIndexForGlyph(at:glyph)
        guard index < owner.storage.length,
              owner.storage.attribute(NativeMarkdown.hiddenKey, at:index, effectiveRange:nil) == nil else { return nil }
        var range = NSRange()
        let target = owner.storage.attribute(.link, at:index, effectiveRange:nil)
        let href = (target as? URL)?.absoluteString ?? target as? String
        if href != nil {
            _ = owner.storage.attribute(.link, at:index, longestEffectiveRange:&range, in:owner.documentRange)
        } else {
            guard let (span, _) = owner.passages.last(where:{ NSLocationInRange(index, $0.0) }) else { return nil }
            range = span
        }
        guard layout.boundingRect(forGlyphRange:NSRange(location:glyph,length:1), in:container).contains(p)
        else { return nil }
        return (index, range, href)
    }

    func clearLinkHover() {
        guard let old = hoveredLink else { return }
        hoveredLink = nil
        owner?.displayPassages(in:old)
    }
    private func updateLinkHover(at point: NSPoint, event: NSEvent? = nil) {
        // The table, its text field, media controls and extraction bar own their cursors.
        guard visibleRect.contains(point) else { clearLinkHover(); return }
        var hit = hitTest(convert(point, to:superview))
        // NSTextView can return nil in the empty margin within its visible rect.
        guard hit == nil || hit === self else {
            clearLinkHover()
            if event == nil {
                while let child = hit, child !== self {
                    if let table = child as? NativeTableView { table.refreshHover(); break }
                    hit = child.superview
                }
            }
            return
        }
        if let event {
            if event.type == .mouseMoved { super.mouseMoved(with:event) }
            if event.type == .mouseEntered { super.mouseEntered(with:event) }
        }
        let range = linkHit(at:point)?.range
        (range == nil ? NSCursor.iBeam : NSCursor.pointingHand).set()
        guard range != hoveredLink else { return }
        clearLinkHover()
        hoveredLink = range
        drawLinkHover()
    }
    func drawLinkHover() {
        guard let range = hoveredLink, let textStorage, NSMaxRange(range) <= textStorage.length else { return }
        textStorage.enumerateAttribute(NativeMarkdown.hiddenKey, in:range) { hidden, span, _ in
            if hidden == nil { self.layoutManager?.addTemporaryAttributes(NativeLinkHover.attributes, forCharacterRange:span) }
        }
    }
    func refreshLinkHover() {
        guard let window, window.isKeyWindow, NSEvent.pressedMouseButtons == 0 else { clearLinkHover(); return }
        updateLinkHover(at:convert(window.mouseLocationOutsideOfEventStream, from:nil))
    }
    override func mouseEntered(with event: NSEvent) {
        updateLinkHover(at:convert(event.locationInWindow, from:nil), event:event)
    }
    override func mouseMoved(with event: NSEvent) {
        updateLinkHover(at:convert(event.locationInWindow, from:nil), event:event)
    }
    override func cursorUpdate(with event: NSEvent) {
        updateLinkHover(at:convert(event.locationInWindow, from:nil), event:event)
    }
    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with:event)
        if event.trackingArea === linkTracking { clearLinkHover() }
    }
    override func draw(_ dirtyRect: NSRect) {
        guard let drag = owner?.resizingImage, drag.offset != 0 else {
            drawText(in:dirtyRect)
            return
        }
        // Image rows occupy entire paragraphs, so neither the line breaks nor
        // the glyphs below a live resize change. Reuse them at their new y.
        func segment(_ start: CGFloat, _ end: CGFloat, dy: CGFloat) {
            guard end > start else { return }
            let area = NSRect(x:dirtyRect.minX,y:start,width:dirtyRect.width,height:end-start)
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            area.clip()
            NSGraphicsContext.current?.cgContext.translateBy(x:0,y:dy)
            drawText(in:area.offsetBy(dx:0,dy:-dy))
        }
        segment(dirtyRect.minY,min(dirtyRect.maxY,drag.top),dy:0)
        segment(max(dirtyRect.minY,drag.bottom),dirtyRect.maxY,dy:drag.offset)
    }
    private func drawText(in rect: NSRect) {
        super.draw(rect)
        NativeInlineMath.draw(in:self,dirtyRect:rect)
    }
    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        NativeMarkdown.drawDecorations(in:self,dirtyRect:rect)
    }
    override func mouseDown(with event: NSEvent) {
        guard let owner else { super.mouseDown(with:event); return }
        owner.dismissImageReference()
        owner.dismissExtraction()
        let point = convert(event.locationInWindow, from:nil)
        let path = owner.path
        let index = characterIndexForInsertion(at:point)
        let hit = linkHit(at:point)
        clearLinkHover()
        if event.clickCount == 1, owner.toggleTask(at:index) { return }
        if event.clickCount == 1, event.modifierFlags.intersection([.shift,.option,.command]).isEmpty,
           let hit, owner.openPassage(at:hit.index) { return }
        owner.trackingMouse = true
        defer { owner.trackingMouse = false }
        owner.focusedTable = nil
        if event.clickCount == 1, !event.modifierFlags.contains(.shift), let href = hit?.href {
            owner.follow(href)
            return
        }
        super.mouseDown(with:event)
        guard owner.path == path else { return }
        let range = selectedRange()
        if range.length > 0 {
            owner.setActiveLine(nil)
            if owner.extract { owner.showExtraction(for:range) }
        } else if hit?.href == nil, isEditable, owner.ensureDraft() {
            if let block = owner.blocks.first(where: { NSLocationInRange(range.location,$0.range) }) {
                if let table = block.view as? NativeTableView { table.focus(at:range.location-block.range.location) }
                else { owner.focusText(at:NSMaxRange(owner.displayRange(of:block))) }
                return
            }
            owner.draft?.caret = range.location
            owner.setActiveLine(owner.line(at:range.location))
        }
    }
    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        guard let owner, owner.ensureDraft() else { return }
        if !hasMarkedText() {
            let range = replacementRange.location == NSNotFound ? self.selectedRange() : replacementRange
            if range.length > 0 && range == self.selectedRange(),
               let splice = NativeSelection.edit(owner.storage,range:range,replacing:""),
               splice.range != range || !splice.value.isEmpty {
                owner.replace(splice.range,with:splice.value,selection:NSRange(location:splice.caret,length:0))
                super.setMarkedText(string,selectedRange:selectedRange,replacementRange:self.selectedRange())
                return
            }
        }
        super.setMarkedText(string,selectedRange:selectedRange,replacementRange:replacementRange)
    }
    override func unmarkText() {
        super.unmarkText()
        if let owner, let draft = owner.draft, !owner.applying {
            owner.finishChange()
            owner.model.scheduleNoteSave(draft)
        }
    }
    override func cancelOperation(_ sender: Any?) {
        if hasMarkedText() { super.cancelOperation(sender); return }
        guard let owner else { return }
        if owner.imageReferenceBar != nil { owner.dismissImageReference(); return }
        owner.dismissExtraction()
        if owner.draft != nil { owner.complete() }
        else { setSelectedRange(NSRange(location:selectedRange().location,length:0)) }
    }
    override func keyDown(with event:NSEvent) {
        guard let owner, isEditable, !hasMarkedText() else { super.keyDown(with:event); return }
        let flags = event.modifierFlags.intersection([.shift,.command,.option,.control])
        if event.keyCode == 53, flags.isEmpty { cancelOperation(nil); return }
        if flags == .command, event.charactersIgnoringModifiers == "s" { owner.complete(); return }
        if flags.isEmpty || flags == .shift {
            let shift = flags.contains(.shift)
            var command: String?
            switch event.keyCode {
            case 36,76: command = shift ? "shiftEnter" : "enter"
            case 48: command = shift ? "shiftTab" : "tab"
            case 51: command = "backspace"
            case 49: command = "space"
            default: break
            }
            if let command, owner.listEdit(command) { return }
            if event.keyCode == 48 {
                owner.moveParagraph(forward: !shift)
                return
            }
            if !shift && [123,124,125,126].contains(event.keyCode) {
                let old = selectedRange()
                super.keyDown(with:event)
                let p = selectedRange().location
                if let b = owner.blocks.first(where: { NSLocationInRange(p,$0.range) }) {
                    if let grid = b.view as? NativeTableView {
                        grid.focus(at:max(0,p-b.range.location))
                    } else {
                        let span = owner.displayRange(of:b)
                        owner.focusText(at: old.location <= p ? min(owner.storage.length,NSMaxRange(span)+1) : max(0,span.location-1))
                    }
                }
                return
            }
        }
        super.keyDown(with:event)
    }
    override func insertText(_ string: Any, replacementRange: NSRange) {
        guard owner?.ensureDraft() == true else { return }
        let value = (string as? NSAttributedString)?.string ?? string as? String ?? ""
        if !hasMarkedText() {
            let r = replacementRange.location == NSNotFound ? selectedRange() : replacementRange
            if r.length > 0, r == selectedRange(), replaceSelection(value) { return }
            typingAttributes = NativeMarkdown.bodyAttributes
        }
        super.insertText(value, replacementRange:replacementRange)
    }
    @discardableResult private func replaceSelection(_ value: String) -> Bool {
        guard let owner, selectedRange().length > 0, owner.ensureDraft() else { return false }
        let selection = selectedRange()
        if value.isEmpty, let block = owner.blocks.first(where: { $0.range == selection }) {
            if block.imageRow != nil, let media = block.view as? NativeMediaView {
                owner.removeImageColumn(media)
                return true
            }
            owner.replace(MarkdownSpacing.removal(of: selection, in: owner.source), with: "")
            return true
        }
        guard let change = NativeSelection.edit(owner.storage,range:selection,replacing:value) else { return false }
        owner.replace(change.range,with:change.value,selection:NSRange(location:change.caret,length:0))
        return true
    }
    override func deleteBackward(_ sender: Any?) {
        if !hasMarkedText(), replaceSelection("") { return }
        super.deleteBackward(sender)
    }
    override func deleteForward(_ sender: Any?) {
        if !hasMarkedText(), replaceSelection("") { return }
        super.deleteForward(sender)
    }
    override func paste(_ sender: Any?) {
        guard owner?.ensureDraft() == true else { return }
        if !pasteMarkdown(from:.general) { NSSound.beep() }
    }
    override func copy(_ sender: Any?) {
        guard owner != nil, selectedRange().length > 0 else { super.copy(sender); return }
        _ = copySelection(to:.general)
    }
    func copySelection(to board:NSPasteboard) -> Bool {
        guard let owner, selectedRange().length > 0 else { return false }
        let range = selectedRange()
        let edit = NativeSelection.edit(owner.storage,range:range,replacing:"")
        let selected = edit?.range ?? range
        let raw = edit?.clipboard ?? owner.source.substring(with:range)
        let plain = NativeMarkdown.projection(owner.storage,range:range).text
        let item = NSPasteboardItem()
        let images = owner.blocks.compactMap { block -> (NativeMediaView,Int)? in
            guard let media = block.view as? NativeMediaView, !media.source.isVideo,
                  NSIntersectionRange(block.range,selected) == block.range else { return nil }
            return (media, block.range.location - selected.location + (edit?.clipboardPrefix ?? 0))
        }
        item.setString(plain.isEmpty ? (images.isEmpty ? raw : "图片") : plain,forType:.string)
        do {
            try NoteImageClipboard.write(item,to:board,markdown:raw,images:images)
            return true
        } catch { owner.model.error = error.localizedDescription; return false }
    }
    override func cut(_ sender: Any?) {
        guard let owner, selectedRange().length > 0, owner.ensureDraft() else { return }
        guard copySelection(to:.general) else { return }
        if !replaceSelection("") { owner.replace(selectedRange(),with:"") }
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        fileDrop.end()
        if sender.draggingPasteboard.types?.contains(.fileURL) == true {
            guard isEditable else { return [] }
            fileDrop.begin(sender.draggingPasteboard.pasteboardItems ?? [])
            if let owner { fileDrop.update(in:owner, at:convert(sender.draggingLocation,from:nil)) }
            return .copy
        }
        return super.draggingEntered(sender)
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard fileDrop.active else { return super.draggingUpdated(sender) }
        guard let owner, isEditable else { fileDrop.end(); return [] }
        fileDrop.update(in:owner, at:convert(sender.draggingLocation,from:nil))
        return .copy
    }
    override func draggingExited(_ sender: NSDraggingInfo?) {
        fileDrop.end()
        super.draggingExited(sender)
    }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        fileDrop.end()
        guard let owner, isEditable else { return false }
        let board = sender.draggingPasteboard
        if board.availableType(from:[.fileURL,.png,.tiff,.URL]) != nil {
            let point = convert(sender.draggingLocation,from:nil)
            if let drop = owner.imageDrop(at:point, from:nil),
               let files = ImageFileDrop.files(board.pasteboardItems ?? []) {
                return owner.dropImageFiles(files,at:drop)
            }
            guard owner.ensureDraft() else { return false }
            var cursor = characterIndexForInsertion(at:point)
            if let block = owner.blocks.first(where:{ $0.kind == .media && NSLocationInRange(cursor,$0.range) }) {
                let last = block.imageRow.map { owner.blocks[$0.upperBound-1] } ?? block
                cursor = NSMaxRange(last.range)
            }
            owner.focusText(at:cursor)
            return pasteMarkdown(from:board)
        }
        return super.performDragOperation(sender)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for:event) ?? NSMenu()
        guard let owner, selectedRange().length > 0 else { return menu }
        owner.addExtractionItems(to:menu,selection:selectedRange())
        if isEditable {
            menu.addItem(.separator())
            for (title,command) in [(NSLocalizedString("Highlight",comment:""),"format.highlight"),
                (NSLocalizedString("Color…",comment:""),"format.highlight.choose"),
                (NSLocalizedString("Clear Highlight",comment:""),"format.highlight.clear")] {
                let item = menu.addItem(withTitle:title,action:#selector(formatSelection(_:)),keyEquivalent:"")
                item.target = self
                item.representedObject = command
            }
        }
        return menu
    }
    @objc private func formatSelection(_ item:NSMenuItem) {
        if let command = item.representedObject as? String { owner?.perform(command) }
    }
}

extension NativeReaderView {
    func toggleTask(at index: Int) -> Bool {
        guard editable, index >= 0, index < storage.length else { return false }
        var span = NSRange()
        guard let checked = storage.attribute(NativeMarkdown.taskKey,at:index,effectiveRange:&span) as? Bool,
              span.length == 3, ensureDraft() else { return false }
        replace(NSRange(location:span.location+1,length:1),with:checked ? " " : "x")
        setActiveLine(nil)
        return true
    }
    func replace(_ range: NSRange, with value: String, selection: NSRange? = nil) {
        guard range.location != NSNotFound, NSMaxRange(range) <= storage.length, ensureDraft(),
              !text.hasMarkedText() else { return }
        text.breakUndoCoalescing()
        guard text.shouldChangeText(in:range,replacementString:value) else { return }
        storage.replaceCharacters(in:range,with:value)
        let next = selection ?? NSRange(location:range.location+value.utf16.count,length:0)
        let cursor = min(max(0,next.location),storage.length)
        text.setSelectedRange(NSRange(location:cursor,length:min(max(0,next.length),storage.length-cursor)))
        text.didChangeText()
        text.breakUndoCoalescing()
        if !changingBlock { text.scrollRangeToVisible(text.selectedRange()) }
    }
    func complete() {
        guard !text.hasMarkedText() else { return }
        dismissExtraction()
        setActiveLine(nil)
        if editingSource != nil { editingSource = nil; styleDocument() }
        if draft != nil { _ = model.finishInlineNote() }
        if window?.firstResponder === text { window?.makeFirstResponder(nil) }
    }
    func drop(_ link: PageLink, at point: CGPoint) -> Bool {
        let pt = NSPoint(x:point.x+contentView.bounds.minX,y:point.y+contentView.bounds.minY)
        let p = min(storage.length,text.characterIndexForInsertion(at:pt))
        return insertLink(link,range:NSRange(location:p,length:0))
    }
    func listEdit(_ command:String) -> Bool {
        let range = text.selectedRange()
        guard let edit = NativeList.edit(source,selection:range,command:command) else { return false }
        guard !blocks.contains(where: { NSIntersectionRange(edit.range, $0.range).length > 0 }) else { return false }
        replace(edit.range,with:edit.value,selection:edit.selection)
        return true
    }
    func moveParagraph(forward:Bool) {
        let current = line(at:text.selectedRange().location)
        var pos = forward ? NSMaxRange(current) : max(0,current.location-1)
        while pos > 0 && pos < storage.length {
            let row = line(at:pos)
            if !source.substring(with:row).clean.isEmpty { pos = row.location; break }
            pos = forward ? NSMaxRange(row) : max(0,row.location-1)
        }
        if let block = blocks.first(where: { NSLocationInRange(pos,$0.range) }) {
            if let grid = block.view as? NativeTableView { grid.focus(at:pos-block.range.location); return }
            let span = displayRange(of:block)
            pos = forward ? min(storage.length,NSMaxRange(span)+1) : max(0,span.location-1)
        }
        if ensureDraft() { focusText(at:pos) }
    }
    func perform(_ command:String) {
        if command == "edit.find" { text.performFindPanelAction(NSMenuItem.findItem); return }
        guard editable else { return }
        if let table = focusedTable, table.perform(command:command) { return }
        if command.hasPrefix("paragraph.") || command == "edit.link" ||
           (command.hasPrefix("format.") && !command.hasPrefix("format.highlight")) {
            let range = source.paragraphRange(for: text.selectedRange())
            if blocks.contains(where: { NSIntersectionRange(range, $0.range).length > 0 }) {
                model.notice = "选区内含表格、图片或图表，请单独选择正文设置格式。"
                return
            }
        }
        if command == "edit.link" { chooseLink(); return }
        if command == "edit.undo" || command == "edit.redo" { undoEdit(redo:command == "edit.redo"); return }
        guard ensureDraft(command == "open" ? .rich : .paragraph) else { return }
        let selection = text.selectedRange()
        let selected = source.substring(with:selection)
        if command == "open" {
            if draft?.mode == .paragraph {
                guard model.finishInlineNote() else { return }
                model.beginInlineNote(path, offset:selection.location, mode:.rich)
            }
            focusText(at:selection.location)
            return
        }
        if command.hasPrefix("format.highlight") {
            if command == "format.highlight.choose" { pickColor() }
            else { applyHighlight(command.hasSuffix("clear") ? "clear" : "toggle") }
            return
        }
        if listEditIfNeeded(command) { return }
        if command == "table.insert" { insertTable(); return }
        if command == "paragraph.toc" {
            var headings = [String]()
            storage.enumerateAttribute(NativeMarkdown.headingKey,in:documentRange) { value, r, _ in
                guard let n = value as? Int else { return }
                let title = NativeMarkdown.projection(storage,range:line(at:r.location)).text.clean
                if !title.isEmpty { headings.append(String(repeating:"  ",count:max(0,n-1))+"- "+NotePaste.link(title,"#"+title)) }
            }
            if !headings.isEmpty {
                let edit = MarkdownSpacing.insertion(headings.joined(separator:"\n"), in: source, replacing: selection,
                                                     before: 1, after: 1)
                replace(selection, with: edit.value)
            }
            return
        }
        let pairs = ["format.bold":"**","format.italic":"*","format.strike":"~~","format.code":"`","format.math":"$"]
        if let marker = pairs[command] {
            let n = marker.utf16.count
            if selection.location >= n, NSMaxRange(selection)+n <= source.length,
               source.substring(with:NSRange(location:selection.location-n,length:n)) == marker,
               source.substring(with:NSRange(location:NSMaxRange(selection),length:n)) == marker {
                replace(NSRange(location:selection.location-n,length:selection.length+2*n),with:selected,
                        selection:NSRange(location:selection.location-n,length:selection.length))
            } else {
                replace(selection,with:marker+selected+marker,selection:NSRange(location:selection.location+n,length:selection.length))
            }
            return
        }
        guard command.hasPrefix("paragraph.") else { return }
        let range = source.paragraphRange(for:selection)
        let raw = source.substring(with:range)
        let tail = raw.hasSuffix("\n") ? "\n" : ""
        let content = String(raw.dropLast(tail.count))
        if ["paragraph.code","paragraph.math","paragraph.mermaid"].contains(command) {
            let fence = command == "paragraph.math" ? "$$" : "```"
            let prefix = fence+(command == "paragraph.mermaid" ? "mermaid" : "")+"\n"
            let body = content.isEmpty && command == "paragraph.mermaid" ? "flowchart LR\n    A --> B" : content
            editingSource = range.location
            replace(range,with:prefix+body+"\n"+fence+tail,selection:NSRange(location:range.location+prefix.utf16.count,length:body.utf16.count))
        } else {
            let level = Int(String(command.last ?? "0")) ?? 0
            let marker = command == "paragraph.quote" ? "> " : (level > 0 ? String(repeating:"#",count:min(6,level))+" " : "")
            let output = content.components(separatedBy:"\n").map {
                marker+$0.replacingOccurrences(of:#"^ {0,3}(?:#{1,6}|>|[-*+]|\d+[.)])\s+"#,with:"",options:.regularExpression)
            }.joined(separator:"\n")
            replace(range,with:output+tail,selection:NSRange(location:range.location+output.utf16.count,length:0))
        }
    }
    private func listEditIfNeeded(_ command: String) -> Bool {
        guard ["paragraph.bullet","paragraph.ordered","paragraph.task"].contains(command) else { return false }
        _ = listEdit(command)
        return true
    }
    private func applyHighlight(_ color:String) {
        if let change = NativeMarkdown.highlight(storage,range:text.selectedRange(),color:color,
                                                 excluding:blocks.map(\.range)) {
            replace(change.range,with:change.value)
            setActiveLine(nil)
        } else { NSSound.beep() }
    }
    private func pickColor() {
        let menu = NSMenu()
        for (color,label) in [("person","浅黄绿"),("mom","杏橙"),("investlog","薄荷绿"),("org","浅蓝"),
                              ("books","灰蓝"),("event","淡紫"),("insight","丁香紫"),("project","浅粉")] {
            let item = menu.addItem(withTitle:label,action:#selector(picked(_:)),keyEquivalent:"")
            item.target = self
            item.representedObject = color
            item.image = NSImage(size:NSSize(width:20,height:14),flipped:false) { rect in
                (NativeMarkdown.colors[color] ?? .clear).setFill()
                NSBezierPath(roundedRect:rect,xRadius:3,yRadius:3).fill()
                return true
            }
        }
        menu.popUp(positioning:nil,at:NSEvent.mouseLocation,in:nil)
    }
    @objc private func picked(_ sender:NSMenuItem) {
        if let color = sender.representedObject as? String { applyHighlight(color) }
    }
    private func insertTable() {
        let a = NSAlert()
        a.messageText = "插入表格"
        let rows = NSTextField(string:"3"), cols = NSTextField(string:"3")
        [rows,cols].forEach { $0.widthAnchor.constraint(equalToConstant:64).isActive = true }
        let stack = NSStackView(views:[NSTextField(labelWithString:"行数"),rows,NSTextField(labelWithString:"列数"),cols])
        stack.frame = NSRect(x:0,y:0,width:245,height:26)
        a.accessoryView = stack
        a.addButton(withTitle:"插入")
        a.addButton(withTitle:"取消")
        guard a.runModal() == .alertFirstButtonReturn else { return }
        let raw = NativeTableModel.create(rows:min(1000,max(1,rows.integerValue)),columns:min(100,max(1,cols.integerValue)))
        insertTable(raw)
    }

    func insertTable(_ raw: String) {
        let selection = text.selectedRange()
        let edit = MarkdownSpacing.insertion(raw, in: source, replacing: selection)
        replace(selection, with: edit.value)
        positionBlocks()
        (blocks.first(where:{ $0.range.location == edit.start })?.view as? NativeTableView)?.focus(row:0,column:0)
    }
}

private extension NSMenuItem {
    @MainActor static var findItem:NSMenuItem {
        let item = NSMenuItem()
        item.tag = NSTextFinder.Action.showFindInterface.rawValue
        return item
    }
}
