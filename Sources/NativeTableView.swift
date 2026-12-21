import AppKit

/// A single editable NSTextView overlays a lightweight, lazily drawn grid.
/// Only horizontal scrolling belongs to the grid; vertical scrolls go to the note.
@MainActor final class NativeTableView: NSView, NSTextViewDelegate {
    private let scroller = TableScroller()
    private let canvas = TableCanvas()
    private let field = TableField()
    private let toolbar = NSStackView()
    private var hover: NSTrackingArea?
    private var inside = false
    private var toolbarHeight: CGFloat { isEditable ? 21 : 0 }
    private let onChange: (String) -> Void
    private let onExit: (Int) -> Void
    var onHeightChange: (() -> Void)?
    var onFocus: (() -> Void)?
    var canEdit: () -> Bool = { true }
    var onLink: ((String) -> Void)?
    var onPassage: ((Int) -> Bool)?
    private var passages: [NativeTableCell:[(visible: NSRange, source: NSRange, color: NSColor)]] = [:]
    var pastedMarkdown: ((NSPasteboard) -> String?)?
    var isEditable = true {
        didSet {
            if !isEditable { finishEditing() }
            if isEditable != oldValue { needsLayout = true; onHeightChange?() }
        }
    }
    private var model: NativeTableModel
    var markdown: String { model.markdown }
    var composing: Bool { editing && field.hasMarkedText() }
    private var fixed: [CGFloat?]
    private var active = NativeTableCell()
    private var anchor: NativeTableCell?
    private var selection: NativeTableSelection { .init(anchor ?? active,active) }
    private var editing = false
    private var switching = false
    private var dirty = false
    private var originalCellRow: String?
    private var geometry = NativeTableGeometry()
    private var labels = [[NSAttributedString]]()
    private var measures = [[CGFloat]]()
    private var alignments = [NativeTableModel.Alignment]()
    private var insets = [CGFloat]()
    private var headerExtra: CGFloat = 0
    private var measuredWidth: CGFloat = -1
    private var hit: (cell: NativeTableCell, range: NSRange)?
    private var gap: CGFloat { isEditable ? 14 : 0 }
    private var currentHeight: CGFloat { geometry.height + gap + toolbarHeight + (geometry.width > measuredWidth ? max(12,NSScroller.scrollerWidth(for:.regular,scrollerStyle:NSScroller.preferredScrollerStyle)) : 0) }
    private var dragWidth: (column:Int, start:CGFloat, width:CGFloat)?
    private var dragStart: NativeTableCell?
    override var isFlipped: Bool { true }

