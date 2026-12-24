import AppKit
import CryptoKit

/// The text store always contains the original source. Block subviews cover
/// reserved line fragments, so no attachment placeholder can leak into a file.
@MainActor final class NativeNoteBlock {
    enum Kind { case table, media, diagram }
    var range: NSRange
    var raw: String
    let kind: Kind
    var view: NSView!
    var height: CGFloat = 0
    var referenceHeight: CGFloat = 0
    var width: CGFloat = 0
    // Each image keeps its own source range. Only the first paragraph in
    // a row reserves height, including any wrapped lines of columns.
    var imageRow: Range<Int>?
    var columnFrame = NSRect.zero
    init(_ range: NSRange, _ raw: String, _ kind: Kind) {
        self.range = range
        self.raw = raw
        self.kind = kind
    }
    static let records = try! NSRegularExpression(pattern:
        #"(?mi)^[ \t]{0,3}(?:(`{3,}|~{3,})([^\n]*)\n[\s\S]*?^[ \t]*(?=(?:`+|~+)[ \t]*$)\1[`~]*[ \t]*$|(<video\b[\s\S]*?</video>|<img\b[^\n]*?>|!\[[^\n]*?\]\([^\n]*\))\#(NativeMediaSource.blockSuffixPattern)[ \t]*$|(\$\$[\s\S]*?\$\$)[ \t]*$|([^\n|]*\|[^\n]*\n[ \t]*\|?[ \t]*:?-+:?[ \t]*(?:\|[ \t]*:?-+:?[ \t]*)*\|?[ \t]*(?:\n[^\n|]*\|[^\n]*)*)$|((?-i:<svg)(?=[\s/>]))|(<!--[\s\S]*?-->))"#)
}

extension NativeReaderView {
    func rebuildBlocks() {
        let old = blocks
        var pending = old
        blocks = []
        let value = storage.string
        let ns = value as NSString
        var coveredUntil = 0
        for match in NativeNoteBlock.records.matches(in: value, range: documentRange) {
            guard match.range.location >= coveredUntil, match.range(at: 7).location == NSNotFound else { continue }
            let svg = match.range(at: 6).location != NSNotFound
            var range = match.range
            if svg {
                guard let figure = NativeSVGBlock.range(in: value, storage: storage, prefix: range) else { continue }
                range = figure
                coveredUntil = NSMaxRange(figure)
            }
            let kind: NativeNoteBlock.Kind
            let raw = ns.substring(with: range)
            if match.range(at: 1).location != NSNotFound {
                guard ns.substring(with: match.range(at: 2)).clean.lowercased() == "mermaid" else { continue }
                kind = .diagram
            } else if svg || match.range(at: 3).location != NSNotFound {
                kind = .media
            } else if match.range(at: 4).location != NSNotFound {
                kind = .diagram
            } else {
                guard NativeTableModel(raw) != nil else { continue }
                kind = .table
            }
            if kind == .diagram, let offset = editingSource, NSLocationInRange(offset,range) { continue }
            let block: NativeNoteBlock
            if let i = pending.firstIndex(where: { $0.kind == kind && $0.range.location == range.location &&
                ($0.raw == raw || kind == .table) }) {
                block = pending.remove(at:i)
                block.range = range
                if block.raw != raw {
                    block.raw = raw
                    if let table = block.view as? NativeTableView, table.markdown != raw { table.update(markdown: raw) }
                }
            } else if kind == .media, !pending.isEmpty,
                      let reused = reuseImage(raw, range:range, pending:&pending) {
                block = reused
            } else {
                block = NativeNoteBlock(range,raw,kind)
                mount(block)
            }
            block.imageRow = nil
            blocks.append(block)
        }
        groupImageRows()
        for block in blocks { reserve(block, force:true) }
        // A move is one replacement, sometimes spanning other paragraphs.
        // Retained assets never need a library-wide orphan check.
        if let note = draft, !note.removedImages.isEmpty {
            for block in blocks {
                if let url = (block.view as? NativeMediaView)?.sourceURL {
                    note.removedImages.removeValue(forKey:url)
                }
            }
        }
        for b in pending {
            if imageReferenceBar?.media === b.view { dismissImageReference() }
            if b.view === focusedTable { focusedTable = nil }
            b.view.removeFromSuperview()
        }
    }

    private func reuseImage(_ raw: String, range: NSRange, pending: inout [NativeNoteBlock]) -> NativeNoteBlock? {
        let parsed = NativeMediaSource(raw)
        guard !parsed.isVideo, let index = pending.firstIndex(where: {
            ($0.view as? NativeMediaView)?.source.content.utf8.elementsEqual(parsed.content.utf8) == true
        }) else { return nil }
        let block = pending.remove(at:index)
        block.range = range
        if block.raw != raw {
            block.raw = raw
            (block.view as? NativeMediaView)?.applyLayout(raw, parsed:parsed)
        }
        return block
    }

