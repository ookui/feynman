import AppKit

/// A single editing line reserved by TextKit above the current picture.
/// This view contains the image reference, never the embedded image bytes.
@MainActor final class ImageReferenceBar: NSView, NSTextFieldDelegate {
    weak var media: NativeMediaView?
    private weak var reader: NativeReaderView?
    private let embedded: Bool
    private let editable: Bool
    let field = NSTextField()
    let caption = NSTextField(labelWithString:"")
    private let apply = NSButton()
    private let more = NSButton()
    private var outsideClick: Any?
    private var original: String?
    private var firstClick: NSPoint?
    private let openedAt = ProcessInfo.processInfo.systemUptime
    var rowHeight: CGFloat { caption.isHidden ? 26 : 45 }
    override var isFlipped: Bool { true }

    init(reader: NativeReaderView, media: NativeMediaView, at point: NSPoint) {
        self.reader = reader
        self.media = media
        firstClick = media.convert(point,to:nil)
        embedded = media.source.isEmbeddedImage
        editable = reader.editable && media.isEditable && reader.model.canEditNote(reader.path)
        super.init(frame:.zero)
        field.isEditable = editable
        field.isSelectable = true
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.font = .monospacedSystemFont(ofSize:12,weight:.regular)
        field.textColor = .labelColor
        field.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingMiddle
        field.cell?.isScrollable = true
        field.focusRingType = .none
        field.setAccessibilityLabel(embedded ? "另存后的图片引用" : "图片引用")
        field.delegate = self
        caption.isHidden = true
        caption.font = .systemFont(ofSize:11)
        caption.lineBreakMode = .byTruncatingTail
        caption.textColor = .systemRed
        apply.isHidden = !editable
        apply.isBordered = false
        apply.controlSize = .small
        apply.title = embedded ? "另存并引用" : ""
        apply.toolTip = embedded ? "将内嵌图片存为文件并替换引用" : "应用修改（回车）"
        if !embedded {
            apply.image = NSImage(systemSymbolName:"checkmark", accessibilityDescription:"应用")
            apply.imagePosition = .imageOnly
        }
        apply.target = self
        apply.action = #selector(commit)
        more.title = ""
        more.image = NSImage(systemSymbolName:"ellipsis",accessibilityDescription:"图片操作")
        more.imagePosition = .imageOnly
        more.toolTip = "图片操作"
        more.isBordered = false
        more.target = self
        more.action = #selector(actions)
        for item in [field,caption,apply,more] as [NSView] { addSubview(item) }
        loadReference(media)
    }
    required init?(coder:NSCoder) { nil }

    private func loadReference(_ image:NativeMediaView) {
        guard let note = try? image.model.documentURL(image.path) else { return }
        original = image.source.proposedImageReference(note:note,loaded:image.loaded)
        field.stringValue = original ?? ""
        field.placeholderString = "暂时无法生成图片引用"
        field.isEditable = editable && original != nil
        apply.isEnabled = original != nil
        showLocation()
    }
    private func showLocation() {
        guard let media else { return }
        let source = media.source
        if embedded {
            let kind = source.declaresSVG || media.loaded?.svg == true ? "SVG" : "图片"
            caption.stringValue = "内嵌\(kind) · 另存后的引用示例"
            field.toolTip = caption.stringValue + "\n" + media.path
        } else {
            let path = source.src ?? ""
            caption.stringValue = path.removingPercentEncoding ?? path
            field.toolTip = media.sourceURL?.isFileURL == true ? media.sourceURL?.path : caption.stringValue
        }
    }
    func didLoad(_ image:NativeMediaView) {
        if image === media, original == nil { loadReference(image) }
    }
    override func layout() {
        super.layout()
        let inset:CGFloat = 2
        let menuWidth:CGFloat = bounds.width >= 180 ? 24 : 0
        let actionWidth:CGFloat = editable ? (embedded ? 74 : 24) : 0
        let edge = bounds.width - inset - menuWidth
        more.isHidden = menuWidth == 0
        more.frame = NSRect(x:edge,y:0,width:menuWidth,height:22)
        apply.frame = NSRect(x:edge-actionWidth,y:0,width:actionWidth,height:22)
        field.frame = NSRect(x:inset,y:3,width:max(1,edge-actionWidth-5),height:19)
        caption.frame = NSRect(x:inset,y:23,width:bounds.width-4,height:18)
    }
    override func viewWillMove(toWindow newWindow:NSWindow?) {
        if let outsideClick { NSEvent.removeMonitor(outsideClick); self.outsideClick = nil }
        super.viewWillMove(toWindow:newWindow)
        if newWindow != nil {
            outsideClick = NSEvent.addLocalMonitorForEvents(matching:[.leftMouseDown,.rightMouseDown]) { [weak self] event in
                guard let self, let window = self.window, event.window === window else { return event }
                // The new line can move a small picture out from under the
                // second click. Dispatch the original double click to the image.
                if self.isPreviewClick(event), let media = self.media, media.loaded != nil {
                    self.firstClick = nil
                    media.imageCaption.finishEditing()
                    media.preview(1)
                    return nil
                }
                self.firstClick = nil
                if !self.bounds.contains(self.convert(event.locationInWindow,from:nil)) {
                    if let image = self.media, event.type == .leftMouseDown,
                       image.referenceRect.contains(image.convert(event.locationInWindow,from:nil)) ||
                       image.imageCaption.bounds.contains(image.imageCaption.convert(event.locationInWindow,from:nil)) { return event }
                    self.closeBar()
                }
                return event
            }
        }
    }
    func isPreviewClick(_ event:NSEvent) -> Bool {
        guard let firstClick, event.type == .leftMouseDown, event.clickCount == 2,
              abs(event.timestamp - openedAt) <= NSEvent.doubleClickInterval + 0.05 else { return false }
        return hypot(event.locationInWindow.x - firstClick.x, event.locationInWindow.y - firstClick.y) <= 5
    }
    private func closeBar() {
        if reader?.imageReferenceBar === self { reader?.dismissImageReference() }
    }
    @objc private func actions() {
        guard let media else { return }
        let menu = media.imageMenu()
        let copy = NSMenuItem(title:embedded ? "复制建议写法" : "复制图片引用",
                              action:#selector(copyReference),keyEquivalent:"")
        copy.target = self
        copy.isEnabled = original != nil
        menu.insertItem(copy,at:0)
        menu.popUp(positioning:nil,at:NSPoint(x:0,y:more.bounds.maxY),in:more)
    }
    @objc private func copyReference() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(field.stringValue, forType:.string)
    }
    func controlTextDidChange(_ obj:Notification) {
        guard !caption.isHidden else { return }
        caption.isHidden = true
        showLocation()
        reader?.layoutReferenceRow()
    }
    func control(_ control:NSControl,textView:NSTextView,doCommandBy command:Selector) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        if command == #selector(NSResponder.cancelOperation(_:)) { closeBar(); return true }
        if command == #selector(NSResponder.insertNewline(_:)) {
            if !embedded && editable { commit() }
            return true
        }
        return false
    }
    @objc func commit() {
        guard let media, let reader, editable, original != nil,
              (field.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
        if !embedded, field.stringValue == original { closeBar(); return }
        do { try reader.applyImageReference(media,value:field.stringValue) }
        catch {
            caption.stringValue = error.localizedDescription
            caption.toolTip = caption.stringValue
            caption.isHidden = false
            reader.layoutReferenceRow()
        }
    }
}

