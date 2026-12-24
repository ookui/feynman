import SwiftUI
import AppKit
import NoteCore

struct Mark: Equatable {
    var id: String
    var kind: String
    var title: String
    var anchor: Anchor
}

struct Reader: View {
    @ObservedObject var model: Workspace
    var path: String
    var bodyText: String
    var extract = false
    var questionHistory: [ResearchTurn]? = nil
    var allowsEditing = true
    @State private var expanded = false
    @State private var turnID: String?

    var body: some View {
        VStack(spacing: 0) {
            if model.currentNotePath != nil { PageFindBar(find: model.pageFind) }
            ReaderSurface(reader: self, text: bodyText, primary: true)
            if let history = questionHistory, !history.isEmpty {
                Divider()
                DisclosureGroup("追问记录（\(history.count)）", isExpanded: $expanded) {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            ForEach(history) { turn in
                                Button {
                                    turnID = turnID == turn.id ? nil : turn.id
                                } label: {
                                    Label(turn.question, systemImage: turnID == turn.id ? "chevron.down" : "chevron.right")
                                        .multilineTextAlignment(.leading).foregroundStyle(leaf)
                                }.buttonStyle(.plain)
                                if turnID == turn.id {
                                    Text([turn.date, turn.model].compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                                    ReaderSurface(reader: self, text: turn.answer, primary: false)
                                        .frame(minHeight: 210).id(turn.id)
                                }
                            }
                        }.padding(.vertical, 6)
                    }.frame(maxHeight: 310)
                }.padding(.horizontal, 22).padding(.vertical, 10)
            }
        }.onChange(of: path) { _, _ in expanded = false; turnID = nil; model.pageFind.close() }
        .onDisappear { if model.pageReader?.window == nil { model.pageFind.close() } }
    }
}

private struct ReaderSurface: NSViewRepresentable {
    let reader: Reader
    let text: String
    let primary: Bool
    func makeNSView(context: Context) -> NativeReaderView { NativeReaderView(model: reader.model) }
    func updateNSView(_ view: NativeReaderView, context: Context) {
        let m = reader.model
        let path = reader.path
        if primary && (reader.allowsEditing || m.currentNotePath == path) { m.noteReader = view }
        if primary && m.currentNotePath != nil { m.pageReader = view }
        view.present(path: path, body: text, editable: primary && reader.allowsEditing && m.canEditNote(path),
                     extract: primary && reader.extract, primary: primary)
    }
    static func dismantleNSView(_ view: NativeReaderView, coordinator: ()) { view.detach() }
}

/// TextKit and the persisted anchors share UTF-16 offsets, even during IME input.
@MainActor final class NativeReaderView: NSScrollView, NSTextViewDelegate, @preconcurrency NSTextStorageDelegate {
    let model: Workspace
    let text = NativeNoteText(frame: .zero)
    var storage: NSTextStorage { text.textStorage! }
    var source: NSMutableString { storage.mutableString }
    var documentRange: NSRange { NSRange(location: 0, length: storage.length) }
    let edits = UndoManager()
    var path = "", projectID = ""
    var editable = false, extract = false, primary = true
    var applying = false, changingBlock = false, trackingMouse = false
    var activeLine: NSRange?
    var editID: UUID?
    var pendingEdit: NSRange?
    private var pendingMediaLayout: (block: NativeNoteBlock, suffix: NSRange)?
    private var pendingStructural = false
    private var previousFlags: UInt32 = 0
    var blocks: [NativeNoteBlock] = []
    weak var focusedTable: NativeTableView?
    weak var imageReferenceBar: ImageReferenceBar?
    weak var resizingImage: MediaResizeDrag?
    weak var currentCaption: ImageCaptionView?
    var marks: [Mark] = []
    var passages: [(NSRange,Mark)] = []
    var previousFocus: Anchor?
    var previousFragment: String?
    var searchNavigation: UUID?
    var lastHit: SearchOccurrence?
    var searchRange: NSRange?
    var findRanges: [NSRange] = []
    var findIndex: Int?
    var persistentScroll = false
    private(set) var animationHoldUntil: TimeInterval = 0
    var scrollSave: Task<Void,Never>?
    var delayedLayout = false
    var needsBlockSizing = false
    var needsAllBlocks = false
    var deferredBlocks: Task<Void, Never>?
    var editingSource: Int?
    var lastWidth: CGFloat = 0
    var preferencesKey: String { "scroll." + projectID + "." + path }
    var composing: Bool { text.hasMarkedText() || focusedTable?.composing == true || currentCaption?.composing == true }
    var draft: InlineNoteDraft? {
        guard editable, let note = model.inlineNote, note.path == path, note.mode != .title,
              note.project.id == projectID else { return nil }
        return note
    }