    private func mount(_ block: NativeNoteBlock) {
        let height: () -> Void = { [weak self] in self?.scheduleBlockLayout(resize: true) }
        let change: (String) -> Void = { [weak self, weak block] value in
            guard let self, let block, !self.applying, self.blocks.contains(where: { $0 === block }),
                  NSMaxRange(block.range) <= self.storage.length,
                  self.source.substring(with: block.range) == block.raw, self.ensureDraft() else { return }
            if value.isEmpty, block.imageRow != nil, let media = block.view as? NativeMediaView {
                self.removeImageColumn(media)
                return
            }
            self.changingBlock = true
            defer { self.changingBlock = false }
            if let media = block.view as? NativeMediaView, !value.isEmpty, !media.source.isVideo {
                let next = NativeMediaSource(value)
                if media.source.replacingSuffix(next.suffix).utf8.elementsEqual(value.utf8) {
                    guard next.suffix != media.source.suffix else { return }
                    self.setActiveLine(nil)
                    self.replace(media.layoutRange, with: next.suffix)
                    return
                }
            }
            let r = value.isEmpty ? MarkdownSpacing.removal(of: block.range, in: self.source) : block.range
            self.replace(r, with: value)
            if value.isEmpty { self.focusText(at: r.location) }
        }
        let edit: () -> Void = { [weak self, weak block] in
            guard let self, let block, self.editable, !self.composing,
                  self.blocks.contains(where: { $0 === block }) else { return }
            self.editSource(of: block, commit: change)
        }
        switch block.kind {
        case .media:
            let media = NativeMediaView(raw: block.raw, model: model, path: path)
            media.isEditable = editable
            media.onEditSource = edit
            media.onChange = change
            media.onHeightChange = height
            block.view = media
        case .diagram:
            let diagram = NativeDiagramView(raw: block.raw)
            diagram.onEditSource = edit
            block.view = diagram
        case .table:
            let table = NativeTableView(markdown: block.raw, onChange: change, onExit: { [weak self, weak block] direction in
                guard let self, let block else { return }
                self.exit(block, direction: direction)
            })
            table.isEditable = editable
            // Keep layout preferences local. Body edits and paragraphs added
            // above the table must not change its identity.
            table.widthPreferenceKey = { [weak self, weak table] in
                guard let self, let table, self.primary, !self.path.isEmpty else { return nil }
                let header = table.headerSource
                let ordinal = self.blocks.prefix { $0.view !== table }.filter {
                    ($0.view as? NativeTableView)?.headerSource == header
                }.count
                let identity = [self.projectID,self.path,header,String(ordinal)].joined(separator:"\u{1f}")
                return "tableWidths." + Data(SHA256.hash(data:Data(identity.utf8))).base64EncodedString()
            }
            table.restoreWidths()
            table.canEdit = { [weak self, weak block] in
                guard let self, let block, !self.text.hasMarkedText(),
                      self.blocks.contains(where: { $0 === block }),
                      NSMaxRange(block.range) <= self.storage.length,
                      self.source.substring(with: block.range) == block.raw else { return false }
                return self.ensureDraft()
            }
            table.onFocus = { [weak self, weak table] in
                guard let self, let table, self.ensureDraft() else { return }
                self.focusedTable = table
                self.setActiveLine(nil)
            }
            table.pastedMarkdown = { [weak self] board in
                guard let self, self.ensureDraft(), let url = self.draft?.url else { return nil }
                do { return try NotePaste.markdown(from: board, beside: url) }
                catch { self.model.error = error.localizedDescription; return nil }
            }
            table.onLink = { [weak self] href in self?.follow(href) }
            table.onHeightChange = height
            block.view = table
        }
        text.addSubview(block.view)
    }