extension NativeReaderView {
    func dismissImageReference() {
        guard let bar = imageReferenceBar else { return }
        imageReferenceBar = nil
        if let label = bar.media?.imageCaption, label.isEditing, !label.composing {
            if applying { label.cancelEditing() } else { label.finishEditing() }
        }
        if let editor = bar.field.currentEditor(), window?.firstResponder === editor {
            window?.makeFirstResponder(nil)
        }
        bar.removeFromSuperview()
        // Leave the current mouse event's text positions intact. Only collapse
        // the space once the click or text-storage edit has completed.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.imageReferenceBar == nil else { return }
            self.layoutReferenceRow()
        }
    }
    func layoutReferenceRow() {
        let rows = blocks.filter { $0.referenceHeight > 0 || ownsReferenceBar($0) }
        guard !rows.isEmpty else { return }
        storage.beginEditing()
        for block in rows { reserve(block,force:false) }
        storage.endEditing()
        positionBlocks(visibleOnly:true)
        scheduleBlockLayout(visibleOnly:true)
    }
    func showImageReference(for media:NativeMediaView, at point:NSPoint) {
        guard !composing, !media.source.isVideo, media.superview === text,
              blocks.contains(where:{ $0.view === media }) else { return }
        if imageReferenceBar?.media !== media {
            dismissExtraction()
            dismissImageReference()
            let bar = ImageReferenceBar(reader:self,media:media,at:point)
            imageReferenceBar = bar
            text.addSubview(bar)
        }
        // The reference stays available above the picture. Only the caption
        // receives keyboard focus, so typing never replaces a URL.
        if editable && media.isEditable { media.imageCaption.beginEditing() }
        layoutReferenceRow()
        if !media.imageCaption.isEditing, let bar = imageReferenceBar, !bar.frame.isEmpty {
            text.scrollToVisible(bar.frame.insetBy(dx:0,dy:-3))
        }
    }
    func applyImageReference(_ media:NativeMediaView,value:String) throws {
        guard editable, media.isEditable, !composing, media.path == path,
              let block = blocks.first(where:{ $0.view === media }),
              NSMaxRange(block.range) <= storage.length, source.substring(with:block.range) == media.raw else {
            throw Failure("图片或正文已变化，请重新选择。")
        }
        let reference = media.source
        var replacement = try reference.validatedImageReference(value,model:model,path:path,loaded:media.loaded)
        guard replacement != media.raw else { dismissImageReference(); return }
        guard ensureDraft(), let draft, !draft.needsReview, draft.mode != .title,
              draft.text == storage.string else { throw Failure("正文有冲突，请先处理后再修改图片。") }
        if reference.isEmbeddedImage {
            replacement = try reference.validatedImageReference(value,model:model,path:path,loaded:media.loaded,materialize:true)
        }
        dismissImageReference()
        changingBlock = true
        defer { changingBlock = false }
        replace(block.range,with:replacement)
        window?.makeFirstResponder(text)
    }
}
