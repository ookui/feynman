import AppKit

/// Owned by one NativeMediaSVG actor. TextKit never has to draw an animated
/// vector or resize an image view as a side effect of presenting a frame.
final class SVGFrameRenderer {
    struct Size: Equatable {
        let width: Int
        let height: Int

        /// Moving pictures stay below 2 megapixels to keep playback light.
        /// A still is drawn once, so it can keep the full screen resolution.
        init?(points: NSSize, scale: CGFloat, still: Bool = false) {
            let side: CGFloat = still ? 8192 : 3072, pixels: CGFloat = still ? 12_000_000 : 2_000_000
            guard points.width.isFinite, points.height.isFinite, scale.isFinite,
                  points.width > 0, points.height > 0, scale > 0 else { return nil }
            let factor = min(scale, side / max(points.width,points.height),
                             sqrt(pixels / (points.width * points.height)))
            width = max(1,Int(points.width * factor))
            height = max(1,Int(points.height * factor))
        }

        var bounds: CGRect { CGRect(x:0,y:0,width:width,height:height) }
        func canvas() -> CGContext? {
            CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:0,
                      space:CGColorSpace(name:CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)
        }
    }

    private let parts: [[XMLElement]]
    private let changing: Set<Int>
    private let wrapper: (String,String)?
    private let simplify: Bool
    private var size: Size?
    private var layers: [Int:(source:String, image:CGImage)] = [:]

    init(root:XMLElement, targets:[XMLElement]) {
        // Splitting is only equivalent for ordinary source-over SVGs. Retain
        // the complete scene for cross-object references and compositing effects.
        let xml = root.xmlString(options:.nodeCompactEmptyElement).lowercased()
        let independent = !["<use", "<mask", "<filter", "<clippath", "<switch", "<textpath", "mix-blend-mode", "isolation:",
                             ":nth-", ":first-", ":last-", ":only-", ":has("]
            .contains(where:xml.contains) && root.attribute(forName:"opacity") == nil &&
            xml.range(of:#"(opacity|display)\s*:|<style[^>]*>[^<]*[~+\[]"#,options:.regularExpression) == nil
        var groups: [[XMLElement]] = []
        var template: (String,String)?
        var moving = Set<ObjectIdentifier>()
        var sharedAnimation = false
        let definitions = ["defs","style","metadata","title","desc"]
        for target in targets {
            var node = target
            while let parent = node.parent as? XMLElement, parent !== root { node = parent }
            if node === root || definitions.contains(node.localName ?? "") { sharedAnimation = true }
            moving.insert(ObjectIdentifier(node))
        }
        let children = (root.children ?? []).compactMap { $0 as? XMLElement }
        let drawing = ["g","rect","circle","ellipse","line","polyline","polygon","path","text","image"]
        // Leave root-level paint servers and any unsupported nodes together.
        let simpleScene = independent && !sharedAnimation && children.allSatisfy {
            let tag = $0.localName ?? ""
            return definitions.contains(tag) || drawing.contains(tag)
        }
        simplify = simpleScene && xml.contains("opacity")
        if simplify {
            var run: [XMLElement] = []
            var common: [XMLElement] = []
            var cachedGroup = false
            for child in children {
                if definitions.contains(child.localName ?? "") {
                    common.append(child)
                    continue
                }
                // Groups with many overlapping alpha masks cost far more than
                // their XML size suggests. Cache them separately in paint order.
                let expensive = child.localName == "g" && ((try? child.nodes(forXPath:".//*[@opacity]").count) ?? 0) >= 8
                if expensive || (cachedGroup && moving.contains(ObjectIdentifier(child))) {
                    if !run.isEmpty { groups.append(run); run = [] }
                    cachedGroup = expensive
                }
                run.append(child)
            }
            if !run.isEmpty { groups.append(run) }
            if (2...12).contains(groups.count), let shell = root.copy() as? XMLElement {
                shell.setChildren([])
                for node in common { if let copy = node.copy() as? XMLNode { shell.addChild(copy) } }
                let marker = UUID().uuidString
                shell.addChild(XMLNode.comment(withStringValue:marker) as! XMLNode)
                let halves = shell.xmlString(options:.nodeCompactEmptyElement).components(separatedBy:"<!--" + marker + "-->")
                if halves.count == 2 { template = (halves[0],halves[1]) }
            }
        }
        parts = template == nil ? [] : groups
        changing = Set(groups.indices.filter { i in
            groups[i].contains { moving.contains(ObjectIdentifier($0)) }
        })
        wrapper = template
    }

    private func draw(_ xml:String, size:Size, into canvas:CGContext) -> Bool {
        guard let image = NSImage(data:Data(xml.utf8)) else { return false }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext:canvas,flipped:false)
        image.draw(in:size.bounds,from:.zero,operation:.copy,fraction:1)
        return true
    }

    func render(_ root:XMLElement, size:Size) -> CGImage? {
        if self.size != size { layers.removeAll(); self.size = size }
        guard let canvas = size.canvas() else { return nil }
        // CoreSVG allocates full-size transparency surfaces even for invisible
        // groups. Only simplify the rendering copy; the animation DOM is intact.
        func source(_ node:XMLElement) -> String {
            guard simplify, let copy = node.copy() as? XMLElement else {
                return node.xmlString(options:.nodeCompactEmptyElement)
            }
            for case let e as XMLElement in ((try? copy.nodes(forXPath:"descendant-or-self::*[@opacity]")) ?? []).reversed() {
                guard ["g","rect","path","circle","ellipse","line","polyline","polygon"].contains(e.localName ?? ""),
                      let opacity = e.attribute(forName:"opacity")?.stringValue.flatMap(Double.init),
                      e.attribute(forName:"style") == nil, e.attribute(forName:"id") == nil else { continue }
                if opacity == 0 {
                    if e === copy { return "" }
                    e.detach()
                } else if opacity == 1 { e.removeAttribute(forName:"opacity") }
            }
            return copy.xmlString(options:.nodeCompactEmptyElement)
        }
        guard let wrapper else {
            guard draw(source(root),size:size,into:canvas) else { return nil }
            return canvas.makeImage()
        }
        for (index,nodes) in parts.enumerated() {
            if Task.isCancelled { return nil }
            // Static groups have no animation targets and never need a new XML key.
            let key = changing.contains(index)
                ? nodes.map { $0.xmlString(options:.nodeCompactEmptyElement) }.joined() : ""
            if let cached = layers[index], cached.source == key {
                canvas.draw(cached.image,in:size.bounds)
                continue
            }
            let content = nodes.map(source).joined()
            if content.isEmpty { continue }
            guard let target = size.canvas(),
                  draw(wrapper.0 + content + wrapper.1,size:size,into:target),
                  let image = target.makeImage() else {
                // If a standalone fragment is rejected, redraw the full,
                // sanitized frame with its original namespace context.
                return draw(root.xmlString(options:.nodeCompactEmptyElement),size:size,into:canvas)
                    ? canvas.makeImage() : nil
            }
            // At most 64 MiB of reusable surfaces for a visible animation.
            if (layers.count + (layers[index] == nil ? 1 : 0)) * size.width * size.height <= 16_000_000 {
                layers[index] = (key,image)
            }
            canvas.draw(image,in:size.bounds)
        }
        return canvas.makeImage()
    }
}
