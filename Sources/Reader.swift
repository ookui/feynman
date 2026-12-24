import SwiftUI
import AppKit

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

extension NativeReaderView {
    var draft: InlineNoteDraft? {
        guard editable, let note = model.inlineNote, note.path == path, note.mode != .title,
              note.project.id == projectID else { return nil }
        return note
    }

    func present(path: String, body: String, editable: Bool, extract: Bool = false, primary: Bool = true) {
        if !editable { resizingImage?.image?.cancelResize() }
        let changedFile = self.path != path || projectID != (model.project?.id ?? "") || self.primary != primary
        if changedFile {
            editorSlash.close()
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
            text.breakUndoCoalescing()
            edits.removeAllActions()
            activeLine = nil
            storage.setAttributedString(NSAttributedString(string: value))
            resetPendingChanges()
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