    // Source editing is explicit and never makes XML the editor selection.
    private func editSource(of block: NativeNoteBlock, commit: @escaping (String) -> Void) {
        guard let window, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = "编辑源码"
        alert.addButton(withTitle: "应用")
        alert.addButton(withTitle: "取消")
        let scroll = NSTextView.scrollableTextView()
        scroll.frame = NSRect(x: 0, y: 0, width: 540, height: 310)
        scroll.borderType = .bezelBorder
        guard let input = scroll.documentView as? NSTextView else { return }
        input.isRichText = false
        input.isAutomaticQuoteSubstitutionEnabled = false
        input.isAutomaticDashSubstitutionEnabled = false
        input.isAutomaticTextReplacementEnabled = false
        input.isAutomaticSpellingCorrectionEnabled = false
        input.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        input.allowsUndo = true
        input.textContainerInset = NSSize(width: 8, height: 8)
        input.string = block.raw
        input.setSelectedRange(NSRange(location: 0, length: 0))
        alert.accessoryView = scroll
        alert.window.initialFirstResponder = input
        alert.beginSheetModal(for: window) { [weak self, weak block] response in
            guard response == .alertFirstButtonReturn, let self, let block,
                  self.blocks.contains(where: { $0 === block }),
                  input.string != block.raw else { return }
            let value = input.string.trimmingCharacters(in:.newlines)
            guard !value.clean.isEmpty else { self.model.notice = "源码为空，已保留原图。"; return }
            if (block.view as? NativeMediaView)?.source.inlineSVG == true {
                let data = NSAttributedString(string:value)
                let prefix = (value as NSString).range(of: #"^ {0,3}<svg(?=[\s/>])"#, options:.regularExpression)
                guard prefix.location == 0,
                      NativeSVGBlock.range(in:value,storage:data,prefix:prefix)?.length == data.length else {
                    self.model.notice = "SVG 结构不完整，已保留原图。"
                    return
                }
            }
            commit(value)
        }
    }

    func exit(_ block: NativeNoteBlock, direction: Int) {
        guard blocks.contains(where: { $0 === block }) else { return }
        focusedTable = nil
        if direction == 0 {
            window?.makeFirstResponder(text)
            _ = model.finishInlineNote()
            return
        }
        let before = block.range.location
        let after = NSMaxRange(block.range)
        if direction > 0 {
            let next = NSMaxRange(line(at: after-1))
            if next == after || (next < storage.length && !source.substring(with: line(at: next)).clean.isEmpty) {
                // Only create a line if the table has no writable row below it.
                replace(NSRange(location: after, length: 0), with: "\n")
                focusText(at: after+1)
            } else { focusText(at: next) }
        } else if before > 0 { focusText(at: before-1) }
        else {
            replace(NSRange(location: 0, length: 0), with: "\n")
            focusText(at: 0)
        }
    }

    func displayRange(of block: NativeNoteBlock) -> NSRange {
        guard let row = block.imageRow else { return block.range }
        return NSUnionRange(blocks[row.lowerBound].range,blocks[row.upperBound-1].range)
    }

    private func blockWidth(_ block: NativeNoteBlock) -> CGFloat {
        let available = max(80, contentSize.width)
        let limit: CGFloat = block.kind == .table || block.imageRow != nil ? 1120 : 800
        return max(60,min(available - min(48, available * 0.12),limit))
    }

    func reserve(_ block: NativeNoteBlock, force: Bool) {
        guard NSMaxRange(block.range) <= storage.length, block.range.length > 0 else { return }
        let columns = block.imageRow
        if let columns, blocks[columns.lowerBound] !== block { return }
        if !force, let drag = resizingImage, drag.leader === block, drag.size != nil {
            return // never write a transient size into the paragraph style
        }
        let width = blockWidth(block)
        let height: CGFloat
        if let columns { height = measureImageRow(columns, width:width) }
        else if let grid = block.view as? NativeTableView { height = grid.height(for:width) }
        else if let image = block.view as? NativeMediaView {
            image.sourceRange = block.range
            image.column = nil
            height = image.height(for:width)
        } else if let diagram = block.view as? NativeDiagramView { height = diagram.height(for:width) }
        else { return }
        block.width = width
        // The reference is a real row in the image's line fragment. Changing
        // its height does not insert text or change any Markdown offsets.
        let row: CGFloat
        if let bar = imageReferenceBar, ownsReferenceBar(block) { row = bar.rowHeight }
        else { row = 0 }
        let total = max(1,ceil(height)) + row
        guard force || block.height != total || block.referenceHeight != row else { return }
        block.height = total
        block.referenceHeight = row
        let first = line(at: block.range.location)
        let span = displayRange(of:block)
        var scope = span
        let end = NSMaxRange(scope)
        if end < storage.length, source.character(at:end) == 13 { scope.length += 1 }
        if NSMaxRange(scope) < storage.length, source.character(at:NSMaxRange(scope)) == 10 { scope.length += 1 }
        let small = NSMutableParagraphStyle()
        // TextKit treats a zero maximum as unlimited. Bound the combined height
        // of all hidden paragraphs to 0.1 pt without rescanning large blocks.
        let hiddenLineHeight = 0.1 / CGFloat(scope.length)
        small.minimumLineHeight = hiddenLineHeight
        small.maximumLineHeight = hiddenLineHeight
        small.lineBreakMode = .byClipping
        let spacing = small.mutableCopy() as! NSMutableParagraphStyle
        spacing.minimumLineHeight = block.height + 8
        spacing.maximumLineHeight = block.height + 8
        storage.addAttributes([.paragraphStyle: small, .font: NSFont.systemFont(ofSize: 0.01),
                               .foregroundColor: NSColor.clear], range: scope)
        if block.kind == .media {
            storage.addAttribute(NativeMarkdown.mediaKey,value:true,range:span)
        }
        for k in [NSAttributedString.Key.backgroundColor, .link, .underlineStyle, .strikethroughStyle, .kern, NativeInlineMath.formulaKey] {
            storage.removeAttribute(k, range:scope)
        }
        storage.addAttribute(.paragraphStyle,value:spacing,range:NSIntersectionRange(first,scope))
    }

    func scheduleBlockLayout(resize: Bool = false, visibleOnly: Bool = false) {
        needsBlockSizing = needsBlockSizing || resize
        needsAllBlocks = needsAllBlocks || resize || !visibleOnly
        if delayedLayout { return }
        delayedLayout = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.delayedLayout = false
            let all = self.needsAllBlocks
            self.needsAllBlocks = false
            self.deferredBlocks?.cancel()
            self.deferredBlocks = nil
            if self.needsBlockSizing {
                self.needsBlockSizing = false
                self.storage.beginEditing()
                for block in self.blocks { self.reserve(block, force:false) }
                self.storage.endEditing()
            }
            guard !self.blocks.isEmpty else { return }
            self.positionBlocks(visibleOnly: !all)
            if !all && self.resizingImage == nil {
                self.deferredBlocks = Task { [weak self] in
                    do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
                    self?.deferredBlocks = nil
                    self?.positionBlocks()
                }
            }
        }
    }
    func positionBlocks(visibleOnly: Bool = false) {
        guard !blocks.isEmpty, let layout = text.layoutManager else { return }
        // During a multi-paragraph edit TextKit can briefly show the vertical
        // scroller before the hidden source lines receive their final heights.
        // Use the settled viewport for the splitter and the rest of the row.
        if !visibleOnly, blocks.contains(where: { $0.imageRow != nil && $0.height > 0 && $0.width != blockWidth($0) }) {
            storage.beginEditing()
            for block in blocks where block.imageRow != nil { reserve(block,force:false) }
            storage.endEditing()
        }
        let origin = text.textContainerOrigin
        // Asking TextKit for the last figure forces layout through the end of
        // the note. While typing, cover both newly visible and outgoing blocks.
        let viewport = contentView.documentVisibleRect.insetBy(dx: 0, dy: -160)
        let drag = resizingImage
        let shift = drag?.offset ?? 0
        var visible: NSRange?
        if visibleOnly, let container = text.textContainer {
            let covered = shift < 0 ? viewport.union(viewport.offsetBy(dx:0,dy:-shift)) : viewport
            let rect = covered.offsetBy(dx: -origin.x, dy: -origin.y)
            let glyphs = layout.glyphRange(forBoundingRect: rect, in: container)
            visible = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        }
        for block in blocks where block.range.location < storage.length {
            if let columns = block.imageRow, blocks[columns.lowerBound] !== block { continue }
            if let visible, block !== drag?.leader {
                let span = displayRange(of:block)
                if NSIntersectionRange(span,visible).length == 0,
                   !block.view.frame.intersects(viewport),
                   block.imageRow.map({ blocks[$0].contains { $0.view.frame.intersects(viewport) } }) != true { continue }
            }
            (block.view as? NativeMediaView)?.sourceRange = block.range
            let index = layout.glyphIndexForCharacter(at: block.range.location)
            guard index < layout.numberOfGlyphs else { continue }
            let line = layout.lineFragmentRect(forGlyphAt:index, effectiveRange:nil)
            let x = floor((text.bounds.width - block.width)/2)
            var y = floor(origin.y+line.minY+4)
            var height = block.height - block.referenceHeight
            if let drag, let leader = drag.leader {
                if block === leader {
                    drag.top = y + block.referenceHeight
                    height += shift
                    drag.bottom = drag.top + height
                } else if block.range.location > leader.range.location { y += shift }
            }
            if let bar = imageReferenceBar, block.referenceHeight > 0, ownsReferenceBar(block) {
                let row = NSRect(x:x, y:y, width:block.width, height:block.referenceHeight)
                if bar.frame != row { bar.frame = row }
            }
            if let columns = block.imageRow {
                for item in blocks[columns] {
                    let frame = item.columnFrame.offsetBy(dx:x,dy:y+block.referenceHeight)
                    if frame != item.view.frame { item.view.frame = frame }
                }
                continue
            }
            let frame = NSRect(x:x, y:y+block.referenceHeight,
                               width:block.width, height:height)
            if frame != block.view.frame { block.view.frame = frame }
        }
    }
}
