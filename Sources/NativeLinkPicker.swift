import AppKit
import UniformTypeIdentifiers

extension PageLink {
    static func typed(_ input: String) -> Self? {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = value.lowercased()
        if ["http://", "https://", "www."].contains(where: lower.hasPrefix) {
            let address = lower.hasPrefix("www.") ? "https://" + value : value
            guard var url = URLComponents(string: address), let host = url.host, !host.isEmpty else { return nil }
            if url.path.isEmpty { url.path = "/" }
            guard let href = url.url?.absoluteString else { return nil }
            return .init(title: value, href: href, detail: "网页链接")
        }
        if ["./", "../", "/", "project:", "library:", "lakehouse:", "feynman:"].contains(where: lower.hasPrefix) ||
            value.range(of: #"^#\S"#, options: .regularExpression) != nil {
            return .init(title: value, href: value, detail: "链接地址")
        }
        return nil
    }

    static func results(for input: String, in catalog: [PageLink]) -> [PageLink] {
        let query = input.precomposedStringWithCompatibilityMapping.lowercased()
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        var groups = Array(repeating: [PageLink](), count: 4)
        var seen = Set<String>()
        for link in catalog {
            if Task.isCancelled { return [] }
            guard seen.insert(link.href).inserted else { continue }
            let title = link.title.precomposedStringWithCompatibilityMapping.lowercased()
            if !words.isEmpty {
                let full = title + " " + link.detail.precomposedStringWithCompatibilityMapping.lowercased()
                guard words.allSatisfy({ full.contains($0) }) else { continue }
            }
            let rank = title == query ? 0 : (title.hasPrefix(query) ? 1 : (title.contains(query) ? 2 : 3))
            if groups[rank].count <= 60 { groups[rank].append(link) }
            if query.isEmpty && groups[rank].count > 60 { break }
        }
        var links = Array(groups.joined().prefix(60))
        if let address = PageLink.typed(input) { links.insert(address, at: 0) }
        else if !input.contains("://"), input.range(of: #"[/\\]|\.[A-Za-z0-9]{1,10}(?:[#?].*)?$"#, options: .regularExpression) != nil {
            links.append(PageLink(title: input, href: input, detail: "使用相对路径"))
        }
        return links
    }

    func markdown(label: String) -> String {
        let title = label.isEmpty ? (self.title.isEmpty ? href : self.title) : label
        let escaped = title.replacingOccurrences(of: #"([\\\[\]])"#, with: #"\\$1"#, options: .regularExpression)
        let destination = href.addingPercentEncoding(withAllowedCharacters:
            CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "<>\\")).inverted) ?? href
        return "[\(escaped)](<\(destination)>)"
    }
}

extension NativeReaderView {
    func chooseLink() {
        guard editable, !text.hasMarkedText(), let window, window.attachedSheet == nil,
              model.canEditNote(path), let root = model.root, let project = model.project else { return }
        let selection = text.selectedRange()
        guard selection.location != NSNotFound, NSMaxRange(selection) <= storage.length else { return }
        let document = path
        let original = source as String
        let picker = NativeLinkPicker(pages: model.linkPages)
        let excluded = Set(model.snapshot.all.map(\.path) + model.snapshot.indexedDocuments)
        picker.present(in: window, root: root, project: project.url, lakehouse: try? model.lakehouseRoot(),
                       excluded: excluded) { [weak self] choice in
            guard let self, self.path == document, self.model.project?.id == project.id else { return }
            self.window?.makeFirstResponder(self.text)
            guard self.source.isEqual(to: original) else {
                if choice != nil { self.model.notice = "正文已更新，请重新选择插入位置。" }
                return
            }
            self.text.setSelectedRange(selection)
            if let choice { self.insertLink(choice, range: selection) }
        }
    }

    @discardableResult func insertLink(_ link: PageLink, range: NSRange) -> Bool {
        guard range.location >= 0, range.location <= storage.length, range.length >= 0,
              range.length <= storage.length-range.location, !link.href.isEmpty, !text.hasMarkedText(), ensureDraft() else { return false }
        do {
            let label = source.substring(with: range)
            var value = link.markdown(label: label)
            if ["project:", "library:", "lakehouse:"].contains(where: link.href.hasPrefix), !link.href.contains("#") {
                let file = try model.assetURL(link.href.removingPercentEncoding ?? link.href)
                let key = try model.documentKey(for: file)
                if !model.snapshot.indexedDocuments.contains(key), model.snapshot.entry(at: key) == nil,
                   UTType(filenameExtension: file.pathExtension)?.conforms(to: .image) != true {
                    value = try PageAttachment.insert(file, name: file.lastPathComponent, beside: model.documentURL(path), label: label)
                    if value.hasPrefix("<video ") {
                        let from = max(0, range.location-2), to = NSMaxRange(range)
                        let before = source.substring(with: NSRange(location: from, length: range.location-from))
                        let after = source.substring(with: NSRange(location: to, length: min(2, storage.length-to)))
                        if !before.isEmpty && !before.hasSuffix("\n\n") { value = (before.hasSuffix("\n") ? "\n" : "\n\n") + value }
                        if !after.isEmpty && !after.hasPrefix("\n\n") { value += after.hasPrefix("\n") ? "\n" : "\n\n" }
                    }
                }
            }
            replace(range, with: value, selection: NSRange(location: range.location + value.utf16.count, length: 0))
            return true
        } catch {
            model.error = error.localizedDescription
            return false
        }
    }
}

