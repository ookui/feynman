import AppKit

/// One inline field for the entire caption, including older title/description pairs.
@MainActor final class ImageCaptionView: NSView, NSTextFieldDelegate {
    let captionField = NSTextField(labelWithString: "")
    var canBeginEditing: (() -> Bool)?
    var prepareInput: (() -> Bool)?
    var onCommit: ((String) -> Void)?
    var onKeyboardExit: (() -> Void)?
    var onHeightChange: (() -> Void)?
    private(set) var isEditing = false
    var composing: Bool { isEditing && editor?.hasMarkedText() == true }
    private var editor: NSTextView? { captionField.currentEditor() as? NSTextView }
    private var editable = false
    private var caption = ""
    private var matches: [(range: NSRange, anchor: NSRange)] = []
    private var selectedMatch: NSRange?
    private var eventMonitor: Any?
    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        captionField.font = .systemFont(ofSize: 13)
        captionField.alignment = .left
        captionField.focusRingType = .none
        captionField.maximumNumberOfLines = 1
        captionField.delegate = self
        captionField.setAccessibilityLabel("图片标注")
        addSubview(captionField)
        updateField()
    }
    required init?(coder: NSCoder) { nil }

    func configure(caption: String, editable: Bool) {
        guard self.caption != caption || self.editable != editable else { return }
        cancelEditing()
        if self.caption != caption { matches.removeAll() }
        self.caption = caption
        self.editable = editable
        updateField()
    }

    private func updateField() {
        captionField.isEditable = isEditing
        captionField.isSelectable = isEditing
        // A scrollable cell clips the last glyph instead of drawing an ellipsis.
        captionField.usesSingleLineMode = isEditing
        captionField.cell?.isScrollable = isEditing
        captionField.lineBreakMode = isEditing ? .byClipping : .byTruncatingTail
        captionField.stringValue = caption
        captionField.textColor = isEditing ? .labelColor : .secondaryLabelColor
        captionField.placeholderString = isEditing ? "添加标注…" : nil
        captionField.isHidden = !isEditing && caption.isEmpty
        toolTip = isEditing || caption.isEmpty ? nil : caption
        if !matches.isEmpty { paintMatches() }
        needsLayout = true
        needsDisplay = true
        superview?.needsLayout = true
        if height != bounds.height { onHeightChange?() }
    }

    // Search the visible characters, not the percent-encoded Markdown comment.
    func find(_ regex: NSRegularExpression, at start: Int) -> [NSRange] {
        if !matches.isEmpty { showMatch(nil) }
        for match in regex.matches(in: caption, range: NSRange(location: 0, length: caption.utf16.count)) {
            matches.append((match.range, NSRange(location: start + matches.count, length: 0)))
        }
        return matches.map(\.anchor)
    }
    @discardableResult func showMatch(_ selected: NSRange?) -> NSTextField? {
        guard !matches.isEmpty else { return nil }
        selectedMatch = selected
        if selected == nil { matches.removeAll() }
        if !isEditing { paintMatches() }
        return matches.contains { $0.anchor == selected } ? captionField : nil
    }
    private func paintMatches() {
        let value = NSMutableAttributedString(attributedString: captionField.attributedStringValue)
        value.removeAttribute(.backgroundColor, range: NSRange(location: 0, length: value.length))
        for hit in matches where !isEditing {
            let color = hit.anchor == selectedMatch ? NSColor(srgbRed: 0.95, green: 0.796, blue: 0.447, alpha: 1)
                : NSColor(srgbRed: 1, green: 0.93, blue: 0.62, alpha: 1)
            value.addAttribute(.backgroundColor, value: color, range: hit.range)
        }
        captionField.attributedStringValue = value
    }

    var height: CGFloat { isEditing || !caption.isEmpty ? 28 : 0 }

    override func layout() {
        super.layout()
        captionField.frame = NSRect(x: 0, y: 6, width: max(1, bounds.width), height: 20)
    }
    override func draw(_ dirtyRect: NSRect) {
        guard isEditing else { return }
        NSColor.controlAccentColor.withAlphaComponent(0.55).setFill()
        NSRect(x: 1, y: bounds.maxY - 1, width: max(0, bounds.width - 2), height: 1).fill()
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return isEditing ? hit : self
    }
    override func resetCursorRects() {
        super.resetCursorRects()
        if editable { addCursorRect(bounds, cursor: .iBeam) }
    }
    override func mouseDown(with event: NSEvent) {
        let local = captionField.convert(event.locationInWindow, from: nil)
        beginEditing(atEnd: false)
        if let editor {
            let index = editor.characterIndexForInsertion(at: editor.convert(local, from: captionField))
            editor.setSelectedRange(NSRange(location: index, length: 0))
        }
    }
    func beginEditing(atEnd: Bool = true) {
        guard editable, !isEditing, let window, canBeginEditing?() != false else { return }
        isEditing = true
        updateField()
        layoutSubtreeIfNeeded()
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            guard let self, let window = self.window else { return event }
            if event.type == .keyDown {
                if event.window === window, event.modifierFlags.intersection([.command, .shift, .control, .option]) == .command,
                   event.charactersIgnoringModifiers == "s", !self.composing { self.finishEditing() }
            } else if !self.composing && (event.window !== window || !self.bounds.contains(self.convert(event.locationInWindow, from: nil))) {
                self.finishEditing()
            }
            return event
        }
        guard window.makeFirstResponder(captionField), let editor else { cancelEditing(); return }
        if atEnd {
            let cursor = NSRange(location: editor.string.utf16.count, length: 0)
            editor.setSelectedRange(cursor)
            editor.scrollRangeToVisible(cursor)
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isEditing else { return }
            self.scrollToVisible(self.bounds.insetBy(dx: 0, dy: -3))
        }
    }
    func cancelEditing() { endEditing(commit: false) }
    func finishEditing() { endEditing(commit: true) }
    private func endEditing(commit: Bool) {
        guard isEditing else { return }
        isEditing = false
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor); self.eventMonitor = nil }
        let value = ImageMetadata.singleLine(editor?.string ?? captionField.stringValue)
        if editor != nil { window?.makeFirstResponder(nil) }
        updateField()
        if commit && caption != value { onCommit?(value) }
    }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { cancelEditing() }
        super.viewWillMove(toWindow: newWindow)
    }
    func controlTextDidChange(_ obj: Notification) {
        // Looking at an image or opening its preview shouldn't start a draft.
        if isEditing, prepareInput?() == false { cancelEditing() }
    }
    func controlTextDidEndEditing(_ obj: Notification) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isEditing, self.window != nil, self.editor == nil else { return }
            self.finishEditing()
        }
    }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard isEditing, !textView.hasMarkedText() else { return false }
        switch command {
        case #selector(NSResponder.cancelOperation(_:)): cancelEditing()
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)),
             #selector(NSResponder.insertBacktab(_:)): finishEditing()
        default: return false
        }
        onKeyboardExit?()
        return true
    }
}
