import AppKit

/// A non-modal selection bar lets the text view keep its selection, first
/// responder and normal copy/paste shortcuts while the user chooses a kind.
@MainActor private final class ExtractionBar: NSVisualEffectView {
    weak var reader: NativeReaderView?
    var range = NSRange()
    var file = ""

    @objc func selectionChanged() {
        if reader?.path != file || reader?.text.selectedRange() != range { removeFromSuperview() }
    }
}

extension NativeReaderView {
    private static let findColor = NSColor(srgbRed: 1, green: 0.93, blue: 0.62, alpha: 1)

    private func color(for mark: Mark) -> NSColor {
        if mark.anchor == model.focus { return NSColor(srgbRed: 0.78, green: 0.86, blue: 0.94, alpha: 1) }
        switch mark.kind {
        case "entities": return NSColor(srgbRed: 0.88, green: 0.93, blue: 0.96, alpha: 1)
        case "concepts": return NSColor(srgbRed: 0.92, green: 0.89, blue: 0.96, alpha: 1)
        case "events": return NSColor(srgbRed: 0.97, green: 0.89, blue: 0.82, alpha: 1)
        default: return NSColor(srgbRed: 0.95, green: 0.93, blue: 0.78, alpha: 1)
        }
    }

    // On mouse exit restore just the old link, including overlapping search
    // and passage colors, without repainting the entire note.
    func displayPassages(in previousHover: NSRange? = nil) {
        guard let layout = text.layoutManager, storage.length > 0 else { return }
        let scope = NSIntersectionRange(previousHover ?? documentRange, documentRange)
        guard scope.length > 0 else { return }
        if previousHover != nil { layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange:scope) }
        // Temporary attributes never enter Markdown, the undo manager or IME.
        for key in [NSAttributedString.Key.backgroundColor, .underlineColor, .underlineStyle, .toolTip] {
            layout.removeTemporaryAttribute(key, forCharacterRange: scope)
        }
        for (range, mark) in passages where NSMaxRange(range) <= storage.length {
            let overlap = NSIntersectionRange(range, scope)
            guard overlap.length > 0 else { continue }
            let focused = mark.anchor == model.focus
            let attrs: [NSAttributedString.Key:Any] = [
                .backgroundColor: color(for: mark),
                .underlineColor: focused ? NativeMarkdown.linkColor : NSColor(calibratedWhite: 0.66, alpha: 1),
                .underlineStyle: focused ? NSUnderlineStyle.thick.rawValue : NSUnderlineStyle.single.rawValue,
                .toolTip: mark.title
            ]
            layout.addTemporaryAttributes(attrs, forCharacterRange: overlap)
        }
        for range in findRanges where NSMaxRange(range) <= storage.length {
            let overlap = NSIntersectionRange(range, scope)
            if overlap.length > 0 { layout.addTemporaryAttribute(.backgroundColor, value: Self.findColor, forCharacterRange: overlap) }
        }
        if let searchRange, searchRange.length > 0, NSMaxRange(searchRange) <= storage.length {
            let overlap = NSIntersectionRange(searchRange, scope)
            if overlap.length > 0 {
                layout.addTemporaryAttribute(.backgroundColor,
                    value: NSColor(srgbRed: 0.95, green: 0.796, blue: 0.447, alpha: 1), forCharacterRange: overlap)
            }
        }
        text.drawLinkHover()
    }

    func refreshPassages() {
        passages.removeAll(keepingCapacity: true)
        if !marks.isEmpty && storage.length > 0 {
            let index = NativeMarkdown.projection(storage)
            for mark in marks where mark.anchor.report == path {
                let a = mark.anchor
                if let found = index.locate(quote: a.quote, prefix: a.prefix, suffix: a.suffix, section: a.section) {
                    passages.append((found, mark))
                }
            }
            // Narrow selections, then the focused passage, take drawing precedence.
            passages.sort { l, r in
                let lf = l.1.anchor == model.focus, rf = r.1.anchor == model.focus
                return lf == rf ? l.0.length > r.0.length : rf
            }
        }
        for block in blocks {
            guard let table = block.view as? NativeTableView else { continue }
            table.setPassages(passages.compactMap { range, mark in
                let hit = NSIntersectionRange(range, block.range)
                guard hit.length > 0 else { return nil }
                return (NSRange(location: hit.location-block.range.location, length: hit.length), color(for: mark))
            } + findRanges.compactMap { range in
                let hit = NSIntersectionRange(range, block.range)
                guard hit.length > 0 else { return nil }
                return (NSRange(location: hit.location-block.range.location, length: hit.length), Self.findColor)
            })
            table.onPassage = { [weak self, weak table] index in
                guard let self, let table, let current = self.blocks.first(where: { $0.view === table }) else { return false }
                return self.openPassage(at: current.range.location + index)
            }
        }
        displayPassages()
    }

    /// Never call layout methods from NSTextStorage.didProcessEditing.
    func shiftPassages(_ oldRange: NSRange, by delta: Int) {
        func adjusted(_ range: NSRange) -> NSRange? {
            if NSMaxRange(range) <= oldRange.location { return range }
            if range.location >= NSMaxRange(oldRange) {
                return NSRange(location: range.location+delta, length: range.length)
            }
            return nil
        }
        if !passages.isEmpty {
            passages = passages.compactMap { range, mark in adjusted(range).map { ($0, mark) } }
        }
        searchRange = searchRange.flatMap(adjusted)
        if !findRanges.isEmpty { findRanges = findRanges.compactMap(adjusted) }
    }

    func showSearch(_ hit: SearchOccurrence?) {
        searchRange = nil
        if let hit, hit.path == path, hit.length > 0, hit.start >= 0 {
            let proposed = NSRange(location: hit.start, length: hit.length)
            if hit.start <= storage.length, hit.length <= storage.length-hit.start,
               source.substring(with: proposed) == hit.match {
                searchRange = proposed
            } else if !hit.match.isEmpty {
                let context = source.range(of: hit.before + hit.match + hit.after, options: .literal)
                if context.location != NSNotFound {
                    searchRange = NSRange(location: context.location + hit.before.utf16.count, length: hit.match.utf16.count)
                }
            }
        }
        paintSearchInTables()
        displayPassages()
    }

    func paintSearchInTables() {
        for block in blocks {
            guard let table = block.view as? NativeTableView else { continue }
            let target: NSRange? = searchRange.flatMap {
                let intersection = NSIntersectionRange($0, block.range)
                guard intersection.length > 0 else { return nil }
                return NSRange(location: intersection.location-block.range.location, length: intersection.length)
            }
            table.highlight(target)
        }
    }

    func destination() -> NSRange? {
        guard primary else { return nil }
        if let searchRange { return searchRange }
        if let focus = model.focus, focus.report == path {
            if let marked = passages.first(where: { $0.1.anchor == focus }) { return marked.0 }
            if let found = NativeMarkdown.projection(storage).locate(quote: focus.quote, prefix: focus.prefix, suffix: focus.suffix,
                                                  section: focus.section) { return found }
            let currentPath = path
            DispatchQueue.main.async { [weak self] in
                guard let self, self.path == currentPath, self.model.focus == focus else { return }
                self.model.notice = "这处引文在当前版本中未能定位。"
            }
        }
        if let fragment = model.headingFragment, !fragment.isEmpty {
            var found: NSRange?
            storage.enumerateAttribute(NativeMarkdown.headingKey, in: documentRange) { level, range, stop in
                guard level != nil else { return }
                let title = NativeMarkdown.projection(self.storage, range: range).text.clean
                let slug = title.lowercased()
                    .replacingOccurrences(of: #"[^\p{L}\p{N} _-]"#, with: "", options: .regularExpression)
                    .replacingOccurrences(of: #"\s+"#, with: "-", options: .regularExpression)
                if title == fragment || slug == fragment.lowercased() {
                    found = range
                    stop.pointee = true
                }
            }
            if let found { return found }
        }
        if let saved = model.readingPosition, saved.path == path {
            return NSRange(location: min(storage.length, max(0, saved.offset)), length: 0)
        }
        return nil
    }

    func follow(_ href: String) {
        guard projectID == model.project?.id, !href.isEmpty else { return }
        if let key = MaterialLinks.key(href, from: path), let archived = model.snapshot.entry(at: path)?.archivedSources[key] {
            model.attempt { try model.openMaterial(archived) }
        } else {
            model.follow(href, from: path)
        }
    }

    @objc private func openLinkedPassage(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, model.snapshot.resolve(id) != nil else { return }
        model.go(.entry(id))
    }

    @discardableResult func openPassage(at index: Int) -> Bool {
        guard index >= 0, index < storage.length, projectID == model.project?.id else { return false }
        let hits = passages.filter { NSLocationInRange(index, $0.0) }.sorted { $0.0.length < $1.0.length }
        guard !hits.isEmpty else { return false }
        var seen = Set<String>()
        let entries = hits.compactMap { _, mark -> Entry? in
            guard seen.insert(mark.id).inserted else { return nil }
            return model.snapshot.resolve(mark.id)
        }
        let target = storage.attribute(.link, at: index, effectiveRange: nil)
        if let href = (target as? URL)?.absoluteString ?? target as? String {
            let file = String(href.prefix { $0 != "#" && $0 != "?" })
            if Workspace.isMarkdown(URL(fileURLWithPath: file)) { follow(href); return true }
            if let ref = entries.first(where: { $0.kind == .references }) { model.go(.entry(ref.id)); return true }
        }
        if path.hasPrefix("reports/"), model.place == .doc(path) {
            let anchors = hits.map { $0.1.anchor }
            if !model.snapshot.questions(for: model.snapshot.owners(of: anchors)).isEmpty {
                model.passage = anchors
                model.focus = anchors.first
                model.inspect = true
                return true
            }
        }
        if entries.count == 1, let entry = entries.first { model.go(.entry(entry.id)); return true }
        guard entries.count > 1 else { return false }
        let menu = NSMenu()
        for entry in entries {
            let item = menu.addItem(withTitle: entry.kind.label + " · " + entry.title,
                                    action: #selector(openLinkedPassage(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = entry.id
        }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        return true
    }

    private var extractionKinds: [Kind] {
        guard extract && primary else { return [] }
        return [Kind.concepts, .entities, .events, .questions].filter { model.snapshot.kinds.contains($0) }
    }

    func extractionAnchor(for selection: NSRange) -> Anchor? {
        guard extract, primary, selection.length > 0, NSMaxRange(selection) <= storage.length else { return nil }
        let index = NativeMarkdown.projection(storage)
        let visible = index.visibleRange(selection)
        guard visible.length > 0 else { return nil }
        let all = index.text as NSString
        let quote = all.substring(with: visible)
        guard !quote.clean.isEmpty else { return nil }
        guard quote.unicodeScalars.count <= 500 else {
            model.notice = "请将用于新建条目的引文缩短至 500 字以内。"
            return nil
        }
        let prefix = String(all.substring(to: visible.location).unicodeScalars.suffix(20))
        let suffix = String(all.substring(from: NSMaxRange(visible)).unicodeScalars.prefix(20))
        let anchor = Anchor(report: path, section: index.section(at: selection.location), quote: quote,
                            prefix: prefix, suffix: suffix)
        guard index.locate(quote: quote, prefix: prefix, suffix: suffix, section: anchor.section) == index.sourceRange(visible) else {
            model.notice = "同一章节有完全相同的原文和前后文。请扩大划选范围，或选择整段。"
            return nil
        }
        return anchor
    }

    func dismissExtraction() {
        for view in text.subviews where view is ExtractionBar { view.removeFromSuperview() }
    }

    private func extract(_ kind: Kind, from selection: NSRange) {
        guard projectID == model.project?.id, extractionKinds.contains(kind),
              let anchor = extractionAnchor(for: selection) else { return }
        dismissExtraction()
        if draft != nil, !model.finishInlineNote() { return }
        let entry = Entry(kind: kind, title: String(anchor.quote.prefix(80)), origin: "报告划选")
        model.dialog = .editor(Editor(entry: entry, anchor: anchor))
    }

    @objc private func clickExtraction(_ sender: NSButton) {
        guard let bar = sender.superview as? ExtractionBar, bar.file == path,
              let key = sender.identifier?.rawValue, let kind = Kind(rawValue: key) else { return }
        extract(kind, from: bar.range)
    }

    @objc private func chooseExtraction(_ sender: NSMenuItem) {
        guard let raw = sender.identifier?.rawValue, let kind = Kind(rawValue: raw),
              let selection = sender.representedObject as? NSValue else { return }
        extract(kind, from: selection.rangeValue)
    }

    func addExtractionItems(to menu: NSMenu, selection: NSRange) {
        guard selection.length > 0, !extractionKinds.isEmpty else { return }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        for kind in extractionKinds {
            let option = menu.addItem(withTitle: kind == .questions ? "问题" : kind.label,
                                      action: #selector(chooseExtraction(_:)), keyEquivalent: "")
            option.target = self
            option.identifier = NSUserInterfaceItemIdentifier(kind.rawValue)
            option.representedObject = NSValue(range: selection)
        }
    }

    func showExtraction(for selection: NSRange) {
        dismissExtraction()
        let kinds = extractionKinds
        guard !kinds.isEmpty, selection.length > 0, NSMaxRange(selection) <= storage.length,
              let manager = text.layoutManager, text.window != nil else { return }
        let selected = manager.glyphRange(forCharacterRange: selection, actualCharacterRange: nil)
        guard selected.length > 0 else { return }
        let line = manager.lineFragmentRect(forGlyphAt: NSMaxRange(selected)-1, effectiveRange: nil)
        let bounds = text.visibleRect
        let w = CGFloat(kinds.count)*55 + 10, h: CGFloat = 36
        let mouse = text.convert(window?.mouseLocationOutsideOfEventStream ?? .zero, from: nil)
        let x = max(bounds.minX + 5, min(mouse.x - w/2, bounds.maxX-w-5))
        let below = line.maxY + text.textContainerOrigin.y + 4
        let y = max(bounds.minY + 4, min(below+h < bounds.maxY ? below : line.minY + text.textContainerOrigin.y-h-4, bounds.maxY-h-4))
        let bar = ExtractionBar(frame: NSRect(x: x, y: y, width: w, height: h))
        bar.material = .popover
        bar.blendingMode = .withinWindow
        bar.wantsLayer = true
        bar.layer?.cornerRadius = 8
        bar.layer?.borderWidth = 0.5
        bar.layer?.borderColor = NSColor.separatorColor.cgColor
        bar.reader = self
        bar.range = selection
        bar.file = path
        for (i, kind) in kinds.enumerated() {
            let button = NSButton(title: kind == .questions ? "问题" : kind.label, target: self, action: #selector(clickExtraction(_:)))
            button.identifier = NSUserInterfaceItemIdentifier(kind.rawValue)
            button.bezelStyle = .inline
            button.frame = NSRect(x: CGFloat(i)*55+5, y: 5, width: 53, height: 26)
            bar.addSubview(button)
        }
        NotificationCenter.default.addObserver(bar, selector: #selector(ExtractionBar.selectionChanged),
            name: NSTextView.didChangeSelectionNotification, object: text)
        text.addSubview(bar, positioned: .above, relativeTo: nil)
    }
}
