import AppKit
import NoteCore

/// Render the common declarative SVG animations found in research notes
/// without running scripts or loading resources from the document. Each
/// animated view owns its XML tree. Static images go straight to ImageIO.
actor NativeMediaSVG {
    private let document: XMLDocument
    private let animations: [Animation]
    private var completed = false
    private var renderer: SVGFrameRenderer?
    private var lastSize: SVGFrameRenderer.Size?
    private var previous: [String?] = []

    private static func xml(_ bytes: Data) throws -> XMLDocument {
        guard !bytes.isEmpty, bytes.range(of:Data("<!ENTITY".utf8)) == nil else { throw Failure("无效 SVG。") }
        let document = try XMLDocument(data:bytes,options:.nodeLoadExternalEntitiesNever)
        guard let root = document.rootElement(), root.localName == "svg" else { throw Failure("无效 SVG 图像。") }
        document.dtd = nil
        if root.namespace(forPrefix:"") == nil {
            root.addNamespace(XMLNode.namespace(withName:"",stringValue:"http://www.w3.org/2000/svg") as! XMLNode)
        }
        return document
    }

    static func presentationData(_ data:Data) throws -> Data {
        let document = try xml(data)
        // Never hand scripts, remote references or a local file path to the decoder.
        for element in try document.nodes(forXPath:"//*").compactMap({$0 as? XMLElement}) {
            let tag = element.localName?.lowercased()
            if ["script","foreignobject"].contains(tag) { element.detach(); continue }
            if tag == "style", let style = element.stringValue, unsafeStyle(style) { element.detach(); continue }
            for attr in element.attributes ?? [] {
                guard let name = attr.localName?.lowercased(), let raw = attr.stringValue else { continue }
                let value = raw.trimmingCharacters(in:.whitespacesAndNewlines).lowercased()
                if name.hasPrefix("on") || name == "base" || unsafeStyle(value) ||
                    (name == "href" && !value.hasPrefix("#") && !value.hasPrefix("data:image/")) {
                    attr.detach()
                }
            }
        }
        guard let root = document.rootElement() else { throw Failure("无法解析 SVG。") }
        settlePaint(root,color:"black",fill:"black")
        return Data(root.xmlString(options:.nodeCompactEmptyElement).utf8)
    }

    /// CoreSVG only applies font fallback correctly to text with a literal
    /// fill. For currentColor or a paint server it draws the fallback font's
    /// glyph numbers with the first font, turning Chinese into unrelated
    /// symbols or blanks. Resolve currentColor as a browser would, and name a
    /// Chinese font directly where the fill has to remain a gradient.
    private static let currentColor = try! NSRegularExpression(pattern:#"(?i)(?<![\w-])currentcolor(?![\w-])"#)
    private static let paintAttributes: Set<String> = [
        "fill","stroke","stop-color","flood-color","lighting-color","color","style","values","from","to","by"
    ]
    private static func settlePaint(_ element:XMLElement,color inherited:String,fill inheritedFill:String) {
        func declared(_ key:String) -> String? {
            for rule in (element.attribute(forName:"style")?.stringValue ?? "").split(separator:";").reversed() {
                let pair = rule.split(separator:":",maxSplits:1).map { $0.trimmingCharacters(in:.whitespacesAndNewlines) }
                if pair.count == 2, pair[0].lowercased() == key {
                    return pair[1].replacingOccurrences(of:#"(?i)\s*!important$"#,with:"",options:.regularExpression)
                }
            }
            return element.attribute(forName:key)?.stringValue?.trimmingCharacters(in:.whitespacesAndNewlines)
        }
        var color = inherited
        if let value = declared("color"), !value.isEmpty, !value.lowercased().contains("var("),
           !["currentcolor","inherit","initial","unset","revert"].contains(value.lowercased()) { color = value }
        func settle(_ value:String) -> String {
            currentColor.stringByReplacingMatches(in:value,range:NSRange(location:0,length:(value as NSString).length),
                                                  withTemplate:NSRegularExpression.escapedTemplate(for:color))
        }
        for attribute in element.attributes ?? [] {
            guard let name = attribute.localName?.lowercased(), paintAttributes.contains(name),
                  let value = attribute.stringValue else { continue }
            let settled = settle(value)
            if settled != value { attribute.stringValue = settled }
        }
        if element.localName == "style", let rules = element.stringValue {
            let settled = settle(rules)
            if settled != rules { element.stringValue = settled }
        }
        var fill = inheritedFill
        if let value = declared("fill"), value.lowercased() != "inherit" { fill = value }
        if element.localName == "text", fill.range(of:#"(?i)(?:url|var)\("#,options:.regularExpression) != nil,
           element.stringValue?.range(of:#"[\u2E80-\u9FFF\uAC00-\uD7AF\uF900-\uFAFF\uFF00-\uFFEF]"#,options:.regularExpression) != nil {
            let style = (element.attribute(forName:"style")?.stringValue ?? "")
                .trimmingCharacters(in:CharacterSet(charactersIn:"; \n\t"))
            element.removeAttribute(forName:"style")
            element.addAttribute(XMLNode.attribute(withName:"style",
                stringValue:(style.isEmpty ? "" : style + ";") + "font-family:PingFang SC") as! XMLNode)
        }
        for case let child as XMLElement in element.children ?? [] { settlePaint(child,color:color,fill:fill) }
    }

    private static let external = try! NSRegularExpression(pattern:#"(?i)@import|url\(\s*['\"]?(?![#\s'\"])"#)
    private static func unsafeStyle(_ value:String) -> Bool {
        external.firstMatch(in:value,range:NSRange(location:0,length:(value as NSString).length)) != nil
    }

    // Only this initializer can produce sanitized bytes. A cached image shares
    // them with its stills and players, each of which owns an independent DOM.
    struct Presentation: Sendable {
        let bytes: Data
        init(_ data: Data) throws { bytes = try NativeMediaSVG.presentationData(data) }
    }

    init(data: Data) throws { try self.init(prepared: Presentation(data)) }

    init(prepared: Presentation) throws {
        let document = try Self.xml(prepared.bytes)
        self.document = document
        let nodes = try document.nodes(forXPath:"//*[local-name()='animate' or local-name()='animateTransform' or local-name()='animateMotion']")
        var paths = [String:String]()
        for case let path as XMLElement in try document.nodes(forXPath:"//*[local-name()='path' and @id and @d]") {
            if let id = path.attribute(forName:"id")?.stringValue, let d = path.attribute(forName:"d")?.stringValue {
                paths["#" + id] = d
            }
        }
        animations = nodes.compactMap { element in
            guard let animation = element as? XMLElement, let target = animation.parent as? XMLElement else { return nil }
            let result = Animation(animation,target:target,paths:paths)
            animation.detach()
            return result
        }
    }

    private func advance(_ time:Double) -> Bool {
        var running = false
        let values = animations.map { animation -> String? in
            let result = animation.sample(time)
            if result.running { running = true }
            return result.value
        }
        completed = !running
        guard values != previous else { return false }
        for (animation,value) in zip(animations,values) { animation.apply(value) }
        previous = values
        return true
    }

    #if FEYNMAN_TESTS
    func data(at time:Double) -> Data? {
        guard !animations.isEmpty, let root = document.rootElement() else { return nil }
        _ = advance(time)
        return Data(root.xmlString(options:.nodeCompactEmptyElement).utf8)
    }
    #endif

    /// One finished picture for an SVG that is static, paused or not yet playing.
    static func still(_ prepared:Presentation, at time:Double, size:SVGFrameRenderer.Size) async -> CGImage? {
        guard !Task.isCancelled, let drawing = try? NativeMediaSVG(prepared:prepared) else { return nil }
        return await drawing.render(at:time,size:size).image
    }

    struct Frame {
        let image: CGImage?
        let finished: Bool
    }

    func render(at time: Double, size: SVGFrameRenderer.Size) -> Frame {
        guard !Task.isCancelled, let root = document.rootElement() else {
            return Frame(image:nil,finished:true)
        }
        let changed = advance(time)
        guard changed || lastSize != size else { return Frame(image:nil,finished:completed) }
        return autoreleasepool {
            if renderer == nil {
                renderer = SVGFrameRenderer(root:root,targets:animations.map(\.target))
            }
            guard let bitmap = renderer?.render(root,size:size) else { return Frame(image:nil,finished:true) }
            lastSize = size
            return Frame(image:bitmap,finished:completed)
        }
    }

    /// Hold just the current interval, especially for long motion paths.
    /// Animation samples and the borrowed output are confined to this actor.
    private final class Interval {
        private var index = -1
        private var handle: OpaquePointer?
        deinit { nc_svg_segment_free(handle) }

        func sample(_ frames: [String], _ i: Int, _ t: Double) -> String {
            if i != index {
                nc_svg_segment_free(handle)
                var a = frames[i], b = frames[i+1]
                handle = a.withUTF8 { left in b.withUTF8 { right in
                    nc_svg_segment_create(left.baseAddress,left.count,right.baseAddress,right.count)
                } }
                index = i
            }
            return withExtendedLifetime(self) {
                var length = 0
                guard let handle, let bytes = nc_svg_segment_sample(handle,t,&length) else { return frames[i] }
                return String(decoding:UnsafeBufferPointer(start:bytes,count:length),as:UTF8.self)
            }
        }
    }

    private struct Animation {
        private let interval = Interval()
        let target: XMLElement
        let attribute: String
        let original: String?
        let transform: String?
        let frames: [String]
        let keyTimes: [Double]
        let duration, delay, count: Double
        let discrete, freeze: Bool

        private static func seconds(_ raw:String?) -> Double? {
            guard let s = raw?.trimmingCharacters(in:.whitespacesAndNewlines) else { return nil }
            if s.hasSuffix("ms") { return Double(s.dropLast(2)).map { $0/1000 } }
            if s.hasSuffix("min") { return Double(s.dropLast(3)).map { $0*60 } }
            return Double(s.hasSuffix("s") ? String(s.dropLast()) : s)
        }
        private static let safeAttributes: Set<String> = [
            "x","y","dx","dy","cx","cy","r","rx","ry","x1","y1","x2","y2","width","height",
            "stroke-dashoffset","stroke-dasharray","stroke-width","opacity","stroke-opacity","fill-opacity",
            "fill","stroke","stop-color","offset","d","points","visibility","transform"
        ]
        init?(_ node:XMLElement,target:XMLElement,paths:[String:String]) {
            func value(_ key:String) -> String? { node.attribute(forName:key)?.stringValue }
            let tag = node.localName
            let name = tag == "animate" ? value("attributeName") : "transform"
            guard let name, Self.safeAttributes.contains(name), let dur = Self.seconds(value("dur")), dur.isFinite, dur > 0 else { return nil }
            self.target = target
            attribute = name
            let initial = target.attribute(forName:name)?.stringValue
            original = initial
            duration = dur
            delay = Self.seconds(value("begin")?.components(separatedBy:";").first) ?? 0
            count = value("repeatCount") == "indefinite" ? .infinity : (Double(value("repeatCount") ?? "") ?? 1)
            discrete = value("calcMode") == "discrete"
            freeze = value("fill") == "freeze"
            var values = value("values")?.split(separator:";").map { $0.trimmingCharacters(in:.whitespacesAndNewlines) } ?? []
            var timing:[Double]?
            if tag == "animateMotion" {
                transform = "translate"
                let mpath = node.children?.first(where:{ $0.localName == "mpath" }) as? XMLElement
                let reference = mpath?.attributes?.first(where:{ $0.localName == "href" })?.stringValue
                if let path = value("path") ?? reference.flatMap({ paths[$0] }) {
                    let motion = Self.motionPath(path)
                    values = motion.frames
                    timing = motion.times
                }
            } else if tag == "animateTransform" {
                guard let type = value("type"), ["rotate","translate","scale","skewX","skewY"].contains(type) else { return nil }
                transform = type
            } else { transform = nil }
            if values.isEmpty, let to = value("to") { values = [value("from") ?? initial ?? "0",to] }
            guard values.count > 1, values.allSatisfy({ !NativeMediaSVG.unsafeStyle($0) }) else { return nil }
            frames = values
            let times = value("keyTimes")?.split(separator:";").compactMap { Double($0.trimmingCharacters(in:.whitespacesAndNewlines)) } ?? []
            if let timing { keyTimes = timing }
            else if times.count == values.count, times.first == 0, times.last == 1, times == times.sorted() { keyTimes = times }
            else { keyTimes = values.indices.map { Double($0)/Double(values.count-1) } }
        }

        func sample(_ time:Double) -> (running:Bool,value:String?) {
            let cycle = (time-delay)/duration
            let running = cycle < count
            let value:String?
            if cycle < 0 || (!running && !freeze) { value = original }
            else {
                let t = running ? cycle.truncatingRemainder(dividingBy:1) : 1
                var i = 0, end = frames.count-1
                while i+1 < end {
                    let middle = (i+end)/2
                    if keyTimes[middle] <= t { i = middle } else { end = middle }
                }
                let fraction = (t-keyTimes[i])/max(0.000001,keyTimes[i+1]-keyTimes[i])
                let intermediate = t >= 1 ? frames.last! : (discrete ? frames[i] : interval.sample(frames,i,fraction))
                if let transform {
                    let base = original.map { $0 + " " } ?? ""
                    value = base + transform + "(" + intermediate + ")"
                } else { value = intermediate }
            }
            return (running,value)
        }

        func apply(_ value:String?) {
            if let value {
                if let attr = target.attribute(forName:attribute) { attr.stringValue = value }
                else { target.addAttribute(XMLNode.attribute(withName:attribute,stringValue:value) as! XMLNode) }
            } else { target.removeAttribute(forName:attribute) }
        }

        // Sample quadratic/cubic paths once. Time the segments by distance
        // so a moving marker travels at a stable speed around each bend.
        private static func motionPath(_ path:String) -> (frames:[String],times:[Double]) {
            let scanner = Scanner(string:path.replacingOccurrences(of:",",with:" "))
            let commands = CharacterSet(charactersIn:"mMlLhHvVqQcCzZ")
            var frames:[String] = [], distances:[Double] = []
            var command = "M", previous = CGPoint.zero, first = CGPoint.zero
            func append(_ point:CGPoint) {
                if !frames.isEmpty && previous == point { return }
                let distance = frames.isEmpty ? 0 : hypot(point.x-previous.x,point.y-previous.y)
                distances.append((distances.last ?? 0)+distance)
                frames.append("\(point.x) \(point.y)")
                previous = point
            }
            while !scanner.isAtEnd {
                if let next = scanner.scanCharacters(from:commands) { command = next }
                let relative = command == command.lowercased()
                let start = previous
                func number(_ origin:CGFloat) -> CGFloat? {
                    guard let n = scanner.scanDouble(), n.isFinite, abs(n)<1e9 else { return nil }
                    return relative ? origin+n : n
                }
                func point() -> CGPoint? {
                    guard let x = number(start.x), let y = number(start.y) else { return nil }
                    return CGPoint(x:x,y:y)
                }
                switch command.uppercased() {
                case "V":
                    guard let y = number(start.y) else { return ([],[]) }
                    append(CGPoint(x:start.x,y:y))
                case "H":
                    guard let x = number(start.x) else { return ([],[]) }
                    append(CGPoint(x:x,y:start.y))
                case "C","Q":
                    let cubic = command.uppercased() == "C"
                    guard let a = point(), let b = point(), let c = cubic ? point() : b else { return ([],[]) }
                    for index in 1...24 {
                        let t = CGFloat(index)/24, u = 1-t
                        func sample(_ start:CGFloat,_ a:CGFloat,_ b:CGFloat,_ c:CGFloat) -> CGFloat {
                            if !cubic { return u*u*start + 2*t*u*a + t*t*b }
                            return u*u*u*start + 3*t*u*u*a + 3*t*t*u*b + t*t*t*c
                        }
                        append(CGPoint(x:sample(start.x,a.x,b.x,c.x),y:sample(start.y,a.y,b.y,c.y)))
                    }
                case "Z":
                    append(first)
                    command = "M"
                case "M","L":
                    guard let next = point() else { return ([],[]) }
                    if command.uppercased() == "M" { first = next; command = relative ? "l" : "L" }
                    append(next)
                default: return ([],[])
                }
            }
            guard let length = distances.last, length > 0 else { return ([],[]) }
            return (frames,distances.map { $0/length })
        }
    }
}