    init(markdown: String, onChange: @escaping (String) -> Void, onExit: @escaping (Int) -> Void) {
        let parsed = NativeTableModel(markdown)
        model = parsed ?? NativeTableModel(NativeTableModel.create(rows:1,columns:1))!
        fixed = Array(repeating:nil,count:model.columnCount)
        self.onChange = onChange
        self.onExit = onExit
        super.init(frame:.zero)
        canvas.table = self
        canvas.setAccessibilityRole(.table)
        canvas.setAccessibilityLabel("Markdown")
        scroller.drawsBackground = false
        scroller.hasVerticalScroller = false
        scroller.hasHorizontalScroller = true
        scroller.autohidesScrollers = true
        scroller.horizontalScrollElasticity = .none
        scroller.verticalScrollElasticity = .none
        scroller.documentView = canvas
        addSubview(scroller)
        let lang = Bundle.main.preferredLocalizations.first ?? "en"
        let titles = lang.hasPrefix("zh-Hant") ? ["＋列","＋欄","表格操作 ⋯"] :
            lang.hasPrefix("zh") ? ["＋行","＋列","表格操作 ⋯"] : ["＋ Row","＋ Column","Table ⋯"]
        toolbar.orientation = .horizontal
        toolbar.spacing = 4
        for (tag,title) in titles.enumerated() {
            let button = NSButton(title:title,target:self,action:#selector(toolbarClick(_:)))
            button.tag = tag
            button.isBordered = false
            button.controlSize = .small
            button.font = .systemFont(ofSize:11)
            toolbar.addArrangedSubview(button)
        }
        toolbar.isHidden = true
        addSubview(toolbar)
        field.table = self
        field.isRichText = false
        field.drawsBackground = false
        field.selectedTextAttributes = [.backgroundColor:NativeTableStyle.textSelection, .foregroundColor:NativeTableStyle.ink]
        field.insertionPointColor = NativeTableStyle.ink
        field.isAutomaticQuoteSubstitutionEnabled = false
        field.isAutomaticDashSubstitutionEnabled = false
        field.isAutomaticTextReplacementEnabled = false
        field.isAutomaticLinkDetectionEnabled = false
        field.isContinuousSpellCheckingEnabled = false
        field.isHorizontallyResizable = false
        field.isVerticallyResizable = false
        field.minSize = .zero
        field.maxSize = NSSize(width:CGFloat.greatestFiniteMagnitude,height:CGFloat.greatestFiniteMagnitude)
        field.textContainerInset = .zero
        field.textContainer?.lineFragmentPadding = 0
        field.textContainer?.widthTracksTextView = true
        field.textContainer?.heightTracksTextView = false
        field.textContainer?.containerSize = NSSize(width:100,height:CGFloat.greatestFiniteMagnitude)
        field.allowsUndo = false // The note owns a single undo stack, including structural edits.
        field.delegate = self
        field.isHidden = true
        canvas.addSubview(field)
        isEditable = parsed != nil
        reloadLabels()
    }
    required init?(coder: NSCoder) { nil }

    private func label(_ row: Int, _ column: Int) -> NSAttributedString {
        NativeTableStyle.label(model[row,column],header:row == 0,align:alignments[column])
    }
    private func alignColumn(_ column: Int) {
        let display = NativeTableStyle.displayAlignment(model.alignments[column],labels:labels,column:column)
        guard display != alignments[column] else { return }
        alignments[column] = display
        let style = NativeTableStyle.paragraph(display)
        for r in labels.indices {
            let value = NSMutableAttributedString(attributedString:labels[r][column])
            value.addAttribute(.paragraphStyle,value:style,range:NSRange(location:0,length:value.length))
            labels[r][column] = value
        }
    }
    private func textRect(_ cell: NativeTableCell) -> NSRect {
        geometry.rect(cell).insetBy(dx:insets[cell.column],dy:5 + (cell.row == 0 ? headerExtra/2 : 0))
    }
    private func reloadLabels() {
        passages.removeAll()
        alignments = model.alignments
        labels = (0..<model.rowCount).map { r in (0..<model.columnCount).map { label(r,$0) } }
        for c in alignments.indices { alignColumn(c) }
        measures = labels.map { $0.map { ceil($0.size().width) } }
        measuredWidth = -1
        dirty = false
    }

    private func rowHeight(_ row: Int, widths: [CGFloat]) -> CGFloat {
        var h: CGFloat = 30
        for c in widths.indices {
            if editing && row == active.row && c == active.column {
                let text = NSAttributedString(string:field.string + "\u{200b}",attributes:[.font:field.font ?? NativeTableStyle.font,
                                    .paragraphStyle:NativeTableStyle.paragraph(alignments[c])])
                h = max(h, NativeTableStyle.height(text,width:widths[c],inset:insets[c]))
            } else {
                h = max(h,NativeTableStyle.height(labels[row][c],width:widths[c],inset:insets[c]))
            }
        }
        return h + (row == 0 ? headerExtra : 0)
    }

    func height(for width: CGFloat) -> CGFloat {
        let viewport = max(1,floor(width))
        if measuredWidth != viewport {
            measuredWidth = viewport
            let columns = NativeTableGeometry.widths(for:viewport,measures:measures,fixed:fixed)
            // Measure against exactly the same pixel boundaries used when drawing.
            var right: CGFloat = 0
            let rounded = columns.map { width -> CGFloat in
                let start = right.rounded()
                right += width
                return right.rounded() - start
            }
            insets = rounded.indices.map { c in
                let longest = measures.reduce(CGFloat.zero) { max($0,$1[c]) }
                return NativeTableStyle.inset(width:rounded[c],longest:longest)
            }
            headerExtra = viewport >= 520 && right.rounded() <= viewport ? 4 : 0
            let heights = (0..<model.rowCount).map { rowHeight($0,widths:rounded) }
            geometry.resize(widths:rounded,heights:heights)
            needsLayout = true
            canvas.needsDisplay = true
        }
        return currentHeight
    }
    override func layout() {
        super.layout()
        _ = height(for:bounds.width)
        updateFrames()
    }
    private func updateFrames() {
        scroller.frame = NSRect(x:0,y:toolbarHeight,width:bounds.width,height:max(0,bounds.height-gap-toolbarHeight))
        let size = toolbar.fittingSize
        toolbar.frame = NSRect(x:max(0,bounds.width-size.width),y:0,width:min(bounds.width,size.width),height:toolbarHeight)
        toolbar.isHidden = !isEditable || (!inside && !editing)
        canvas.setFrameSize(NSSize(width:geometry.width,height:geometry.height))
        if editing { field.frame = textRect(active) }
        window?.invalidateCursorRects(for:canvas)
    }
    private func reflow() {
        let oldHeight = currentHeight
        measuredWidth = -1
        let newHeight = height(for:bounds.width)
        updateFrames()
        if abs(oldHeight-newHeight) > 0.5 { onHeightChange?() }
    }
    private func sizeEditingRow() {
        guard editing else { return }
        let columns = (0..<model.columnCount).map { geometry.x[$0+1]-geometry.x[$0] }
        let oldHeight = geometry.height
        geometry.update(row:active.row,height:rowHeight(active.row,widths:columns))
        updateFrames()
        if oldHeight != geometry.height {
            canvas.needsDisplay = true
            onHeightChange?()
        }
    }

    func update(markdown: String) {
        guard markdown != self.markdown, let incoming = NativeTableModel(markdown) else { return }
        let wasEditing = editing, caret = field.selectedRange().location
        let oldHeight = currentHeight
        switching = true
        editing = false
        model = incoming
        anchor = nil
        active = model.clamped(active)
        if fixed.count != model.columnCount { fixed = Array(repeating:nil,count:model.columnCount) }
        hit = nil
        reloadLabels()
        _ = height(for:bounds.width)
        switching = false
        updateFrames()
        if oldHeight != currentHeight { onHeightChange?() }
        if wasEditing { begin(active,offset:caret) }
    }

    private func projected(_ range: NSRange, in cell: NativeTableCell) -> NSRange {
        let raw = model[cell.row,cell.column] as NSString
        let rendered = labels[cell.row][cell.column].string as NSString
        let safe = NSIntersectionRange(range,NSRange(location:0,length:raw.length))
        if raw == rendered { return safe }
        guard safe.length > 0 else { return NSRange(location:0,length:0) }
        let snippet = raw.substring(with:safe)
        let target = NativeTableStyle.label(snippet,header:false,align:.natural).string
        guard !target.isEmpty else { return NSRange(location:0,length:0) }
        let before = raw.substring(to:safe.location)
        let count = before.components(separatedBy:snippet).count-1
        var found = rendered.range(of:target)
        for _ in 0..<count where found.location != NSNotFound {
            let start = NSMaxRange(found)
            found = rendered.range(of:target,range:NSRange(location:start,length:rendered.length-start))
        }
        if found.location == NSNotFound { found = rendered.range(of:target) }
        return found.location == NSNotFound ? NSRange(location:0,length:rendered.length) : found
    }

    func setPassages(_ ranges: [(NSRange,NSColor)]) {
        passages.removeAll()
        for (range,color) in ranges where range.location != NSNotFound && range.length > 0 {
            model.enumerateCells(in:range) { cell, local, source in
                let visible = projected(local,in:cell)
                if visible.length > 0 { passages[cell,default:[]].append((visible,source,color)) }
            }
        }
        canvas.needsDisplay = true
    }

    func highlight(_ range: NSRange?) {
        guard let range, range.location != NSNotFound else { hit = nil; canvas.needsDisplay = true; return }
        let found = model.locate(range.location)
        let start = max(0, range.location-found.range.location)
        hit = (found.cell, NSRange(location:start,length:range.length))
        _ = height(for:bounds.width)
        let rect = geometry.rect(found.cell)
        canvas.scrollToVisible(rect)
        scrollToVisible(convert(rect,from:canvas))
        canvas.needsDisplay = true
    }
    func focus(row: Int, column: Int) {
        begin(model.clamped(.init(row:row,column:column)))
    }
    func focus(at offset: Int) {
        let found = model.locate(offset)
        begin(found.cell,offset:offset-found.range.location)
    }
    private func begin(_ cell: NativeTableCell, offset: Int? = nil) {
        guard isEditable, !model.markdown.isEmpty, canEdit() else { return }
        if editing && active == cell && !field.isHidden {
            if let offset { select(offset) }
            return
        }
        finishEditing()
        onFocus?()
        _ = height(for:bounds.width)
        switching = true
        active = cell
        anchor = nil
        editing = true
        field.isHidden = false
        field.font = active.row == 0 ? NativeTableStyle.header : NativeTableStyle.font
        field.textColor = active.row == 0 ? NativeTableStyle.headingInk : NativeTableStyle.ink
        let style = NativeTableStyle.paragraph(alignments[active.column])
        field.defaultParagraphStyle = style
        originalCellRow = model.rowSource(cell.row)
        field.string = model[cell.row,cell.column]
        field.alignment = style.alignment
        field.setAccessibilityLabel("第 \(cell.row+1) 行，第 \(cell.column+1) 列")
        sizeEditingRow()
        window?.makeFirstResponder(field)
        select(offset ?? field.string.utf16.count)
        switching = false
        revealCell()
    }
    private func select(_ offset: Int) {
        let length = field.string.utf16.count
        var position = min(length,max(0,offset))
        if position < length { position = (field.string as NSString).rangeOfComposedCharacterSequence(at:position).location }
        field.setSelectedRange(NSRange(location:position,length:0))
    }
    private func revealCell() {
        canvas.needsDisplay = true
        let rect = geometry.rect(active)
        canvas.scrollToVisible(rect)
        scrollToVisible(convert(rect,from:canvas))
    }
    private func finishEditing() {
        guard editing else { return }
        if field.hasMarkedText() { field.unmarkText(); commitField() }
        switching = true
        editing = false
        field.isHidden = true
        switching = false
        if dirty {
            let r = active.row, c = active.column
            labels[r][c] = label(r,c)
            alignColumn(c)
            measures[r][c] = ceil(labels[r][c].size().width)
            dirty = false
        }
        reflow()
        canvas.needsDisplay = true
    }
    private func leave(_ direction: Int) {
        finishEditing()
        anchor = nil
        onExit(direction)
    }
    func textDidChange(_ notification: Notification) {
        guard editing, !switching else { return }
        if !field.hasMarkedText() { commitField() }
        sizeEditingRow()
    }
    private func commitField() {
        guard canEdit() else {
            switching = true
            field.string = model[active.row,active.column]
            switching = false
            return
        }
        let before = model.markdown
        model.set(field.string,at:active,original:originalCellRow)
        guard model.markdown != before else { return }
        dirty = true
        passages.removeValue(forKey:active)
        hit = nil
        onChange(model.markdown)
    }
    func textDidEndEditing(_ notification: Notification) {
        if !switching && editing && field.window != nil { finishEditing() }
    }
    private func selectRectangle(from a: NativeTableCell, to b: NativeTableCell) {
        finishEditing()
        if isEditable { onFocus?() }
        anchor = a
        active = b
        window?.makeFirstResponder(canvas)
        revealCell()
    }

    private func changed(from old: String, target: NativeTableCell) {
        guard markdown != old else { if isEditable { begin(active) }; return }
        anchor = nil
        hit = nil
        if markdown.isEmpty {
            isHidden = true
            onChange("")
            return
        }
        let oldHeight = currentHeight
        active = model.clamped(target)
        reloadLabels()
        _ = height(for:bounds.width)
        updateFrames()
        onChange(markdown)
        if oldHeight != currentHeight { onHeightChange?() }
        begin(active)
    }

    @discardableResult func perform(command: String) -> Bool {
        let id = command.hasPrefix("table.") ? String(command.dropFirst(6)) : command
        guard !field.hasMarkedText(), !markdown.isEmpty else { return false }
        if id.hasPrefix("format."), editing, isEditable { return canEdit() && format(id) }
        switch id {
        case "selectTable": selectRectangle(from:.init(),to:model.last); return true
        case "copyTable", "cutTable": copySelection(cut:id == "cutTable",whole:true); return true
        case "edit.copy", "edit.cut": copySelection(cut:id == "edit.cut"); return true
        case "edit.paste": return pasteBoard()
        case "resetWidths":
            fixed = Array(repeating:nil,count:model.columnCount)
            reflow()
            return true
        default: break
        }
        guard isEditable, Self.actions.contains(where: { $0.0 == id }), canEdit() else { return false }
        onFocus?()
        finishEditing()
        let old = markdown, current = selection
        guard let target = model.operate(id,at:active,selection:current,widths:&fixed) else { return false }
        changed(from:old,target:target)
        return true
    }
    private func format(_ command: String) -> Bool {
        let range = field.selectedRange()
        let text = field.string as NSString
        guard range.location != NSNotFound, NSMaxRange(range) <= text.length else { return false }
        let selected = text.substring(with:range)
        if command == "format.highlight.choose" {
            let menu = NSMenu()
            for (key,title) in [("person","浅黄绿"),("mom","杏橙"),("investlog","薄荷绿"),("org","浅蓝"),
                                ("books","灰蓝"),("event","淡紫"),("insight","丁香紫"),("project","浅粉"),("clear","Clear Highlight")] {
                let item = menu.addItem(withTitle:NSLocalizedString(title,comment:""),action:#selector(highlightSelection(_:)),keyEquivalent:"")
                item.target = self
                item.representedObject = key
                if let fill = NativeTableStyle.color(key) {
                    item.image = NSImage(size:NSSize(width:36,height:14),flipped:false) { rect in
                        fill.setFill()
                        rect.fill()
                        return true
                    }
                }
            }
            menu.popUp(positioning:nil,at:.init(x:0,y:field.bounds.maxY),in:field)
            return true
        }
        var prefix: String, suffix: String
        if command.hasPrefix("format.highlight") {
            guard range.length > 0 else { return true }
            let color = command == "format.highlight" ? UserDefaults.standard.string(forKey:"textHighlightColor") ?? "person" :
                String(command.dropFirst("format.highlight.".count))
            let before = text.substring(to:range.location)
            let after = text.substring(from:NSMaxRange(range))
            var outer = range
            if let start = before.range(of:#"<mark data-hl="[a-z]+">$"#, options:.regularExpression), after.hasPrefix("</mark>") {
                let n = before[start].utf16.count
                outer = NSRange(location:range.location-n,length:range.length+n+7)
            } else if before.hasSuffix("==") && after.hasPrefix("==") {
                outer = NSRange(location:range.location-2,length:range.length+4)
            }
            guard color == "clear" || NativeTableStyle.color(color) != nil else { return true }
            let clear = color == "clear" || (command == "format.highlight" && outer != range)
            prefix = clear ? "" : "<mark data-hl=\"\(color)\">"
            suffix = clear ? "" : "</mark>"
            field.insertText(prefix+selected+suffix,replacementRange:outer)
            field.setSelectedRange(NSRange(location:outer.location+prefix.utf16.count,length:range.length))
            return true
        }
        guard let marker = ["format.bold":"**","format.italic":"*","format.strike":"~~","format.code":"`","format.math":"$"][command] else { return false }
        let n = marker.utf16.count
        if text.substring(to:range.location).hasSuffix(marker) && text.substring(from:NSMaxRange(range)).hasPrefix(marker) {
            let outer = NSRange(location:range.location-n,length:range.length+2*n)
            field.insertText(selected,replacementRange:outer)
            field.setSelectedRange(NSRange(location:outer.location,length:range.length))
        } else {
            field.insertText(marker+selected+marker,replacementRange:range)
            field.setSelectedRange(NSRange(location:range.location+n,length:range.length))
        }
        return true
    }
    @objc private func highlightSelection(_ sender: NSMenuItem) {
        if let key = sender.representedObject as? String { perform(command:"format.highlight."+key) }
    }
    func pasteCells(_ text: String) {
        guard isEditable, !field.hasMarkedText(), !markdown.isEmpty, canEdit() else { return }
        onFocus?()
        finishEditing()
        let old = markdown, rect = selection
        model.paste(text,into:rect)
        if model.columnCount > fixed.count { fixed += Array(repeating:nil,count:model.columnCount-fixed.count) }
        changed(from:old,target:.init(row:rect.rows.lowerBound,column:rect.columns.lowerBound))
    }

    private static let tableType = NSPasteboard.PasteboardType("app.feynman.markdown-table")
    private static let cellsType = NSPasteboard.PasteboardType("app.feynman.table-cells")
    fileprivate func copySelection(cut: Bool, whole: Bool = false) {
        guard !field.hasMarkedText(), !markdown.isEmpty else { return }
        let rect = selection
        let all = whole || (anchor != nil && rect.rows.count == model.rowCount && rect.columns.count == model.columnCount)
        let text = all ? markdown : model.tsv(rect)
        let item = NSPasteboardItem()
        guard item.setString(text,forType:.string), item.setString(text,forType:all ? Self.tableType : Self.cellsType) else { return }
        let board = NSPasteboard.general
        board.clearContents()
        guard board.writeObjects([item]), cut && isEditable else { return }
        if all { perform(command:"deleteTable") } else { pasteCells("") }
    }
    fileprivate func pasteBoard() -> Bool {
        guard isEditable else { return false }
        let board = NSPasteboard.general
        if let cells = board.string(forType:Self.cellsType) ?? board.string(forType:Self.tableType) {
            pasteCells(cells)
            return true
        }
        if board.availableType(from:[.html,.rtf]) != nil, let md = pastedMarkdown?(board) {
            let table = md.trimmingCharacters(in:.newlines)
            if NativeTableModel(table) != nil { pasteCells(table); return true }
            if editing { field.insertText(md,replacementRange:field.selectedRange()); return true }
        }
        guard let str = board.string(forType:.string), !editing || str.contains(where: { $0.isNewline || $0 == "\t" }) else { return false }
        pasteCells(str)
        return true
    }

    fileprivate func handle(_ event: NSEvent) -> Bool {
        guard !field.hasMarkedText() else { return false }
        let flags = event.modifierFlags.intersection([.command,.shift,.control,.option])
        let code = event.keyCode
        if flags == [.command], event.charactersIgnoringModifiers?.lowercased() == "a" {
            return perform(command:"selectTable")
        }
        if flags.contains(.option) {
            let move = flags.contains(.shift)
            if flags.contains(.command) || flags.contains(.control) {
                if code == 51 { return perform(command:move ? "deleteColumn" : "deleteRow") }
                if let action = [123:"columnLeft",124:"columnRight",125:"rowBelow",126:"rowAbove"][Int(code)] {
                    return perform(command:action)
                }
            } else if move, let action = [123:"moveColumnLeft",124:"moveColumnRight",125:"moveRowDown",126:"moveRowUp"][Int(code)] {
                return perform(command:action)
            }
            return false
        }
        guard flags.subtracting([.shift]).isEmpty else { return false }
        if code == 53 { leave(0); return true }
        if code == 48 && isEditable {
            let index = active.row * model.columnCount + active.column + (flags.contains(.shift) ? -1 : 1)
            if index < 0 { leave(-1) }
            else if index >= model.rowCount*model.columnCount {
                perform(command:"rowBelow")
                focus(row:model.last.row,column:0)
            } else { focus(row:index/model.columnCount,column:index%model.columnCount) }
            return true
        }
        if !editing && (code == 51 || code == 117) && isEditable {
            let rect = selection
            if rect.rows.count == model.rowCount && rect.columns.count == model.columnCount { perform(command:"deleteTable") }
            else { pasteCells("") }
            return true
        }
        if !editing && (code == 36 || code == 76) { begin(active); return true }
        guard (123...126).contains(code) else { return false }
        if editing {
            guard flags.isEmpty && code >= 125 else { return false }
            let range = field.selectedRange()
            guard range.length == 0 else { return false }
            if let manager = field.layoutManager, let container = field.textContainer {
                manager.ensureLayout(for:container)
                let p = field.firstRect(forCharacterRange:range,actualRange:nil)
                let edge = code == 126 ? 0 : field.string.utf16.count
                let q = field.firstRect(forCharacterRange:NSRange(location:edge,length:0),actualRange:nil)
                if abs(p.minY-q.minY) > 1 { return false }
            }
        }
        let step = code == 126 || code == 123 ? -1 : 1
        var next = active
        if code <= 124 { next.column += step } else { next.row += step }
        if flags.contains(.shift) { selectRectangle(from:anchor ?? active,to:model.clamped(next)) }
        else if next.row < 0 || next.row >= model.rowCount { leave(step) }
        else if isEditable { begin(model.clamped(next),offset:editing ? field.selectedRange().location : nil) }
        else { selectRectangle(from:model.clamped(next),to:model.clamped(next)) }
        return true
    }

    fileprivate func drawCells(_ dirtyRect: NSRect) {
        guard !markdown.isEmpty, geometry.width > 0, geometry.height > 0 else { return }
        let visible = dirtyRect.intersection(NSRect(x:0,y:0,width:geometry.width,height:geometry.height))
        guard !visible.isEmpty, let first = geometry.at(visible.origin),
              let last = geometry.at(NSPoint(x:visible.maxX.nextDown,y:visible.maxY.nextDown)) else { return }
        let selection = self.selection
        let showSelection = editing || (anchor != nil && window?.firstResponder === canvas)
        let outline = NSRect(x:0,y:0,width:geometry.width,height:geometry.height)
        let hairline = 1 / max(1,canvas.window?.backingScaleFactor ?? 1)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSBezierPath(roundedRect:outline,xRadius:6,yRadius:6).addClip()
        for row in first.row...last.row {
            let fill = row == 0 ? NativeTableStyle.headingFill : row.isMultiple(of:2) ? NativeTableStyle.stripe : NativeTableStyle.surface
            fill.setFill()
            NSRect(x:0,y:geometry.y[row],width:geometry.width,height:geometry.y[row+1]-geometry.y[row]).fill()
            for column in first.column...last.column {
                let cell = NativeTableCell(row:row,column:column)
                let rect = geometry.rect(cell)
                let selected = showSelection && selection.contains(cell)
                // One separator per edge prevents adjacent outlines from doubling.
                if column > 0 {
                    NativeTableStyle.divider.setFill()
                    NSRect(x:rect.minX,y:rect.minY,width:hairline,height:rect.height).fill()
                }
                if row < model.last.row {
                    (row == 0 ? NativeTableStyle.headingDivider : NativeTableStyle.divider).setFill()
                    let thickness = row == 0 ? 1 : hairline
                    NSRect(x:rect.minX,y:rect.maxY-thickness,width:rect.width,height:thickness).fill()
                }
                if selected {
                    NativeTableStyle.selectionOverlay.setFill()
                    rect.fill()
                }
                if editing && cell == active { continue }
                var label = labels[row][column]
                if hit?.cell == cell || passages[cell] != nil {
                    let marked = NSMutableAttributedString(attributedString:label)
                    for item in passages[cell] ?? [] where NSMaxRange(item.visible) <= marked.length {
                        marked.addAttributes([.backgroundColor:item.color,.foregroundColor:NativeTableStyle.markedInk],range:item.visible)
                    }
                    if let hit, hit.cell == cell {
                        marked.addAttributes([.backgroundColor:NSColor.systemYellow,.foregroundColor:NativeTableStyle.markedInk],range:projected(hit.range,in:cell))
                    }
                    label = marked
                }
                label.draw(with:textRect(cell),options:NativeTableStyle.options)
            }
        }
        NativeTableStyle.edge.setStroke()
        let frame = NSBezierPath(roundedRect:outline.insetBy(dx:hairline/2,dy:hairline/2),xRadius:6,yRadius:6)
        frame.lineWidth = hairline
        frame.stroke()
        if showSelection {
            let start = geometry.rect(.init(row:selection.rows.lowerBound,column:selection.columns.lowerBound))
            let end = geometry.rect(.init(row:selection.rows.upperBound,column:selection.columns.upperBound))
            NativeTableStyle.selectionEdge.setStroke()
            NSBezierPath(rect:start.union(end).insetBy(dx:0.5,dy:0.5)).stroke()
        }
    }

    private func textIndex(at p: NSPoint, cell: NativeTableCell) -> Int? {
        let label = labels[cell.row][cell.column]
        guard label.length > 0 else { return nil }
        let area = textRect(cell)
        guard area.contains(p) else { return nil }
        let storage = NSTextStorage(attributedString:label)
        let layout = NSLayoutManager()
        let container = NSTextContainer(size:area.size)
        container.lineFragmentPadding = 0
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        let point = NSPoint(x:p.x-area.minX,y:p.y-area.minY)
        let glyph = layout.glyphIndex(for:point,in:container)
        guard glyph < layout.numberOfGlyphs,
              layout.boundingRect(forGlyphRange:NSRange(location:glyph,length:1),in:container).contains(point) else { return nil }
        let index = layout.characterIndexForGlyph(at:glyph)
        guard index < label.length else { return nil }
        return index
    }
    fileprivate func resetCursors() {
        guard geometry.y.count > 1 else { return }
        canvas.addCursorRect(canvas.visibleRect,cursor:isEditable ? .iBeam : .arrow)
        for edge in geometry.x.dropFirst() {
            let rect = NSRect(x:edge-5,y:0,width:9,height:geometry.y[1])
            canvas.addCursorRect(rect,cursor:.resizeLeftRight)
        }
    }
    fileprivate func mouseAction(_ event: NSEvent) {
        let point = canvas.convert(event.locationInWindow,from:nil)
        switch event.type {
        case .leftMouseDown:
            dragStart = nil; dragWidth = nil
            guard let cell = geometry.at(point) else { return }
            if cell.row == 0, let edge = geometry.x.indices.dropFirst().first(where: { abs(geometry.x[$0]-point.x) < 5 }) {
                if event.clickCount >= 2 { fixed[edge-1] = nil; reflow() }
                else { dragWidth = (edge-1,event.locationInWindow.x,geometry.x[edge]-geometry.x[edge-1]) }
                return
            }
            if event.modifierFlags.contains(.shift) { selectRectangle(from:anchor ?? active,to:cell); return }
            if (passages[cell] != nil || model[cell.row,cell.column].contains("[")),
               let index = textIndex(at:point,cell:cell) {
                for item in passages[cell] ?? [] where NSLocationInRange(index,item.visible) {
                    if onPassage?(item.source.location + min(item.source.length-1,index-item.visible.location)) == true { return }
                }
                if let onLink, let href = labels[cell.row][cell.column].attribute(.link,at:index,effectiveRange:nil) as? String {
                    onLink(href)
                    return
                }
            }
            dragStart = cell
            if isEditable {
                let relative = point.x-textRect(cell).minX
                begin(cell)
                guard editing, active == cell else { return }
                let pos = field.characterIndexForInsertion(at:NSPoint(x:relative,y:point.y-textRect(cell).minY))
                if pos != NSNotFound { select(pos) }
                if event.clickCount >= 2 { field.setSelectedRange(NSRange(location:0,length:field.string.utf16.count)) }
            } else { selectRectangle(from:cell,to:cell) }
        case .leftMouseDragged:
            if let drag = dragWidth {
                fixed[drag.column] = max(48,drag.width+event.locationInWindow.x-drag.start)
                reflow()
            } else if let start = dragStart, let next = geometry.at(point), next != start || anchor != nil {
                selectRectangle(from:start,to:next)
                canvas.autoscroll(with:event)
            }
        case .leftMouseUp: dragWidth = nil; dragStart = nil
        default: break
        }
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hover { removeTrackingArea(hover) }
        let area = NSTrackingArea(rect:.zero,options:[.activeInKeyWindow,.mouseEnteredAndExited,.inVisibleRect],owner:self,userInfo:nil)
        addTrackingArea(area)
        hover = area
    }
    override func mouseEntered(with event: NSEvent) { inside = true; toolbar.isHidden = !isEditable }
    override func mouseExited(with event: NSEvent) { inside = false; toolbar.isHidden = !editing }
    @objc private func toolbarClick(_ button: NSButton) {
        if button.tag == 2 { actionMenu().popUp(positioning:nil,at:.init(x:0,y:button.bounds.maxY),in:button) }
        else { perform(command:button.tag == 0 ? "rowBelow" : "columnRight") }
    }
    override func mouseDown(with event: NSEvent) {
        if isEditable && convert(event.locationInWindow,from:nil).y >= bounds.height-gap { leave(1) }
        else { super.mouseDown(with:event) }
    }

    private static let actions = [
        ("selectTable","Select Table","选中整表","選取整個表格"),("copyTable","Copy Table","复制整表","複製整個表格"),
        ("cutTable","Cut Table","剪切整表","剪下整個表格"),("deleteTable","Delete Table","删除整表","刪除整個表格"),
        ("rowAbove","Insert Row Above","",""),("rowBelow","Insert Row Below","",""),
        ("columnLeft","Insert Column Left","",""),("columnRight","Insert Column Right","",""),
        ("deleteRow","Delete Row","",""),("deleteColumn","Delete Column","",""),
        ("moveRowUp","Move Row Up","",""),("moveRowDown","Move Row Down","",""),
        ("moveColumnLeft","Move Column Left","",""),("moveColumnRight","Move Column Right","",""),
        ("alignLeft","Align Column Left","",""),("alignCenter","Center Column","",""),("alignRight","Align Column Right","",""),
        ("resetWidths","Fit Columns to Content","按内容调整列宽","依內容調整欄寬")
    ]
    fileprivate func menuForCell(_ event: NSEvent) -> NSMenu {
        let pos = canvas.convert(event.locationInWindow,from:nil)
        if let cell = geometry.at(pos), !selection.contains(cell) { selectRectangle(from:cell,to:cell) }
        return actionMenu()
    }
    private func actionMenu() -> NSMenu {
        let language = Bundle.main.preferredLocalizations.first ?? "en"
        let menu = NSMenu()
        for (id,key,hans,hant) in Self.actions {
            if !isEditable && !["selectTable","copyTable","resetWidths"].contains(id) { continue }
            if ["rowAbove","deleteRow","moveRowUp","alignLeft","resetWidths"].contains(id) { menu.addItem(.separator()) }
            let title = hans.isEmpty ? NSLocalizedString(key,comment:"") : language.hasPrefix("zh-Hant") ? hant : language.hasPrefix("zh") ? hans : key
            let item = menu.addItem(withTitle:title,action:#selector(choose(_:)),keyEquivalent:"")
            item.target = self
            item.representedObject = id
        }
        return menu
    }
    @objc private func choose(_ item: NSMenuItem) {
        if let id = item.representedObject as? String { perform(command:id) }
    }
}

@MainActor private final class TableScroller: NSScrollView {
    override func scrollWheel(with event: NSEvent) {
        if abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) { nextResponder?.scrollWheel(with:event) }
        else { super.scrollWheel(with:event) }
    }
}

@MainActor private final class TableCanvas: NSView {
    weak var table: NativeTableView?
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func draw(_ dirtyRect: NSRect) { table?.drawCells(dirtyRect) }
    override func resetCursorRects() { table?.resetCursors() }
    override func mouseDown(with event: NSEvent) { table?.mouseAction(event) }
    override func mouseDragged(with event: NSEvent) { table?.mouseAction(event) }
    override func mouseUp(with event: NSEvent) { table?.mouseAction(event) }
    override func menu(for event: NSEvent) -> NSMenu? { table?.menuForCell(event) }
    override func keyDown(with event: NSEvent) {
        if table?.handle(event) != true { super.keyDown(with:event) }
    }
    @objc func copy(_ sender: Any?) { table?.copySelection(cut:false) }
    @objc func cut(_ sender: Any?) { table?.copySelection(cut:true) }
    @objc func paste(_ sender: Any?) { _ = table?.pasteBoard() }
    override func selectAll(_ sender: Any?) { _ = table?.perform(command:"selectTable") }
}

@MainActor private final class TableField: NSTextView {
    weak var table: NativeTableView?
    override func keyDown(with event: NSEvent) {
        if table?.handle(event) != true { super.keyDown(with:event) }
    }
    override func selectAll(_ sender: Any?) { _ = table?.perform(command:"selectTable") }
    override func menu(for event: NSEvent) -> NSMenu? {
        selectedRange().length > 0 ? super.menu(for:event) : table?.menuForCell(event)
    }
    override func copy(_ sender: Any?) {
        if selectedRange().length == 0 { table?.copySelection(cut:false) } else { super.copy(sender) }
    }
    override func cut(_ sender: Any?) {
        if selectedRange().length == 0 { table?.copySelection(cut:true) } else { super.cut(sender) }
    }
    override func paste(_ sender: Any?) {
        if table?.pasteBoard() != true { super.pasteAsPlainText(sender) }
    }
    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(copy(_:)) || item.action == #selector(cut(_:)) { return !hasMarkedText() }
        return super.validateUserInterfaceItem(item)
    }
}
