import SwiftUI

struct HTMLAttachmentView: NSViewRepresentable {
    let url: URL

    static func supports(_ url: URL) -> Bool {
        ["htm", "html"].contains(url.pathExtension.lowercased())
    }

    func makeNSView(context: Context) -> NativeAttachmentView { NativeAttachmentView(frame: .zero) }
    func updateNSView(_ view: NativeAttachmentView, context: Context) { view.open(url) }
    static func dismantleNSView(_ view: NativeAttachmentView, coordinator: ()) { view.stop() }
}

@MainActor final class NativeAttachmentView: NSView, NSTextViewDelegate {
    private let scroll = NSScrollView()
    private let picker = NSPopUpButton(frame: .zero, pullsDown: false)
    private let title = NSTextField(labelWithString: "")
    private let browser = NSButton(title: "在浏览器中打开", target: nil, action: nil)
    private let back = NSButton(image: NSImage(systemSymbolName: "chevron.backward", accessibilityDescription: "返回")!,
                                target: nil, action: nil)
    private let text = NSTextView(usingTextLayoutManager: false) // TextKit 1 natively lays out NSTextTableBlock.
    private var original: URL?
    private var archive: NativeAttachmentArchive?
    private var anchors: [String: Int] = [:]
    private var loading: Task<Void, Never>?
    private var history: [(URL, Int, NSPoint)] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        let find = NSButton(image: NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: "查找")!,
                            target: self, action: #selector(showFind))
        find.toolTip = "查找 ⌘F"
        picker.target = self; picker.action = #selector(choosePage); picker.isHidden = true
        picker.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        title.lineBreakMode = .byTruncatingTail
        title.textColor = .secondaryLabelColor
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        title.setContentHuggingPriority(.defaultLow, for: .horizontal)
        browser.target = self; browser.action = #selector(openInBrowser)
        browser.toolTip = "预览不执行网页脚本。信任该文件时，可在默认浏览器中查看原始交互内容。"
        back.target = self; back.action = #selector(goBack); back.isHidden = true
        let bar = NSStackView(views: [back, picker, title, find, browser])
        bar.spacing = 6
        bar.translatesAutoresizingMaskIntoConstraints = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        text.isRichText = true; text.isEditable = false; text.isSelectable = true
        text.delegate = self; text.drawsBackground = false
        text.textContainerInset = .init(width: 16, height: 14)
        text.minSize = .zero
        text.maxSize = .init(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        text.isVerticallyResizable = true; text.isHorizontallyResizable = false
        text.autoresizingMask = [.width]
        text.textContainer?.widthTracksTextView = true
        text.usesFindBar = true
        text.isIncrementalSearchingEnabled = true
        scroll.documentView = text
        addSubview(bar); addSubview(scroll)
        NSLayoutConstraint.activate([
            bar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            bar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            bar.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 5),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    func open(_ url: URL) {
        guard original != url else { return }
        original = url
        history.removeAll()
        show(file: url)
    }

    func stop() { loading?.cancel(); loading = nil }

    private func remember() {
        guard let archive else { return }
        if history.count >= 40 { history.removeFirst() }
        history.append((archive.file, max(0, picker.indexOfSelectedItem), scroll.contentView.bounds.origin))
    }

    private func show(file: URL, page: Int? = nil, fragment: String? = nil, position: NSPoint? = nil) {
        stop()
        let existing = archive?.file == file ? archive : nil
        back.isHidden = history.isEmpty
        browser.isHidden = MHTMLPreview.supports(file)
        browser.isEnabled = false
        title.stringValue = "正在读取…"
        picker.isHidden = true
        text.string = ""
        anchors = [:]
        loading = Task { [weak self] in
            let worker = Task.detached(priority: .userInitiated) { () throws -> (NativeAttachmentArchive, Int, NativeAttachmentPage) in
                let document = try existing ?? NativeAttachmentArchive(url: file)
                let selected = page.flatMap { document.pages.indices.contains($0) ? $0 : nil } ?? document.startPage
                let rendered = try NativeAttachmentRenderer(archive: document, page: selected).render()
                return (document, selected, rendered)
            }
            let outcome = await withTaskCancellationHandler { await worker.result } onCancel: { worker.cancel() }
            guard !Task.isCancelled, let self else { return }
            self.browser.isEnabled = true
            self.browser.representedURL = file
            switch outcome {
            case .success(let (document, selected, rendered)):
                self.archive = document
                self.picker.removeAllItems()
                for (i, name) in document.titles.enumerated() {
                    self.picker.addItem(withTitle: "\(i+1). \(name)")
                }
                self.picker.selectItem(at: selected)
                self.picker.isHidden = document.pages.count < 2
                self.title.stringValue = document.pages.count > 1 ? "" : file.lastPathComponent
                self.anchors = rendered.anchors
                self.text.textStorage?.setAttributedString(rendered.text)
                self.text.setSelectedRange(.init(location: 0, length: 0))
                self.text.scroll(position ?? .zero)
                if let fragment { self.jump(fragment) }
            case .failure(let error):
                self.archive = nil
                self.title.stringValue = file.lastPathComponent
                self.text.string = error.localizedDescription
            }
        }
    }

    private func jump(_ id: String) {
        guard let offset = id.isEmpty ? 0 : anchors[id.removingPercentEncoding ?? id] else { return }
        let range = NSRange(location: offset, length: 0)
        text.setSelectedRange(range)
        text.scrollRangeToVisible(range)
        text.showFindIndicator(for: range)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers == "f" { showFind(); return true }
        return super.performKeyEquivalent(with: event)
    }

    @objc private func showFind() {
        window?.makeFirstResponder(text)
        let item = NSMenuItem()
        item.tag = NSTextFinder.Action.showFindInterface.rawValue
        text.performTextFinderAction(item)
    }
    @objc private func choosePage() {
        guard let archive else { return }
        show(file: archive.file, page: picker.indexOfSelectedItem)
    }
    @objc private func goBack() {
        guard let (file, page, position) = history.popLast() else { return }
        show(file: file, page: page, position: position)
    }
    @objc private func openInBrowser() {
        guard let file = browser.representedURL, HTMLAttachmentView.supports(file),
              let app = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.org/")!) else {
            title.stringValue = "未找到默认浏览器"; return
        }
        NSWorkspace.shared.open([file], withApplicationAt: app, configuration: .init()) { [weak self] _, error in
            if let error { Task { @MainActor in self?.title.stringValue = error.localizedDescription } }
        }
    }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        guard let archive, let url = link as? URL else { return true }
        switch url.scheme?.lowercased() {
        case "attachment-anchor": jump(url.fragment ?? "")
        case "attachment-page":
            if let p = Int(url.lastPathComponent), archive.pages.indices.contains(p) {
                remember(); show(file: archive.file, page: p, fragment: url.fragment)
            }
        case "file":
            if let file = archive.localFile(url), HTMLAttachmentView.supports(file) || MHTMLPreview.supports(file) {
                remember(); show(file: file, fragment: url.fragment)
            }
        case "https", "http": NSWorkspace.shared.open(url)
        default: break
        }
        return true
    }
}

private extension NSButton {
    var representedURL: URL? {
        get { cell?.representedObject as? URL }
        set { cell?.representedObject = newValue }
    }
}
