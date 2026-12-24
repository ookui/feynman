import AppKit
import AVKit
import ImageIO
import UniformTypeIdentifiers

/// Original Markdown remains the storage format. Changing alignment or width
/// only edits the layout suffix, preserving the spelling of the destination.
struct NativeMediaSource {
    let content: String
    let suffix: String
    let layoutSuffix: String
    let metadataSuffix: String
    let metadata: ImageMetadata
    let suffixRange: NSRange
    private let original: String
    let src: String?
    let srcRange: NSRange?
    let title: String
    let width: CGFloat?
    let alignment: String?
    let layoutAlignment: String?
    let isVideo: Bool
    let inlineSVG: Bool

    var declaresSVG: Bool {
        if inlineSVG { return true }
        guard let src else { return false }
        if src.prefix(14).lowercased() == "data:image/svg" { return true }
        let path = src.prefix { $0 != "?" && $0 != "#" }
        let ext = ((path.removingPercentEncoding ?? String(path)) as NSString).pathExtension.lowercased()
        return ext == "svg" || ext == "svgz"
    }

    private static let layout = try! NSRegularExpression(pattern:
        #"(?:\{width=([1-9]\d{0,4})\})?(?:\{align=(left|center|right)\})?(\#(ImageMetadata.pattern))?$"#)
    private static let markdown = try! NSRegularExpression(pattern: #"^!\[((?:\\.|[^\]\\])*)\]\(\s*(?:<([^>]+)>|((?:\\.|[^\\\s])+?))(?:\s+[\"'(].*[\"')])?\s*\)$"#)
    private static let attribute = try! NSRegularExpression(pattern: #"(?i)\s(src|alt|width|align)\s*=\s*(?:\"([^\"]*)\"|'([^']*)'|([^\s>]+))"#)
    private static let svgTitle = try! NSRegularExpression(pattern: #"(?i)<title\b[^>]*>([^<]*)</title>"#)
    private static func entities(_ s: String) -> String {
        s.replacingOccurrences(of:"&quot;",with:"\"").replacingOccurrences(of:"&#39;",with:"'")
            .replacingOccurrences(of:"&lt;",with:"<").replacingOccurrences(of:"&gt;",with:">")
            .replacingOccurrences(of:"&amp;",with:"&")
    }
    init(_ raw: String) {
        original = raw
        let text = raw.trimmingCharacters(in:.whitespacesAndNewlines) as NSString
        let full = NSRange(location:0,length:text.length)
        func group(_ result: NSTextCheckingResult?, _ i: Int) -> String? {
            guard let r = result?.range(at:i), r.location != NSNotFound else { return nil }
            return text.substring(with:r)
        }
        let layout = Self.layout.firstMatch(in:text as String,range:full)
        let main = NSRange(location:0,length:layout?.range.location ?? full.length)
        content = text.substring(with:main)
        suffix = text.substring(from:main.length)
        metadataSuffix = group(layout,3) ?? ""
        metadata = metadataSuffix.isEmpty ? ImageMetadata() : ImageMetadata.decode(metadataSuffix)
        layoutSuffix = String(suffix.dropLast(metadataSuffix.count))
        let first = (raw as NSString).rangeOfCharacter(from:.whitespacesAndNewlines.inverted).location
        let leading = first == NSNotFound ? 0 : first
        suffixRange = NSRange(location:leading + main.length,
                              length:full.length - main.length)
        func address(_ match: NSTextCheckingResult?) -> NSRange? {
            guard let match else { return nil }
            for i in 2..<match.numberOfRanges {
                let span = match.range(at:i)
                if span.location != NSNotFound { return NSRange(location:leading + span.location,length:span.length) }
            }
            return nil
        }
        let tag = content.prefix(6).lowercased()
        inlineSVG = tag.hasPrefix("<svg")
        isVideo = tag == "<video"
        var html = [String:String]()
        if inlineSVG {
            let match = Self.svgTitle.firstMatch(in:text as String,range:main)
            title = Self.entities(group(match,1) ?? "SVG")
            src = nil
            srcRange = nil
        } else if tag.hasPrefix("![") {
            let match = Self.markdown.firstMatch(in:text as String,range:main)
            func unescape(_ value: String) -> String {
                value.replacingOccurrences(of:#"\\([\[\]\\()])"#,with:"$1",options:.regularExpression)
            }
            title = unescape(group(match,1) ?? "")
            src = (group(match,2) ?? group(match,3)).map(unescape)
            srcRange = address(match)
        } else {
            var location: NSRange?
            for match in Self.attribute.matches(in:text as String,range:main) {
                if let key = group(match,1)?.lowercased(), html[key] == nil,
                   let value = group(match,2) ?? group(match,3) ?? group(match,4) {
                    html[key] = Self.entities(value)
                    if key == "src" { location = address(match) }
                }
            }
            title = html["alt"] ?? ""
            src = html["src"]
            srcRange = location
        }
        let widthValue = (group(layout,1) ?? html["width"]).flatMap(Int.init)
        width = widthValue.flatMap { 1...99999 ~= $0 ? CGFloat($0) : nil }
        layoutAlignment = group(layout,2)
        alignment = layoutAlignment ?? html["align"]?.lowercased()
    }
    func withLayout(width: CGFloat?, alignment: String?) -> String {
        let layout = (width.map { "{width=\(Int(max(1,min(99999,$0.rounded()))))}" } ?? "")
                   + (alignment.map { "{align=\($0)}" } ?? "")
        return replacingSuffix(layout + metadataSuffix)
    }
    func withMetadata(_ new: ImageMetadata) -> String {
        replacingSuffix(layoutSuffix + new.suffix)
    }
    func replacingSuffix(_ layout: String) -> String {
        (original as NSString).replacingCharacters(in:suffixRange,with:layout)
    }

    /// Only relative references may resolve to a local file. Check the final
    /// canonical URL so encoded separators or a symlink cannot bypass the root.
    @MainActor func resolve(in model: Workspace, path: String) throws -> URL? {
        if inlineSVG { return nil }
        guard let src, !src.isEmpty else { throw Failure("图片或视频地址无效。") }
        if !isVideo, src.prefix(11).lowercased() == "data:image/" { return nil }
        if let request = URL(string:src), ["http","https"].contains(request.scheme?.lowercased() ?? ""),
           request.host?.isEmpty == false { return request }
        guard let relative = src.removingPercentEncoding,
              !relative.hasPrefix("/"), !relative.contains("\0"), URL(string:relative)?.scheme == nil else {
            throw Failure("图片或视频路径无效。")
        }
        let directory = try model.documentURL(path).deletingLastPathComponent()
        let url = directory.appendingPathComponent(relative).standardizedFileURL.resolvingSymlinksInPath()
        let key = try model.documentKey(for:url)
        if key.hasPrefix("lakehouse:"), !path.hasPrefix("lakehouse:") { throw Failure("媒体超出工作目录。") }
        if isVideo {
            guard NoteVideo.mime(url.pathExtension) != nil else { throw Failure("视频格式无效。") }
        } else if !NativeMediaImage.knownExtensions.contains(url.pathExtension.lowercased()),
                  UTType(filenameExtension:url.pathExtension)?.conforms(to:.image) != true {
            throw Failure("图片格式无效。")
        }
        return url
    }
}

final class NativeMediaImage {
    // Recognition of common formats should not depend on Launch Services
    // being available. Verify the actual bytes independently with ImageIO.
    static let knownExtensions: Set<String> = ["svg","png","jpeg","jpg","gif","heic","heif","webp","avif","tif","tiff","bmp"]
    private static let bitmapTypes: Set<String> = ["public.png","public.jpeg","com.compuserve.gif","public.heic",
                                                  "public.heif","org.webmproject.webp","public.avif","public.tiff","com.microsoft.bmp"]
    let data: Data
    let image: NSImage
    let svg: Bool
    let animated: Bool
    private static let cache: NSCache<NSString,NativeMediaImage> = {
        let c = NSCache<NSString,NativeMediaImage>()
        c.countLimit = 96
        c.totalCostLimit = 96 * 1024 * 1024
        return c
    }()

    /// Finished stills survive scrolling and page changes within a fixed budget.
    private static let stills: NSCache<NSString,CGImage> = {
        let c = NSCache<NSString,CGImage>()
        c.totalCostLimit = 160 * 1024 * 1024
        return c
    }()
    private let identity = UUID().uuidString

    private func stillKey(_ time: Double, _ size: SVGFrameRenderer.Size) -> NSString {
        "\(identity) \(time) \(size.width)x\(size.height)" as NSString
    }
    func cachedStill(at time: Double, size: SVGFrameRenderer.Size) -> CGImage? {
        Self.stills.object(forKey:stillKey(time,size))
    }
    func still(at time: Double, size: SVGFrameRenderer.Size) async -> CGImage? {
        if let ready = cachedStill(at:time,size:size) { return ready }
        guard let drawn = await NativeMediaSVG.still(data,at:time,size:size) else { return nil }
        Self.stills.setObject(drawn,forKey:stillKey(time,size),cost:drawn.bytesPerRow * drawn.height)
        return drawn
    }

    func makeAnimation() async throws -> NativeMediaSVG { try NativeMediaSVG(data:data) }

    private init(_ bytes: Data) throws {
        // ImageIO may return a source with a nil UTI for an SVG that
        // AppKit can draw. Verify XML and root element before decoding it.
        if bytes.prefix(8192).range(of:Data("<svg".utf8)) != nil {
            svg = true
        } else {
            guard let decoder = CGImageSourceCreateWithData(bytes as CFData,nil),
                  let identifier = CGImageSourceGetType(decoder) as String?,
                  Self.bitmapTypes.contains(identifier) || UTType(identifier)?.conforms(to:.image) == true else {
                throw Failure("无法识别图片格式。")
            }
            svg = UTType(identifier)?.conforms(to:.svg) == true
        }
        data = bytes
        let input: Data
        if svg {
            input = try NativeMediaSVG.presentationData(bytes)
            animated = input.range(of:Data("<animate".utf8)) != nil
        } else {
            input = bytes
            animated = false
        }
        guard let decoded = NSImage(data:input), decoded.size.width.isFinite, decoded.size.height.isFinite,
              decoded.size.width > 0, decoded.size.height > 0 else { throw Failure("无法读取图片。") }
        image = decoded
    }

    private static func cacheKey(_ source: NativeMediaSource, url: URL?) throws -> NSString? {
        guard let url else { return source.content as NSString }
        guard url.isFileURL else { return nil }
        let values = try url.resourceValues(forKeys:[.contentModificationDateKey,.fileSizeKey])
        return "\(url.absoluteString) \(values.contentModificationDate?.timeIntervalSinceReferenceDate ?? 0) \(values.fileSize ?? 0)" as NSString
    }

    /// An unchanged picture from an earlier visit needs no loading state.
    static func cached(_ source: NativeMediaSource, url: URL?) -> NativeMediaImage? {
        guard let key = try? cacheKey(source,url:url) else { return nil }
        return cache.object(forKey:key)
    }

    /// Decode away from the main actor. The on-disk cache key includes file
    /// metadata. Remote images use URLSession's HTTP caching semantics instead.
    static func load(_ source: NativeMediaSource, url: URL?) async throws -> NativeMediaImage {
        let key = try cacheKey(source,url:url)
        if let key, let item = cache.object(forKey:key) { return item }
        try Task.checkCancellation()
        let bytes: Data
        if let url {
            if url.isFileURL { bytes = try Data(contentsOf:url,options:.mappedIfSafe) }
            else {
                let (responseData,response) = try await URLSession.shared.data(from:url)
                guard let http = response as? HTTPURLResponse,(200..<300).contains(http.statusCode) else {
                    throw Failure("无法读取网络图片。")
                }
                bytes = responseData
            }
        } else if source.inlineSVG {
            bytes = Data(source.content.utf8)
        } else if let src = source.src, let comma = src.firstIndex(of:",") {
            let header = src[..<comma].lowercased()
            let payload = String(src[src.index(after:comma)...])
            if header.contains(";base64"), let data = Data(base64Encoded:payload,options:.ignoreUnknownCharacters) {
                bytes = data
            } else if header.hasPrefix("data:image/svg+xml"), let text = payload.removingPercentEncoding {
                bytes = Data(text.utf8)
            } else { throw Failure("无法读取内嵌图片。") }
        } else { throw Failure("缺少图片。") }
        try Task.checkCancellation()
        let result = try NativeMediaImage(bytes)
        if source.inlineSVG && !result.svg { throw Failure("SVG 格式无效。") }
        if let key {
            let pixels = Double(result.image.size.width) * Double(result.image.size.height)
            let cost = bytes.count + Int(min(100_000_000,pixels*4))
            if cost <= cache.totalCostLimit { cache.setObject(result,forKey:key,cost:cost) }
        }
        return result
    }
}

@MainActor final class NativeMediaView: NSView {
    let model: Workspace
    let path: String
    private(set) var source: NativeMediaSource
    private(set) var raw: String
    var sourceRange = NSRange(location:NSNotFound,length:0)
    var layoutRange: NSRange {
        NSRange(location:sourceRange.location + source.suffixRange.location,length:source.suffixRange.length)
    }
    var isEditable = false {
        didSet {
            guard isEditable != oldValue else { return }
            if !isEditable { endResize(); cancelImageDrag() }
            configureCaption()
            needsLayout = true
        }
    }
    var column: ImageColumn? {
        didSet {
            guard column != oldValue else { return }
            hideHandles()
            needsLayout = true
        }
    }
    var columnWidth: CGFloat { max(1,bounds.width - (column?.left ?? 0) - (column?.right ?? 0)) }
    let imageCaption = ImageCaptionView()
    private var imageDrag: ImageRowDrag?
    var onHeightChange: (() -> Void)?
    var onChange: ((String) -> Void)?
    var onEditSource: (() -> Void)?
    private(set) var sourceURL: URL?
    private(set) var originalFile: NoteImageFile.Identity?
    private(set) var loaded: NativeMediaImage?
    private let status = NSTextField(labelWithString:"正在载入…")
    private let picture = NSImageView()
    private var playerView: AVPlayerView?
    private var playerLooper: AVPlayerLooper?
    private var presentation: NSKeyValueObservation?
    private var playbackStatus: NSKeyValueObservation?
    private var imagePreview: ReaderImagePanel?
    private var loading: Task<Void,Never>?
    private var animating: Task<Void,Never>?
    private var playingSize: SVGFrameRenderer.Size?
    private var drawing: (size: SVGFrameRenderer.Size, task: Task<Void,Never>)?
    private var shownSize: SVGFrameRenderer.Size?
    private var preparedSize: SVGFrameRenderer.Size?
    private var playhead: Double = 0
    private var finished = false
    private var drag: ResizeDrag?
    private var edgeTracking: NSTrackingArea?
    private var handles: MediaResizeHandles?
    private var escapeMonitor: Any?
    private var natural = NSSize(width:320,height:48)

    init(raw: String, model: Workspace, path: String) {
        self.model = model
        self.raw = raw
        self.path = path
        source = NativeMediaSource(raw)
        super.init(frame:.zero)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        picture.imageScaling = .scaleProportionallyUpOrDown
        picture.isEditable = false
        picture.animates = true
        picture.setAccessibilityLabel(source.title)
        addSubview(picture)
        addSubview(status)
        if !source.isVideo {
            addSubview(imageCaption)
            imageCaption.canBeginEditing = { [weak self] in
                guard let self, self.isEditable, let reader = self.reader, !reader.composing,
                      reader.editable, !reader.applying, reader.draft?.needsReview != true else { return false }
                reader.currentCaption?.finishEditing()
                reader.currentCaption = self.imageCaption
                if reader.imageReferenceBar?.media !== self { reader.dismissImageReference() }
                reader.focusedTable = nil
                reader.setActiveLine(nil)
                return true
            }
            imageCaption.prepareInput = { [weak self] in
                guard let reader = self?.reader else { return false }
                return reader.ensureDraft() && reader.draft?.needsReview == false
            }
            imageCaption.onHeightChange = { [weak self] in self?.onHeightChange?() }
            imageCaption.onKeyboardExit = { [weak self] in
                guard let reader = self?.reader else { return }
                reader.dismissImageReference()
                reader.window?.makeFirstResponder(reader.text)
            }
            imageCaption.onCommit = { [weak self] caption in
                guard let self, self.isEditable else { return }
                let metadata = self.source.metadata.replacingCaption(caption)
                self.onChange?(self.source.withMetadata(metadata))
            }
            configureCaption()
        }
        do {
            sourceURL = try source.resolve(in:model,path:path)
            if source.isVideo, let url = sourceURL { preparePlayer(url); return }
            if let url = sourceURL, url.isFileURL {
                try model.noteImages.retainImage(at:url)
                originalFile = NoteImageFile.Identity(url)
            }
            if let ready = NativeMediaImage.cached(source,url:sourceURL) { present(ready); return }
            loading = Task { [weak self, source, sourceURL] in
                do {
                    let loaded = try await NativeMediaImage.load(source,url:sourceURL)
                    guard !Task.isCancelled, let self else { return }
                    self.present(loaded)
                } catch { self?.showError(error) }
            }
        } catch { showError(error) }
    }
    required init?(coder:NSCoder) { fatalError() }
    deinit {
        loading?.cancel()
        animating?.cancel()
        drawing?.task.cancel()
        NotificationCenter.default.removeObserver(self)
    }

    private func present(_ loaded: NativeMediaImage) {
        self.loaded = loaded
        if loaded.svg {
            // SVG-backed NSImages are lazy and would rasterize on the main
            // thread each time they come into view. Show prepared bitmaps.
            picture.animates = false
            picture.wantsLayer = true
        } else { picture.image = loaded.image }
        needsLayout = true
        status.isHidden = true
        updateSize(loaded.image.size)
        refreshDrawing()
        reader?.imageReferenceBar?.didLoad(self)
    }

    private func showError(_ error:Error) {
        status.isHidden = false
        // An XML decoder error can contain excerpts of the original drawing.
        let detail = source.declaresSVG ? "无法显示 SVG 图像。" : error.localizedDescription
        status.stringValue = [source.title,detail].filter { !$0.isEmpty }.joined(separator:"  ")
        toolTip = status.stringValue
        needsLayout = true
    }

    private func preparePlayer(_ url:URL) {
        let item = AVPlayerItem(url:url)
        let player: AVPlayer
        if raw.range(of:#"(?i)\sloop[\s=>]"#,options:.regularExpression) != nil {
            let queue = AVQueuePlayer()
            playerLooper = AVPlayerLooper(player:queue,templateItem:item)
            player = queue
        } else { player = AVPlayer(playerItem:item) }
        player.isMuted = raw.range(of:#"(?i)\smuted[\s=>]"#,options:.regularExpression) != nil
        let view = AVPlayerView(frame:.zero)
        view.player = player
        view.controlsStyle = .floating
        view.showsFullScreenToggleButton = true
        view.videoGravity = .resizeAspect
        playerView = view
        natural = NSSize(width:800,height:450)
        addSubview(view,positioned:.below,relativeTo:status)
        status.isHidden = true
        let observed = player.currentItem ?? item
        presentation = observed.observe(\.presentationSize,options:[.initial,.new]) { [weak self] _, change in
            guard let size = change.newValue, size.width > 0, size.height > 0 else { return }
            Task { @MainActor in self?.updateSize(size) }
        }
        playbackStatus = observed.observe(\.status,options:[.initial,.new]) { [weak self] item,_ in
            if item.status == .failed {
                let error = item.error ?? Failure("视频无法播放。")
                Task { @MainActor in self?.showError(error) }
            }
        }
    }

    private func updateSize(_ size:NSSize) {
        guard natural != size, size.width > 0, size.height > 0, size.width.isFinite, size.height.isFinite else { return }
        natural = size
        needsLayout = true
        onHeightChange?()
    }

    private func size(for width:CGFloat, proposed:CGFloat? = nil) -> NSSize {
        let w = min(max(1,width),proposed ?? source.width ?? natural.width)
        return NSSize(width:w,height:min(50000,max(1,ceil(w * natural.height / natural.width))))
    }
    private func configureCaption() {
        guard !source.isVideo else { return }
        imageCaption.configure(caption:source.metadata.singleLine, editable:isEditable)
    }
    func columnPictureHeight(for width: CGFloat) -> CGFloat {
        max(24, size(for:width,proposed:width).height)
    }
    private func singleCaptionWidth(_ width: CGFloat) -> CGFloat {
        min(width,max(150,size(for:width).width))
    }
    func height(for width: CGFloat) -> CGFloat {
        max(24,size(for:width).height) + imageCaption.height
    }
    private func pictureRect(width: CGFloat? = nil) -> NSRect {
        if let column {
            let size = size(for:columnWidth, proposed:columnWidth)
            return NSRect(x:column.left,y:bounds.height - (column.pictureHeight + size.height)/2,
                          width:size.width,height:size.height)
        }
        let display = size(for:bounds.width,proposed:width)
        let x: CGFloat
        switch source.alignment {
        case "right": x = bounds.width-display.width
        case "center": x = (bounds.width-display.width)/2
        default: x = 0
        }
        return NSRect(origin:NSPoint(x:x,y:bounds.height-display.height),size:display)
    }
    override func layout() {
        super.layout()
        let area = pictureRect()
        if drag != nil, area != picture.frame { endResize() }
        let changed = picture.frame != area
        picture.frame = area
        if column != nil {
            picture.wantsLayer = true
            picture.layer?.cornerRadius = min(12,min(area.width,area.height) * 0.05)
            picture.layer?.masksToBounds = true
        } else if (picture.layer?.cornerRadius ?? 0) > 0 {
            picture.layer?.cornerRadius = 0
            picture.layer?.masksToBounds = false
        }
        let pictureHeight = column?.pictureHeight ?? max(24,area.height)
        if !source.isVideo {
            let w = column == nil ? singleCaptionWidth(bounds.width) : columnWidth
            let x = min(max(0,area.midX - w/2),max(0,bounds.width - w))
            let h = imageCaption.height
            imageCaption.frame = NSRect(x:x,y:bounds.height-pictureHeight-h,width:w,height:h)
        }
        handles?.frame = area
        if changed || (edgeTracking == nil) != grips.isEmpty { updateTrackingAreas() }
        playerView?.frame = area
        status.frame = NSRect(x:column?.left ?? 0,y:max(0,bounds.height-pictureHeight/2-10),width:columnWidth,height:20)
        window?.invalidateCursorRects(for:self)
        refreshDrawing()
    }
    override func setFrameOrigin(_ origin: NSPoint) {
        super.setFrameOrigin(origin)
        refreshDrawing()
    }
    override func viewDidEndLiveResize() { super.viewDidEndLiveResize(); refreshDrawing() }
    override func viewDidHide() { super.viewDidHide(); refreshDrawing() }
    override func viewDidUnhide() { super.viewDidUnhide(); refreshDrawing() }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); refreshDrawing() }
    @objc private func surroundingsChanged() { refreshDrawing() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        center.removeObserver(self)
        if let window {
            center.addObserver(self,selector:#selector(surroundingsChanged),name:NSWindow.didChangeOcclusionStateNotification,object:window)
            if let clip = enclosingScrollView?.contentView {
                clip.postsBoundsChangedNotifications = true
                center.addObserver(self,selector:#selector(surroundingsChanged),name:NSView.boundsDidChangeNotification,object:clip)
            }
        }
        if window == nil {
            cancelImageDrag()
            endResize()
            hideHandles()
            playerView?.player?.pause()
            imagePreview?.close()
            imagePreview = nil
        }
        refreshDrawing()
    }

    /// Distance from the viewport in screens. Zero means on screen.
    private var distance: CGFloat {
        guard !isHiddenOrHasHiddenAncestor else { return .infinity }
        guard let scroll = enclosingScrollView, let document = scroll.documentView else {
            return picture.visibleRect.isEmpty ? .infinity : 0
        }
        let viewport = scroll.documentVisibleRect
        let area = picture.convert(picture.bounds,to:document)
        guard viewport.height > 0 else { return .infinity }
        return max(0,area.minY-viewport.maxY,viewport.minY-area.maxY) / viewport.height
    }

    /// Driven by scrolling, layout and window changes. A still is prepared as
    /// soon as the page opens, so an SVG never has to appear from a blank area.
    /// Playback only runs on screen and leaves its last frame in place.
    private func refreshDrawing() {
        guard let loaded, loaded.svg else { return }
        guard let window, let size = SVGFrameRenderer.Size(points:picture.bounds.size,scale:window.backingScaleFactor,
                                                           still:!loaded.animated) else { stopPlayback(); return }
        if drag != nil || (inLiveResize && picture.image != nil) { stopPlayback(); return }
        let distance = self.distance
        let plays = loaded.animated && !finished && distance == 0 && window.occlusionState.contains(.visible) &&
            !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if distance > 4, picture.image != nil {
            // The shared cache keeps recent stills. A long note need not hold them all.
            picture.image = nil
            shownSize = nil
        }
        if picture.image == nil || (shownSize != size && !plays) { prepareStill(loaded,size:size,distance:distance) }
        if plays { play(loaded,size:size) } else { stopPlayback() }
    }

    private func prepareStill(_ loaded: NativeMediaImage, size: SVGFrameRenderer.Size, distance: CGFloat) {
        let time = finished ? playhead : 0
        if let ready = loaded.cachedStill(at:time,size:size) {
            if distance <= 4 { showStill(ready,size:size) }
            return
        }
        if let drawing, drawing.size == size {
            // Waiting at a higher priority also raises work already in progress.
            if distance <= 1 { Task(priority:.userInitiated) { await drawing.task.value } }
            return
        }
        // Prepare a distant image once. If the cache had to drop it again, wait until it is close.
        if distance > 4, preparedSize == size { return }
        preparedSize = size
        drawing?.task.cancel()
        let task = Task.detached(priority:distance <= 1 ? .userInitiated : .utility) { [weak self] in
            let image = await loaded.still(at:time,size:size)
            guard !Task.isCancelled else { return }
            await self?.finishStill(image,size:size)
        }
        drawing = (size,task)
    }
    private func finishStill(_ image: CGImage?, size: SVGFrameRenderer.Size) {
        guard drawing?.size == size else { return }
        drawing = nil
        guard picture.image == nil || (animating == nil && shownSize != size), distance <= 4 else { return }
        if let image { showStill(image,size:size) }
        else { picture.image = loaded?.image; shownSize = size }
    }
    private func showStill(_ image: CGImage, size: SVGFrameRenderer.Size) {
        guard let loaded else { return }
        picture.image = NSImage(cgImage:image,size:loaded.image.size)
        shownSize = size
        if !finished { playhead = 0 }
    }

    private func stopPlayback() {
        animating?.cancel()
        animating = nil
        playingSize = nil
    }
    private func play(_ loaded: NativeMediaImage, size: SVGFrameRenderer.Size) {
        guard animating == nil || playingSize != size else { return }
        stopPlayback()
        playingSize = size
        animating = Task(priority:.utility) { [weak self] in
            guard let animator = try? await loaded.makeAnimation() else { return }
            let clock = ProcessInfo.processInfo
            var last = clock.systemUptime
            while !Task.isCancelled {
                let now = clock.systemUptime
                let hold = (self?.reader?.animationHoldUntil ?? 0) - now
                var delay = hold
                if hold <= 0 {
                    // One outstanding frame per image. Time spent off screen or
                    // held back by scrolling does not advance the animation.
                    guard let time = self?.advancePlayhead(now-last) else { return }
                    let frame = await animator.render(at:time,size:size)
                    guard !Task.isCancelled, let self else { return }
                    if let bitmap = frame.image {
                        self.picture.image = NSImage(cgImage:bitmap,size:loaded.image.size)
                        self.shownSize = size
                    }
                    if frame.finished { self.finished = true; return }
                    delay = max(0.016,1.0/15 - (clock.systemUptime-now))
                }
                last = hold > 0 ? now + hold : now
                do { try await Task.sleep(for:.seconds(delay)) } catch { return }
            }
        }
    }
    private func advancePlayhead(_ elapsed: Double) -> Double {
        playhead += max(0,elapsed)
        return playhead
    }

    override func hitTest(_ point:NSPoint) -> NSView? {
        guard let target = super.hitTest(point) else { return nil }
        if target === imageCaption || target.isDescendant(of:imageCaption) { return target }
        return playerView == nil ? self : target
    }
    override func menu(for event:NSEvent) -> NSMenu? {
        if source.isVideo { return super.menu(for:event) }
        return imageMenu()
    }
    private var grips: [NSRect] {
        guard isEditable else { return [] }
        if let column {
            var edges: [NSRect] = []
            if column.left > 0 { edges.append(NSRect(x:0,y:0,width:column.left+8,height:bounds.height)) }
            if column.right > 0 { edges.append(NSRect(x:bounds.width-column.right-8,y:0,width:column.right+8,height:bounds.height)) }
            return edges
        }
        guard loaded != nil else { return [] }
        let frame = picture.frame
        let width = frame.width >= 24 ? min(12, frame.width / 3) : frame.width / 4
        let left = NSRect(x:frame.minX,y:frame.minY,width:width,height:frame.height)
        let right = NSRect(x:frame.maxX-width,y:frame.minY,width:width,height:frame.height)
        switch source.alignment {
        case "right": return [left]
        case "center": return [left,right]
        default: return [right]
        }
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        let frame = column == nil ? picture.frame : bounds
        if edgeTracking?.rect == frame, !grips.isEmpty { return }
        if let edgeTracking { removeTrackingArea(edgeTracking); self.edgeTracking = nil }
        guard !grips.isEmpty, !frame.isEmpty else { hideHandles(); return }
        let area = NSTrackingArea(rect:frame,options:[.mouseEnteredAndExited,.activeInKeyWindow],
                                  owner:self,userInfo:nil)
        edgeTracking = area
        addTrackingArea(area)
    }
    override func mouseEntered(with event:NSEvent) {
        guard event.trackingArea === edgeTracking, drag == nil, imageDrag == nil, !grips.isEmpty else { return }
        hideHandles()
        let bars = MediaResizeHandles(frame:picture.frame)
        bars.left = column.map { $0.left > 0 } ?? (source.alignment == "right" || source.alignment == "center")
        bars.right = column.map { $0.right > 0 } ?? (source.alignment != "right")
        addSubview(bars)
        handles = bars
    }
    override func mouseExited(with event:NSEvent) { hideHandles() }
    private func hideHandles() {
        handles?.removeFromSuperview()
        handles = nil
    }
    override func resetCursorRects() {
        super.resetCursorRects()
        if !source.isVideo { addCursorRect(referenceRect, cursor:isEditable ? .openHand : .arrow) }
        for grip in grips { addCursorRect(grip,cursor:.resizeLeftRight) }
    }
    var reader: NativeReaderView? { (superview as? NativeNoteText)?.owner }
    var referenceRect: NSRect {
        if let column { return NSRect(x:0,y:bounds.height-column.pictureHeight,width:bounds.width,height:column.pictureHeight) }
        if loaded != nil { return picture.frame }
        let h = min(bounds.height, max(24,picture.frame.height))
        return NSRect(x:0,y:bounds.height-h,width:bounds.width,height:h)
    }
    enum ImageClick { case ignore, reference, resize, preview }

    // A missing image must remain selectable so the user can fix its path.
    func imageClick(count:Int, at point:NSPoint) -> ImageClick {
        guard !source.isVideo, referenceRect.contains(point) else { return .ignore }
        if count == 2, loaded != nil { return .preview }
        guard count == 1 else { return .ignore }
        return grips.contains(where:{ $0.contains(point) }) ? .resize : .reference
    }

    private struct ResizeDrag {
        let start: NSPoint
        let width: CGFloat
        let factor: CGFloat
        var moved = false
        var preview: MediaResizePreview?
    }
    override func mouseDown(with event:NSEvent) {
        endResize()
        cancelImageDrag()
        let point = convert(event.locationInWindow,from:nil)
        switch imageClick(count:event.clickCount,at:point) {
        case .ignore:
            if event.clickCount == 1 { reader?.dismissImageReference() }
        case .reference:
            if isEditable, let reader {
                imageDrag = ImageRowDrag(reader:reader, image:self, event:event, edge:nil)
            } else { reader?.showImageReference(for:self, at:point) }
        case .preview: preview(1)
        case .resize:
            if column != nil, let reader {
                imageDrag = ImageRowDrag(reader:reader, image:self, event:event, edge:point.x < bounds.midX)
                return
            }
            let sign: CGFloat = point.x < picture.frame.midX ? -1 : 1
            drag = ResizeDrag(start:event.locationInWindow,width:picture.frame.width,
                              factor:sign * (source.alignment == "center" ? 2 : 1))
            escapeMonitor = NSEvent.addLocalMonitorForEvents(matching:.keyDown) { [weak self] key in
                guard let self, key.keyCode == 53, key.window === self.window else { return key }
                self.endResize()
                return nil
            }
        }
    }
    private func resizeWidth(at point:NSPoint) -> CGFloat? {
        guard let drag else { return nil }
        let delta = point.x - drag.start.x
        guard drag.moved || hypot(delta,point.y - drag.start.y) >= 2 else { return nil }
        self.drag?.moved = true
        return min(bounds.width,max(min(24,drag.width),(drag.width + drag.factor * delta).rounded()))
    }
    override func mouseDragged(with event:NSEvent) {
        if let imageDrag {
            hideHandles()
            imageDrag.update(event, thumbnail:picture.image)
            return
        }
        guard let width = resizeWidth(at:event.locationInWindow), let drag,
              let container = superview, let image = picture.image ?? loaded?.image else { return }
        let frame = convert(pictureRect(width:width),to:container)
        if let preview = drag.preview {
            if preview.frame != frame { preview.frame = frame }
        } else if width != drag.width {
            // A sibling can grow below our reserved paragraph without clipping.
            // Keep TextKit and the original vector view untouched until release.
            let preview = MediaResizePreview(image:image,area:frame,available:bounds.width,scale:window?.backingScaleFactor ?? 1)
            self.drag?.preview = preview
            hideHandles()
            picture.isHidden = true
            container.addSubview(preview,positioned:.above,relativeTo:nil)
        }
        NSCursor.resizeLeftRight.set()
    }
    func cancelImageDrag() {
        imageDrag?.end()
        imageDrag = nil
    }
    private func endResize() {
        guard let drag else { return }
        self.drag = nil
        if let monitor = escapeMonitor { NSEvent.removeMonitor(monitor); escapeMonitor = nil }
        drag.preview?.removeFromSuperview()
        picture.isHidden = false
        window?.invalidateCursorRects(for:self)
        refreshDrawing()
    }
    override func mouseUp(with event:NSEvent) {
        if let gesture = imageDrag {
            imageDrag = nil
            gesture.finish(event)
            return
        }
        guard let drag, isEditable else { return }
        let width = resizeWidth(at:event.locationInWindow)
        endResize()
        guard let width else {
            reader?.showImageReference(for:self, at:convert(event.locationInWindow,from:nil))
            return
        }
        guard abs(width - drag.width) >= 0.5 else { return }
        onChange?(source.withLayout(width:width,alignment:source.layoutAlignment))
    }

    // A layout edit never changes the image bytes, URL or animation timeline.
    func applyLayout(_ value: String, parsed: NativeMediaSource) {
        cancelImageDrag()
        endResize()
        hideHandles()
        raw = value
        source = parsed
        configureCaption()
        needsLayout = true
    }
    func preview(_ scale:CGFloat?) {
        guard let window, let loaded else { return }
        imagePreview?.close()
        imagePreview = ReaderImagePanel(image:loaded.image,title:source.title,scale:scale,owner:window)
    }
}
