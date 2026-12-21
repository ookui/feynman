import AppKit
import AVKit
import ImageIO
import UniformTypeIdentifiers

/// Original Markdown remains the storage format. Changing alignment or width
/// only edits the layout suffix, preserving the spelling of the destination.
struct NativeMediaSource {
    let content: String
    let suffix: String
    let src: String?
    let title: String
    let width: CGFloat?
    let alignment: String?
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

    private static let layout = try! NSRegularExpression(pattern: #"(?:\{width=([1-9]\d{0,4})\})?(?:\{align=(left|center|right)\})?$"#)
    private static let markdown = try! NSRegularExpression(pattern: #"^!\[((?:\\.|[^\]\\])*)\]\(\s*(?:<([^>]+)>|((?:\\.|[^\\\s])+?))(?:\s+[\"'(].*[\"')])?\s*\)$"#)
    private static let attribute = try! NSRegularExpression(pattern: #"(?i)\s(src|alt|width|align)\s*=\s*(?:\"([^\"]*)\"|'([^']*)'|([^\s>]+))"#)
    private static let svgTitle = try! NSRegularExpression(pattern: #"(?i)<title\b[^>]*>([^<]*)</title>"#)
    private static func entities(_ s: String) -> String {
        s.replacingOccurrences(of:"&quot;",with:"\"").replacingOccurrences(of:"&#39;",with:"'")
            .replacingOccurrences(of:"&lt;",with:"<").replacingOccurrences(of:"&gt;",with:">")
            .replacingOccurrences(of:"&amp;",with:"&")
    }
    init(_ raw: String) {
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
        let tag = content.prefix(6).lowercased()
        inlineSVG = tag.hasPrefix("<svg")
        isVideo = tag == "<video"
        var html = [String:String]()
        if inlineSVG {
            let match = Self.svgTitle.firstMatch(in:text as String,range:main)
            title = Self.entities(group(match,1) ?? "SVG")
            src = nil
        } else if tag.hasPrefix("![") {
            let match = Self.markdown.firstMatch(in:text as String,range:main)
            func unescape(_ value: String) -> String {
                value.replacingOccurrences(of:#"\\([\[\]\\()])"#,with:"$1",options:.regularExpression)
            }
            title = unescape(group(match,1) ?? "")
            src = (group(match,2) ?? group(match,3)).map(unescape)
        } else {
            for match in Self.attribute.matches(in:text as String,range:main) {
                if let key = group(match,1)?.lowercased(), html[key] == nil,
                   let value = group(match,2) ?? group(match,3) ?? group(match,4) { html[key] = Self.entities(value) }
            }
            title = html["alt"] ?? ""
            src = html["src"]
        }
        let widthValue = (group(layout,1) ?? html["width"]).flatMap(Int.init)
        width = widthValue.flatMap { 1...99999 ~= $0 ? CGFloat($0) : nil }
        alignment = group(layout,2) ?? html["align"]
    }
    func withLayout(width: CGFloat?, alignment: String?) -> String {
        content + (width.map { "{width=\(Int(max(1,min(99999,$0.rounded()))))}" } ?? "")
                + (alignment.map { "{align=\($0)}" } ?? "")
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

    /// Decode away from the main actor. The on-disk cache key includes file
    /// metadata. Remote images use URLSession's HTTP caching semantics instead.
    static func load(_ source: NativeMediaSource, url: URL?) async throws -> NativeMediaImage {
        let key: NSString?
        if let url {
            if url.isFileURL {
                let values = try url.resourceValues(forKeys:[.contentModificationDateKey,.fileSizeKey])
                key = "\(url.absoluteString) \(values.contentModificationDate?.timeIntervalSinceReferenceDate ?? 0) \(values.fileSize ?? 0)" as NSString
            } else { key = nil }
        } else { key = source.content as NSString }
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
    let source: NativeMediaSource
    let raw: String
    var sourceRange = NSRange(location:NSNotFound,length:0)
    var isEditable = false
    var onHeightChange: (() -> Void)?
    var onChange: ((String) -> Void)?
    var onEditSource: (() -> Void)?
    private(set) var sourceURL: URL?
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
    private var drag: (x:CGFloat,width:CGFloat)?
    private var resized: CGFloat?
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
        do {
            sourceURL = try source.resolve(in:model,path:path)
            if source.isVideo, let url = sourceURL { preparePlayer(url); return }
            loading = Task { [weak self, source, sourceURL] in
                do {
                    let loaded = try await NativeMediaImage.load(source,url:sourceURL)
                    guard !Task.isCancelled, let self else { return }
                    self.loaded = loaded
                    self.picture.image = loaded.image
                    self.status.isHidden = true
                    self.updateSize(loaded.image.size)
                    self.refreshAnimation()
                    self.reader?.imageReferenceBar?.didLoad(self)
                } catch { self?.showError(error) }
            }
        } catch { showError(error) }
    }
    required init?(coder:NSCoder) { fatalError() }
    deinit { loading?.cancel(); animating?.cancel() }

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

    private func size(for width:CGFloat) -> NSSize {
        let w = min(max(1,width),resized ?? source.width ?? natural.width)
        return NSSize(width:w,height:min(50000,max(1,ceil(w * natural.height / natural.width))))
    }
    func height(for width: CGFloat) -> CGFloat {
        max(24,size(for:width).height)
    }
    override func layout() {
        super.layout()
        let display = size(for:bounds.width)
        let x: CGFloat
        switch source.alignment {
        case "right": x = bounds.width-display.width
        case "center": x = (bounds.width-display.width)/2
        default: x = 0
        }
        let area = NSRect(origin:NSPoint(x:x,y:bounds.height-display.height),size:display)
        picture.frame = area
        playerView?.frame = area
        status.frame = NSRect(x:0,y:max(0,bounds.midY-10),width:bounds.width,height:20)
        window?.invalidateCursorRects(for:self)
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            playerView?.player?.pause()
            imagePreview?.close()
            imagePreview = nil
        }
        refreshAnimation()
    }
    private func refreshAnimation() {
        animating?.cancel()
        guard window != nil, let loaded, loaded.animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        animating = Task { [weak self] in
            var animator: NativeMediaSVG?
            let start = ProcessInfo.processInfo.systemUptime
            while !Task.isCancelled {
                let visible = self?.window?.occlusionState.contains(.visible) == true && self?.visibleRect.isEmpty == false
                if visible {
                    if animator == nil { animator = try? await loaded.makeAnimation() }
                    guard let animation = animator else { return }
                    let time = ProcessInfo.processInfo.systemUptime - start
                    guard let image = await animation.frame(at:time), !Task.isCancelled else { return }
                    self?.picture.image = image
                }
                do { try await Task.sleep(for:.milliseconds(visible ? 66 : 350)) } catch { return }
            }
        }
    }

    override func hitTest(_ point:NSPoint) -> NSView? {
        guard let target = super.hitTest(point) else { return nil }
        return playerView == nil ? self : target
    }
    override func menu(for event:NSEvent) -> NSMenu? {
        if source.isVideo { return super.menu(for:event) }
        return imageMenu()
    }
    private var grip: NSRect {
        let frame = picture.frame
        let left = source.alignment == "right"
        let handle = min(8, frame.width/4)
        return NSRect(x:left ? frame.minX : frame.maxX-handle,y:frame.minY,width:handle,height:frame.height)
    }
    override func resetCursorRects() {
        super.resetCursorRects()
        if !source.isVideo { addCursorRect(referenceRect, cursor:.arrow) }
        if isEditable && loaded != nil { addCursorRect(grip,cursor:.resizeLeftRight) }
    }
    private var reader: NativeReaderView? { (superview as? NativeNoteText)?.owner }
    var referenceRect: NSRect { loaded == nil ? bounds : picture.frame }
    enum ImageClick { case ignore, reference, resize, preview }

    // A missing image must remain selectable so the user can fix its path.
    func imageClick(count:Int, at point:NSPoint) -> ImageClick {
        guard !source.isVideo, referenceRect.contains(point) else { return .ignore }
        if count == 2, loaded != nil { return .preview }
        guard count == 1 else { return .ignore }
        return isEditable && loaded != nil && grip.contains(point) ? .resize : .reference
    }
    override func mouseDown(with event:NSEvent) {
        drag = nil
        let point = convert(event.locationInWindow,from:nil)
        switch imageClick(count:event.clickCount,at:point) {
        case .ignore:
            if event.clickCount == 1 { reader?.dismissImageReference() }
        case .reference: reader?.showImageReference(for:self, at:point)
        case .preview: preview(1)
        case .resize:
            reader?.dismissImageReference()
            drag = (point.x,picture.frame.width)
        }
    }
    override func mouseDragged(with event:NSEvent) {
        guard let drag else { return }
        let delta = convert(event.locationInWindow,from:nil).x - drag.x
        let factor: CGFloat = source.alignment == "right" ? -1 : (source.alignment == "center" ? 2 : 1)
        resized = min(bounds.width,max(24,drag.width+factor*delta))
        needsLayout = true
        onHeightChange?()
    }
    override func mouseUp(with event:NSEvent) {
        defer { drag = nil }
        guard let drag, isEditable else { return }
        guard let resized, abs(resized - drag.width) >= 0.5 else {
            reader?.showImageReference(for:self, at:convert(event.locationInWindow,from:nil))
            return
        }
        onChange?(source.withLayout(width:resized,alignment:source.alignment))
    }
    func preview(_ scale:CGFloat?) {
        guard let window, let loaded else { return }
        imagePreview?.close()
        imagePreview = ReaderImagePanel(image:loaded.image,title:source.title,scale:scale,owner:window)
    }
}
