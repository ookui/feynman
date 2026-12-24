import SwiftUI
import AppKit

/// State of the find bar above the current page. The reader owns the matched ranges.
@MainActor final class PageFind: ObservableObject {
    @Published private(set) var active = false
    @Published private(set) var count = 0
    @Published private(set) var current = 0
    @Published private(set) var focusRequest = 0
    @Published var query = "" { didSet { if active, query != oldValue { update(move: true) } } }
    private weak var reader: NativeReaderView?

    func open(in reader: NativeReaderView) {
        if self.reader !== reader { self.reader?.clearFind() }
        self.reader = reader
        active = true
        let range = reader.text.selectedRange()
        if range.length > 0, range.length <= 80, NSMaxRange(range) <= reader.storage.length {
            let selected = reader.source.substring(with: range)
            if !selected.clean.isEmpty, !selected.contains(where: \.isNewline) { query = selected }
        }
        update(move: true)
        focusRequest += 1
    }

    func step(_ offset: Int) {
        guard active else { return }
        reader?.stepFind(offset)
        publish()
    }

    func close() {
        guard active else { return }
        active = false
        reader?.clearFind()
        if let reader, let window = reader.window { window.makeFirstResponder(reader.text) }
        reader = nil
        count = 0
        current = 0
    }

    /// The text changed under the find bar: recompute the matches without scrolling.
    func contentsChanged(in reader: NativeReaderView) {
        guard active, self.reader === reader else { return }
        update(move: false)
    }

    private func update(move: Bool) {
        reader?.find(query, move: move)
        publish()
    }

    private func publish() {
        count = reader?.findRanges.count ?? 0
        current = reader?.findIndex.map { $0 + 1 } ?? 0
    }
}

struct PageFindBar: View {
    @ObservedObject var find: PageFind
    @FocusState private var focused: Bool

    var body: some View {
        if find.active {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("在当前页面中查找", text: $find.query).textFieldStyle(.plain)
                    .focused($focused).focusedValue(\.editingNavigationKeys, true)
                    .task(id: find.focusRequest) { focused = true }
                    .onSubmit {
                        find.step(NSApp.currentEvent?.modifierFlags.contains(.shift) == true ? -1 : 1)
                        focused = true
                    }
                    .onExitCommand { find.close() }
                if !find.query.clean.isEmpty {
                    Text(find.count == 0 ? "没有匹配" : "\(find.current) / \(find.count)")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                Button { find.step(-1) } label: { Image(systemName: "chevron.up") }.help("上一处").disabled(find.count == 0)
                Button { find.step(1) } label: { Image(systemName: "chevron.down") }.help("下一处").disabled(find.count == 0)
                Button { find.close() } label: { Image(systemName: "xmark") }.help("关闭查找")
            }.buttonStyle(.borderless).padding(.horizontal, 14).padding(.vertical, 7).background(rail)
            Divider()
        }
    }
}

extension NativeReaderView {
    /// Matches the visible text, so link targets and Markdown markers are not counted.
    func find(_ query: String, move: Bool) {
        let previous = findIndex.flatMap { findRanges.indices.contains($0) ? findRanges[$0].location : nil }
        findRanges = []
        findIndex = nil
        if !query.clean.isEmpty, let regex = ProjectSearchOptions.pageMatcher(query) {
            let visible = NativeMarkdown.projection(storage)
            findRanges = regex.matches(in: visible.text, range: NSRange(location: 0, length: visible.text.utf16.count))
                .map { visible.sourceRange($0.range) }.filter { $0.length > 0 && NSMaxRange($0) <= storage.length }
            let captions = blocks.flatMap { block -> [NSRange] in
                guard let media = block.view as? NativeMediaView, !media.source.metadataSuffix.isEmpty else { return [] }
                let start = block.range.location + media.source.suffixRange.location + media.source.layoutSuffix.utf16.count
                return media.imageCaption.find(regex, at: start)
            }
            if !captions.isEmpty {
                findRanges.append(contentsOf: captions)
                findRanges.sort { $0.location < $1.location }
            }
        }
        if !findRanges.isEmpty {
            let start = previous ?? text.characterIndexForInsertion(at: text.visibleRect.origin)
            findIndex = findRanges.firstIndex { $0.location >= start } ?? 0
        }
        showFind(scroll: move)
    }

    func stepFind(_ offset: Int) {
        guard !findRanges.isEmpty else { return }
        let count = findRanges.count
        findIndex = (((findIndex ?? 0) + offset) % count + count) % count
        showFind(scroll: true)
    }

    func clearFind() {
        findRanges = []
        findIndex = nil
        showFind(scroll: false)
    }

    private func showFind(scroll: Bool) {
        searchRange = findIndex.map { findRanges[$0] }
        var captionHit: NSTextField?
        for block in blocks {
            if let field = (block.view as? NativeMediaView)?.imageCaption.showMatch(searchRange) { captionHit = field }
        }
        refreshPassages()
        if scroll || searchRange == nil { paintSearchInTables() }
        if scroll, let searchRange {
            layoutSubtreeIfNeeded()
            if let captionHit {
                positionBlocks()
                layoutSubtreeIfNeeded()
                captionHit.scrollToVisible(captionHit.bounds.insetBy(dx: 0, dy: -4))
            } else { text.scrollRangeToVisible(searchRange) }
        }
    }
}

extension Workspace {
    /// Opens the find bar, or the page's own search when it is not a Markdown page.
    func findInPage() {
        guard dialog == nil else { return }
        if let reader = pageReader, reader.window != nil, currentNotePath != nil { pageFind.open(in: reader); return }
        if let content = NSApp.keyWindow?.contentView, HTMLReportHost.focusSearch(in: content) { return }
        guard let path = currentNotePath else { return }
        searchDocument = path
        NotificationCenter.default.post(name: .focusProjectSearch, object: self)
    }
}