/// The page list is available immediately. Enumerating workspace files is both
/// cancellable and independent of the main thread, even on a large synced volume.
@MainActor private final class NativeLinkPicker: NSObject, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private let alert = NSAlert()
    private let field = NSTextField()
    private let list = NSTableView()
    private let status = NSTextField(labelWithString: "")
    private var catalog: [PageLink]
    private var matches: [PageLink] = []
    private var loading: Task<[PageLink], Never>?
    private var filtering: Task<[PageLink], Never>?

    init(pages: [PageLink]) { catalog = pages }

    func present(in parent: NSWindow, root: URL, project: URL, lakehouse: URL?, excluded: Set<String>,
                 completion: @escaping (PageLink?) -> Void) {
        let panel = NSView(frame: NSRect(x: 0, y: 0, width: 450, height: 315))
        field.frame = NSRect(x: 0, y: 283, width: 450, height: 26)
        field.placeholderString = "搜索页面或文件，也可粘贴网址"
        field.setAccessibilityLabel("搜索页面或文件")
        field.delegate = self
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 26, width: 450, height: 248))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let column = NSTableColumn(identifier: .init("links"))
        column.width = 420
        list.addTableColumn(column)
        list.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        list.headerView = nil
        list.rowHeight = 42
        list.dataSource = self
        list.delegate = self
        list.target = self
        list.action = #selector(clickRow)
        list.setAccessibilityLabel("链接搜索结果")
        scroll.documentView = list
        status.frame = NSRect(x: 0, y: 2, width: 450, height: 18)
        status.textColor = .secondaryLabelColor
        status.font = .systemFont(ofSize: 12)
        [field, scroll, status].forEach(panel.addSubview)
        alert.messageText = "插入链接"
        alert.accessoryView = panel
        alert.addButton(withTitle: "插入").isEnabled = false
        alert.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: parent) { [self] response in
            loading?.cancel()
            filtering?.cancel()
            completion(response == .alertFirstButtonReturn ? selected : nil)
        }
        alert.window.makeFirstResponder(field)
        let files = Task.detached(priority: .userInitiated) {
            PageLink.files(workspace: root, project: project, lakehouse: lakehouse, excluding: excluded)
        }
        loading = files
        refresh()
        Task { [weak self] in
            let results = await files.value
            guard let self, !files.isCancelled else { return }
            self.loading = nil
            self.catalog.append(contentsOf: results)
            self.refresh(keepSelection: true)
        }
    }

    private var selected: PageLink? { matches.indices.contains(list.selectedRow) ? matches[list.selectedRow] : nil }

    private func refresh(keepSelection: Bool = false) {
        let input = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        filtering?.cancel()
        if !keepSelection {
            matches = []
            list.reloadData()
            alert.buttons[0].isEnabled = false
        }
        let task = Task.detached(priority: .userInitiated) { [catalog] in
            PageLink.results(for: input, in: catalog)
        }
        filtering = task
        Task { [weak self] in
            let results = await task.value
            guard let self, !task.isCancelled else { return }
            let previous = keepSelection ? self.selected?.href : nil
            self.matches = results
            self.list.reloadData()
            if !results.isEmpty { self.select(results.firstIndex { $0.href == previous } ?? 0) }
            self.alert.buttons[0].isEnabled = !results.isEmpty
            self.status.stringValue = self.loading != nil ? "正在读取文件…" :
                results.isEmpty ? "没有匹配的页面或文件" : results.count >= 60 ? "可继续输入缩小范围" : "↑ ↓ 选择，回车插入"
        }
    }

    private func select(_ row: Int) {
        list.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        list.scrollRowToVisible(row)
    }

    @objc private func clickRow() {
        guard list.clickedRow >= 0, selected != nil else { return }
        alert.buttons[0].performClick(nil)
    }

    func controlTextDidChange(_ obj: Notification) { refresh() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        switch commandSelector {
        case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.moveDown(_:)):
            if !matches.isEmpty {
                let step = commandSelector == #selector(NSResponder.moveUp(_:)) ? -1 : 1
                select((list.selectedRow + matches.count + step) % matches.count)
            }
        case #selector(NSResponder.insertNewline(_:)): alert.buttons[0].performClick(nil)
        case #selector(NSResponder.cancelOperation(_:)): alert.buttons[1].performClick(nil)
        default: return false
        }
        return true
    }

    func numberOfRows(in tableView: NSTableView) -> Int { matches.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard matches.indices.contains(row) else { return nil }
        let cell = NSTableCellView()
        let link = matches[row]
        let title = NSTextField(labelWithString: link.title)
        title.font = .systemFont(ofSize: 13, weight: .medium)
        let detail = NSTextField(labelWithString: link.detail)
        detail.font = .systemFont(ofSize: 11)
        detail.textColor = .secondaryLabelColor
        for (label, y) in [(title, 21), (detail, 3)] {
            label.frame = NSRect(x: 6, y: y, width: 405, height: 17)
            label.lineBreakMode = .byTruncatingMiddle
            cell.addSubview(label)
        }
        return cell
    }
}