    init(model: Workspace) {
        self.model = model
        super.init(frame: NSRect(x: 0, y: 0, width: 720, height: 540))
        drawsBackground = false
        hasVerticalScroller = true
        autohidesScrollers = true
        borderType = .noBorder
        text.owner = self
        text.textContainer?.replaceLayoutManager(NativeHighlightLayout())
        text.frame = NSRect(origin: .zero, size: contentSize)
        text.drawsBackground = false
        text.isRichText = true
        text.isEditable = false
        text.isSelectable = true
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = false
        text.minSize = .zero
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        text.autoresizingMask = [.width]
        text.textContainer?.widthTracksTextView = true
        text.textContainer?.lineFragmentPadding = 0
        text.textContainerInset = NSSize(width: 36, height: 24)
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.isAutomaticDashSubstitutionEnabled = false
        text.isAutomaticTextReplacementEnabled = false
        text.isAutomaticLinkDetectionEnabled = false
        text.isAutomaticDataDetectionEnabled = false
        text.isAutomaticSpellingCorrectionEnabled = false
        text.isContinuousSpellCheckingEnabled = false
        text.usesFindBar = true
        text.usesFontPanel = false
        text.allowsUndo = true
        text.insertionPointColor = .systemBlue
        text.linkTextAttributes = [.foregroundColor: NSColor(calibratedRed: 0.22, green: 0.35, blue: 0.53, alpha: 1),
                                   .underlineStyle: NSUnderlineStyle.single.rawValue]
        text.onPasteError = { [weak model] error in model?.error = error.localizedDescription }
        text.registerForDraggedTypes([.fileURL, .URL, .png, .tiff])
        documentView = text
        text.delegate = self
        storage.delegate = self
        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled),
            name: NSView.boundsDidChangeNotification, object: contentView)
    }
    required init?(coder: NSCoder) { fatalError() }
    func detach() {
        resizingImage?.image?.cancelResize()
        dismissImageReference()
        dismissExtraction()
        saveScroll()
        scrollSave?.cancel()
        deferredBlocks?.cancel()
        if model.noteReader === self { model.noteReader = nil }
        text.delegate = nil
        storage.delegate = nil
        edits.removeAllActions()
        NotificationCenter.default.removeObserver(self)
    }
    func saveScroll() {
        guard primary, persistentScroll, !path.isEmpty else { return }
        UserDefaults.standard.set(max(0, contentView.bounds.minY), forKey: preferencesKey)
    }
    func layoutResizingImage(_ block: NativeNoteBlock) {
        guard !applying, blocks.contains(where:{ $0 === block }) else { return }
        animationHoldUntil = ProcessInfo.processInfo.systemUptime + 0.15
        deferredBlocks?.cancel()
        deferredBlocks = nil
        if let drag = resizingImage, drag.leader === block {
            let height: CGFloat
            if let row = block.imageRow { height = measureImageRow(row,width:block.width) }
            else if let media = block.view as? NativeMediaView { height = media.height(for:block.width) }
            else { return }
            let offset = ceil(height) + block.referenceHeight - block.height
            if offset != drag.offset {
                drag.offset = offset
                text.setNeedsDisplay(documentVisibleRect)
            }
        } else {
            // Restore column frames even when the gesture was cancelled.
            storage.beginEditing()
            reserve(block,force:false)
            storage.endEditing()
            text.setNeedsDisplay(documentVisibleRect)
        }
        positionBlocks(visibleOnly:true)
    }
    @objc func scrolled() {
        animationHoldUntil = ProcessInfo.processInfo.systemUptime + 0.12
        if !applying, !trackingMouse { text.refreshLinkHover() }
        if !applying, deferredBlocks != nil || resizingImage != nil { scheduleBlockLayout(visibleOnly: true) }
        guard !applying, persistentScroll, primary else { return }
        scrollSave?.cancel()
        scrollSave = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { self?.saveScroll() }
        }
    }
    override func layout() {
        super.layout()
        let width = contentSize.width
        guard width > 50, abs(width - lastWidth) > 0.5 else { return }
        resizingImage?.image?.cancelResize()
        lastWidth = width
        text.textContainerInset = NSSize(width: max(min(width * 0.08, 36), (width - 748) / 2), height: 24)
        if !blocks.isEmpty { scheduleBlockLayout(resize: true) }
    }

    func present(path: String, body: String, editable: Bool, extract: Bool = false, primary: Bool = true) {
        if !editable { resizingImage?.image?.cancelResize() }
        let changedFile = self.path != path || projectID != (model.project?.id ?? "") || self.primary != primary
        if changedFile {
            dismissImageReference()
            saveScroll()
            persistentScroll = false
            scrollSave?.cancel()
            deferredBlocks?.cancel()
            deferredBlocks = nil
            self.path = path
            projectID = model.project?.id ?? ""
            self.primary = primary
            previousFocus = nil
            previousFragment = nil
            searchNavigation = nil
            lastHit = nil
            searchRange = nil
            findRanges = []
            findIndex = nil
            editID = nil
            blocks.forEach { $0.view.removeFromSuperview() }
            blocks = []
            passages = []
            focusedTable = nil
            activeLine = nil
            editingSource = nil
            dismissExtraction()
        }
        if self.editable != editable { dismissImageReference() }
        self.extract = extract
        self.editable = editable
        let note = draft
        let newSession = editID != note?.id
        let value = note?.text ?? body
        // Do not echo SwiftUI state into the active input method.
        let replacing = changedFile || ((newSession || note == nil) && !source.isEqual(to: value))
        let oldMarks = marks
        marks = primary ? model.snapshot.entries.flatMap { item in
            item.anchors.filter { $0.report == path }.map {
                Mark(id: item.id, kind: item.kind.rawValue, title: item.title, anchor: $0)
            }
        } : []
        applying = true
        defer { applying = false }
        editID = note?.id
        if text.isEditable != editable { text.isEditable = editable }
        text.noteURL = editable ? try? model.documentURL(path) : nil
        if replacing {
            resizingImage?.image?.cancelResize()
            text.clearLinkHover()
            dismissImageReference()
            edits.removeAllActions()
            activeLine = nil
            storage.setAttributedString(NSAttributedString(string: value))
            pendingEdit = nil
            pendingMediaLayout = nil
            pendingStructural = false
            previousFlags = 0
            styleDocument()
            text.setSelectedRange(NSRange(location: min(storage.length, note?.caret ?? 0), length: 0))
        } else if newSession && note == nil {
            focusedTable = nil
            setActiveLine(nil)
            if editingSource != nil { editingSource = nil; styleDocument() }
        }
        for block in blocks {
            (block.view as? NativeTableView)?.isEditable = editable
            (block.view as? NativeMediaView)?.isEditable = editable
        }
        if replacing || newSession || oldMarks != marks || previousFocus != model.focus {
            refreshPassages()
        }
        let landing = primary ? model.searchLanding.flatMap { $0.path == path ? $0 : nil } : nil
        let navigate = changedFile || (primary && (lastHit != landing || searchNavigation != model.searchNavigation ||
            previousFocus != model.focus || previousFragment != model.headingFragment))
        lastHit = landing
        searchNavigation = model.searchNavigation
        previousFocus = model.focus
        previousFragment = model.headingFragment
        if navigate || replacing {
            showSearch(landing)
            if replacing && !changedFile && primary {
                // Publishing during a SwiftUI update is not allowed.
                DispatchQueue.main.async { [weak self] in if let self { self.model.pageFind.contentsChanged(in: self) } }
            }
            let target = destination()
            let y = changedFile && primary ? UserDefaults.standard.double(forKey: preferencesKey) : contentView.bounds.minY
            let expectedPath = path
            DispatchQueue.main.async { [weak self] in
                guard let self, self.path == expectedPath else { return }
                self.layoutSubtreeIfNeeded()
                self.positionBlocks()
                if let target, NSMaxRange(target) <= self.storage.length {
                    self.text.scrollRangeToVisible(target)
                } else if changedFile {
                    self.contentView.scroll(to: NSPoint(x: 0, y: min(y, max(0, self.text.bounds.height - self.contentSize.height))))
                    self.reflectScrolledClipView(self.contentView)
                }
                self.persistentScroll = true
            }
        }
        if newSession, let note, note.mode == .rich || note.mode == .document {
            let id = note.id
            DispatchQueue.main.async { [weak self] in
                guard let self, self.draft?.id == id else { return }
                self.focusText(at: note.caret)
            }
        }
    }

    func ensureDraft(_ mode: InlineNoteDraft.Mode = .paragraph) -> Bool {
        guard editable, projectID == model.project?.id, !applying else { return false }
        if let note = draft, note.id == editID { return true }
        guard model.canEditNote(path) else { return false }
        let previous = draft
        if previous == nil {
            let caret = min(text.selectedRange().location, storage.length)
            model.beginInlineNote(path, offset: caret, mode: mode)
        }
        guard let note = draft else { return false }
        guard source.isEqual(to: note.text) else {
            if previous == nil, model.inlineNote === note { model.inlineNote = nil }
            model.refresh()
            model.notice = "正文已更新，请在新版上继续编辑。"
            return false
        }
        editID = note.id
        return true
    }
    func focusText(at offset: Int) {
        let offset = max(0, min(offset, storage.length))
        focusedTable = nil
        window?.makeFirstResponder(text)
        text.setSelectedRange(NSRange(location: offset, length: 0))
        if let draft { draft.caret = offset; setActiveLine(line(at: offset)) }
        text.scrollRangeToVisible(text.selectedRange())
    }
    func line(at offset: Int) -> NSRange {
        source.paragraphRange(for: NSRange(location: min(max(0, offset), storage.length), length: 0))
    }
    func setActiveLine(_ next: NSRange?) {
        guard !text.hasMarkedText(), next != activeLine else { return }
        text.clearLinkHover()
        let old = activeLine
        activeLine = next
        for range in [old, next].compactMap({ $0 }) where storage.length > 0 && range.location <= storage.length {
            // The insertion point after a final newline has no storage of its own.
            let row = line(at: min(range.location, storage.length - 1))
            if range.location == storage.length && !source.substring(with: row).clean.isEmpty { continue }
            if blocks.contains(where: { NSIntersectionRange($0.range, row).length > 0 }) { continue }
            let scope = NativeMarkdown.emphasisScope(storage, row)
            if scope != row, blocks.contains(where: { NSIntersectionRange($0.range, scope).length > 0 }) {
                styleDocument()
                return
            }
            restyle(scope)
        }
        if !blocks.isEmpty { scheduleBlockLayout(visibleOnly: true) }
    }
    func restyle(_ range: NSRange) {
        guard range.length > 0, NSMaxRange(range) <= storage.length else { return }
        storage.beginEditing()
        let flags = NativeMarkdown.style(storage, range: range, active: activeLine, path: path)
        if flags & NC_MD_MATH != 0 { NativeInlineMath.style(storage, range: range, active: activeLine) }
        storage.endEditing()
    }
    func styleDocument() {
        storage.beginEditing()
        let flags = NativeMarkdown.style(storage, range: documentRange, active: activeLine, path: path)
        if flags & NC_MD_MATH != 0 { NativeInlineMath.style(storage, range: documentRange, active: activeLine) }
        if !blocks.isEmpty || flags & NC_MD_BLOCK != 0 { rebuildBlocks() }
        storage.endEditing()
        scheduleBlockLayout()
    }
    func undoManager(for view: NSTextView) -> UndoManager? { edits }
    func undoEdit(redo: Bool) {
        guard ensureDraft() else { return }
        if let field = window?.firstResponder as? NSTextView, field !== text, field.isFieldEditor,
           let manager = field.undoManager, manager !== edits, redo ? manager.canRedo : manager.canUndo {
            if redo { manager.redo() } else { manager.undo() }
            return
        }
        text.breakUndoCoalescing()
        if redo { edits.redo() } else { edits.undo() }
        // NSTextView selects the restored Markdown. A hidden row selection
        // would cover the captions and replace the whole row on the next key.
        let restored = text.selectedRange()
        if restored.length > 0, let block = blocks.first(where: {
            $0.imageRow != nil && NSLocationInRange(restored.location,$0.range)
        }), NSMaxRange(restored) <= NSMaxRange(displayRange(of:block)) {
            text.setSelectedRange(NSRange(location:NSMaxRange(displayRange(of:block)),length:0))
        }
    }
    func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?) -> Bool {
        guard let replacementString, ensureDraft() else { return false }
        text.clearLinkHover()
        if !changingBlock && !edits.isUndoing && !edits.isRedoing {
            let start = affectedCharRange.location, end = NSMaxRange(affectedCharRange)
            func boundary(_ index: Int) -> Bool {
                index < 0 || index >= source.length || [10,13,0x2028,0x2029].contains(source.character(at:index))
            }
            for block in blocks {
                let intersection = NSIntersectionRange(affectedCharRange, block.range)
                if intersection.length > 0 && intersection != block.range { return false }
                if affectedCharRange.length == 0, start > block.range.location, start < NSMaxRange(block.range) {
                    return false
                }
                // Deleting a line break outside the source can still join
                // "</svg>" to the following paragraph and expose the entire XML.
                if end == block.range.location,
                   !(replacementString.last?.isNewline ?? boundary(start-1)) { return false }
                if start == NSMaxRange(block.range),
                   !(replacementString.first?.isNewline ?? boundary(end)) { return false }
            }
        }
        return true
    }
    func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions,
                     range editedRange: NSRange, changeInLength delta: Int) {
        guard !applying, editedMask.contains(.editedCharacters), let note = draft, editID == note.id else { return }
        animationHoldUntil = ProcessInfo.processInfo.systemUptime + 0.15
        let oldLength = editedRange.length - delta
        let replacement = source.substring(with: editedRange)
        let previous = NSRange(location: editedRange.location, length: max(0, oldLength))
        // Undo and IME commits can bypass shouldChangeText. Read the original
        // paragraphs before mutating the draft so removed markers count too.
        if !changingBlock, !pendingStructural, NSMaxRange(previous) <= note.editingSource.length {
            let oldRows = NativeMarkdown.paragraphs(note.editingSource, touching: previous)
            previousFlags |= NativeMarkdown.flags(note.editingSource, in: oldRows)
        }
        if !note.replaceText(start: editedRange.location, length: oldLength, with: replacement) {
            note.text = textStorage.string
            pendingStructural = true
        }
        // Marked text can send several replacements before one finishChange.
        if let pending = pendingEdit {
            let start = min(pending.location, editedRange.location)
            let end = max(NSMaxRange(editedRange), NSMaxRange(pending) + delta)
            pendingEdit = NSRange(location: start, length: end-start)
        } else { pendingEdit = editedRange }
        pendingMediaLayout = nil
        pendingStructural = pendingStructural || changingBlock
        for block in blocks {
            if previous.length > 0, previous.location <= block.range.location,
               NSMaxRange(previous) >= NSMaxRange(block.range),
               let media = block.view as? NativeMediaView, let file = NoteImageFile(media, in:note) {
                note.removedImages[file.url] = file
            }
            // TextKit can include trailing whitespace and the paragraph break
            // in a redo notification. Only the suffix length changes by delta.
            if (changingBlock || edits.isUndoing || edits.isRedoing),
               let media = block.view as? NativeMediaView,
               previous.location == media.layoutRange.location, previous.length >= media.layoutRange.length,
               NSMaxRange(previous) <= NSMaxRange(block.range) + 1, media.layoutRange.length + delta >= 0 {
                pendingMediaLayout = (block, NSRange(location:previous.location,length:media.layoutRange.length+delta))
                pendingStructural = true
            }
            // A newline inserted between adjacent image columns changes the
            // row grouping even though no image source was edited.
            if previous.location == NSMaxRange(block.range) || NSMaxRange(previous) == block.range.location {
                pendingStructural = true
            }
            if NSMaxRange(previous) <= block.range.location {
                block.range.location += delta
            } else if previous.location < NSMaxRange(block.range) {
                pendingStructural = true
            }
            (block.view as? NativeMediaView)?.sourceRange = block.range
        }
        shiftPassages(previous, by: delta)
        if text.hasMarkedText() { note.autosave?.cancel() }
    }
    func textDidChange(_ notification: Notification) {
        guard !applying, let note = draft, note.id == editID else { return }
        dismissImageReference()
        note.caret = min(storage.length, text.selectedRange().location)
        if text.hasMarkedText() { note.autosave?.cancel(); return }
        model.scheduleNoteSave(note)
        finishChange()
        model.pageFind.contentsChanged(in: self)
    }
    func finishChange() {
        guard let changed = pendingEdit, !applying else { return }
        pendingEdit = nil
        var flags = previousFlags
        previousFlags = 0
        // Resizing replaces only the Markdown suffix. Keep the mounted image
        // and its animation, including when undo removes the very first suffix.
        let mediaBlock = pendingMediaLayout
        pendingMediaLayout = nil
        if let (block, layout) = mediaBlock, let media = block.view as? NativeMediaView,
           NSMaxRange(layout) <= storage.length {
            let suffix = source.substring(with:layout)
            let raw = media.source.replacingSuffix(suffix)
            let parsed = NativeMediaSource(raw)
            let range = NSRange(location:block.range.location,length:raw.utf16.count)
            if parsed.suffix == suffix, parsed.content == media.source.content,
               parsed.metadata.row == media.source.metadata.row,
               NSMaxRange(range) <= storage.length, source.substring(with:range).utf8.elementsEqual(raw.utf8),
               NSMaxRange(range) == storage.length || source.character(at:NSMaxRange(range)) == 10 {
                applying = true
                defer { applying = false }
                pendingStructural = false
                block.raw = raw
                block.range = range
                media.applyLayout(raw, parsed:parsed)
                storage.beginEditing()
                reserve(block.imageRow.map { blocks[$0.lowerBound] } ?? block, force:true)
                storage.endEditing()
                scheduleBlockLayout(visibleOnly:true)
                return
            }
        }
        if changingBlock, let block = blocks.first(where: { $0.kind == .table && $0.range.location == changed.location }),
           let table = block.view as? NativeTableView, changed.length > 0,
           NSMaxRange(changed) <= storage.length, source.substring(with:changed) == table.markdown {
            // Let the cell editor keep its selection, composition and column widths.
            // Replacing a table must not parse every paragraph or re-decode images.
            applying = true
            defer { applying = false }
            pendingStructural = false
            activeLine = nil
            block.range = changed
            block.raw = table.markdown
            storage.beginEditing()
            restyle(source.paragraphRange(for:changed))
            reserve(block, force:true)
            storage.endEditing()
            if !marks.isEmpty { refreshPassages() }
            scheduleBlockLayout(visibleOnly: true)
            return
        }
        var range = NativeMarkdown.paragraphs(source, touching: changed)
        if !pendingStructural { flags |= NativeMarkdown.flags(source, in: range) }
        var full = pendingStructural || flags & (NC_MD_BLOCK | NC_MD_REFERENCE) != 0
        if !full {
            range = NativeMarkdown.emphasisScope(storage, range)
            full = blocks.contains { NSIntersectionRange($0.range, range).length > 0 }
        }
        pendingStructural = false
        applying = true
        defer { applying = false }
        activeLine = changingBlock ? nil : line(at: text.selectedRange().location)
        if !full {
            restyle(range)
            // A new opening token can reach past the old closing paragraph.
            full = NativeMarkdown.newlyContinues(storage, past: range)
        }
        if full {
            styleDocument()
            refreshPassages()
        } else if !blocks.isEmpty { scheduleBlockLayout(visibleOnly: true) }
        if let searchRange, NSMaxRange(searchRange) > storage.length { self.searchRange = nil }
    }
    func textView(_ textView: NSTextView, willChangeSelectionFromCharacterRange old: NSRange,
                  toCharacterRange next: NSRange) -> NSRange {
        guard !applying, !changingBlock, pendingEdit == nil, !text.hasMarkedText(),
              next.location != NSNotFound, next.length > 0 else { return next }
        var selection = next
        for b in blocks where b.kind == .media && NSIntersectionRange(selection, b.range).length > 0 {
            selection = NSUnionRange(selection, b.range)
        }
        return selection
    }
    func textViewDidChangeSelection(_ notification: Notification) {
        guard !applying, !trackingMouse, !changingBlock, !text.hasMarkedText(),
              let note = draft, note.id == editID, pendingEdit == nil else { return }
        let selection = text.selectedRange()
        note.caret = min(selection.location, storage.length)
        setActiveLine(selection.length == 0 ? line(at: note.caret) : nil)
    }
    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        guard let href = (link as? URL)?.absoluteString ?? link as? String else { return false }
        follow(href)
        return true
    }
    func textDidEndEditing(_ notification: Notification) {
        guard !applying, !changingBlock, draft?.mode == .paragraph else { return }
        let id = editID
        DispatchQueue.main.async { [weak self] in
            guard let self, let id, self.draft?.id == id, self.model.dialog == nil else { return }
            if let next = self.window?.firstResponder as? NSView, next.isDescendant(of: self) { return }
            self.setActiveLine(nil)
            _ = self.model.finishInlineNote()
        }
    }
}
extension Workspace {
    func follow(_ href: String, from path: String) {
        guard let project, let root else { return }
        attempt {
            let parts = href.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
            let target = parts.first.map(String.init) ?? ""
            let fragment = parts.count == 2 ? String(parts[1]).removingPercentEncoding : nil
            if target.isEmpty {
                if let fragment { go(place, fragment: fragment) }
                return
            }
            if target == "feynman://atlas" { home(); return }
            if target.hasPrefix("feynman://research?") { try followEvidence(href); return }
            if target.hasPrefix("feynman:") {
                let id = String(target.dropFirst(8))
                if snapshot.resolve(id) == nil { refresh() }
                guard let e = snapshot.resolve(id) else { throw Failure("关联条目已删除或尚未同步。") }
                go(.entry(e.id), fragment: fragment); return
            }
            let isWeb = MaterialLinks.isWeb(href)
            let isLocalReader = !path.hasPrefix("library:") && !path.hasPrefix("lakehouse:")
            let scoped = ["project:", "library:", "lakehouse:"].contains(where: target.hasPrefix)
            // Markdown renderers percent-encode destinations. Resolve them once, including literal % and # in filenames.
            var asset = target
            if scoped, let decoded = target.removingPercentEncoding, decoded != target,
               let url = try? assetURL(decoded), fm.fileExists(atPath: url.path) { asset = decoded }
            if let key = MaterialLinks.key(isWeb ? href : asset, from: path),
               (isLocalReader || isWeb || scoped), snapshot.entry(at: path)?.kind != .references {
                if !isWeb, let url = try? assetURL(key), Self.isMarkdown(url), fm.fileExists(atPath: url.path) {
                    let location = try documentKey(for: url)
                    if let entry = snapshot.entry(at: location) { go(.entry(entry.id), fragment: fragment) }
                    else { try openAsset(url, fragment: fragment) }
                    return
                }
                if !isWeb, let url = try? assetURL(key), Self.isWebDocument(url), fm.fileExists(atPath:url.path) {
                    try openAsset(url, fragment:fragment)
                    return
                }
                if let ref = snapshot.reference(for: key, from: path) { go(.entry(ref.id), fragment: fragment); return }
                if snapshot.unlistedMaterials.contains(key) { go(.entry(try registerMaterial(key).id), fragment: fragment); return }
            }
            if isWeb, let url = URL(string: href) { NSWorkspace.shared.open(url); return }
            if scoped {
                try openAsset(assetURL(asset), fragment: fragment); return
            }
            let part = String(target.prefix { $0 != "?" }).removingPercentEncoding ?? target
            guard !part.isEmpty else { return }
            let directory = try documentURL(path).deletingLastPathComponent()
            let file: URL
            if let url = URL(string: target), url.isFileURL { file = url }
            else if part.hasPrefix("/") { file = URL(fileURLWithPath: part) }
            else { file = directory.appendingPathComponent(part) }
            var resolved = file.standardizedFileURL.resolvingSymlinksInPath()
            if !fm.fileExists(atPath: resolved.path), isLocalReader {
                // Imported siblings have UUID-prefixed filenames. Match the original name only when unique.
                if path.hasPrefix("references/files/"), directory.path == resolved.deletingLastPathComponent().path {
                    let matches = try Files.list(directory).filter { candidate in
                        let name = candidate.lastPathComponent
                        return UUID(uuidString: String(name.prefix(36))) != nil && name.dropFirst(36).first == "-" &&
                               String(name.dropFirst(37)) == resolved.lastPathComponent
                    }
                    if matches.count > 1 { throw Failure("项目中有多个同名附件，请在参考资料中选择。") }
                    if let match = matches.first { resolved = match }
                }
                if !fm.fileExists(atPath: resolved.path), let old = project.info.legacyDirectory {
                    let oldBase = try Files.child(root, old)
                    let oldFile = try Files.child(oldBase, path).deletingLastPathComponent().appendingPathComponent(part).standardizedFileURL.resolvingSymlinksInPath()
                    if fm.fileExists(atPath: oldFile.path) { resolved = oldFile }
                }
            }
            let key = try documentKey(for: resolved)
            if key.hasPrefix("lakehouse:"), !path.hasPrefix("lakehouse:") { throw Failure("链接超出当前工作目录。") }
            if snapshot.deletedPaths.contains(key) { return }
            if let entry = snapshot.entry(at: key) { go(.entry(entry.id), fragment: fragment); return }
            if valid(.doc(key)) { go(.doc(key), fragment: fragment); return }
            try openAsset(resolved, fragment: fragment)
        }
    }
}
