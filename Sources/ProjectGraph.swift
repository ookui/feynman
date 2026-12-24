import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct ProjectGraphData: Codable, Equatable {
    struct Node: Codable, Equatable {
        let path: String
        let title: String
        let color: String
        var group: String? = nil
    }
    let nodes: [Node]
    let edges: [[Int]]
    private static let imageExtensions: Set<String> = [
        "png", "apng", "jpg", "jpeg", "jfif", "jp2", "jxl", "gif", "webp", "avif",
        "heic", "heif", "tif", "tiff", "bmp", "ico", "svg", "svgz"
    ]

    init(projects: [ProjectAt], stocks: [ProjectAt]) {
        nodes = projects.map { Node(path: "topic/" + $0.id, title: $0.info.title, color: PageCategory.project.cssColor, group: "Projects") }
            + stocks.map { Node(path: "stock/" + $0.id, title: $0.info.title, color: PageCategory.stock.cssColor, group: "Stocks") }
        var links = KnowledgeLinks()
        var topics = [String:Int]()
        for (index, project) in projects.enumerated() where topics[project.id] == nil {
            topics[project.id] = index
        }
        for (index, stock) in stocks.enumerated() {
            for link in stock.info.stock?.links ?? [] {
                if let topic = topics[link.projectID] {
                    links.append(topic, projects.count + index)
                }
            }
        }
        edges = links.directed(nodes.count)
    }

    init(_ snapshot: Snapshot, hidden: Set<String>) {
        func visible(_ category: PageCategory) -> Bool { !hidden.contains(category.graphFilterKey) }
        let embedded = Set(snapshot.inlineImages.values.flatMap { $0 })
        func isImage(_ key: String) -> Bool {
            if embedded.contains(key) { return true }
            let path = URLComponents(string: key)?.path ?? key
            let ext = (path as NSString).pathExtension.lowercased()
            return Self.imageExtensions.contains(ext) || UTType(filenameExtension: ext)?.conforms(to: .image) == true
        }
        var rows = snapshot.entries.compactMap { entry -> Node? in
            let sources = snapshot.sources(for: entry)
            let files = entry.assets.isEmpty ? sources : entry.assets
            let category: PageCategory
            if entry.kind == .references && !files.isEmpty && files.allSatisfy(isImage) { category = .images }
            else { category = snapshot.isWebReference(entry) ? .webLinks : .kind(entry.kind) }
            guard visible(category) else { return nil }
            return Node(path: entry.path, title: (entry.core ? "★ " : "") + entry.title, color: category.cssColor)
        }
        let documents = Set(snapshot.indexedDocuments)
        rows += documents.sorted().compactMap { path in
            let category: PageCategory = snapshot.documents.contains(path) ? .documents : PageCategory(document: path)
            return visible(category) ? Node(path: path, title: snapshot.pageTitle(path), color: category.cssColor) : nil
        }
        if visible(.images) {
            let images = embedded.union(snapshot.unlistedMaterials.filter(isImage))
            rows += images.sorted().filter { snapshot.referenceIDs[$0] == nil }.map {
                Node(path: $0, title: materialLabel($0), color: PageCategory.images.cssColor)
            }
        }
        var seen = Set<String>()
        nodes = rows.filter { seen.insert($0.path).inserted }
        let indices = Dictionary(uniqueKeysWithValues: nodes.enumerated().map { ($1.path, $0) })
        var links = KnowledgeLinks()
        func connect(_ from: String, _ to: String) {
            if let a = indices[from], let b = indices[to], a != b { links.append(a,b) }
        }
        for e in snapshot.entries {
            for id in e.links { if let target = snapshot.resolve(id) { connect(e.path, target.path) } }
            for path in e.reportLinks + e.anchors.map(\.report) { connect(e.path, path) }
            for path in snapshot.citations[e.id] ?? [] { connect(path, e.path) }
            for asset in e.assets {
                connect(e.path, snapshot.reference(for: asset, from: e.path)?.path ?? asset)
            }
        }
        for (path, images) in snapshot.inlineImages {
            for image in images { connect(path, snapshot.reference(for: image, from: path)?.path ?? image) }
        }
        edges = links.directed(nodes.count)
    }
}

struct ProjectGraph: NSViewRepresentable {
    @ObservedObject var model: Workspace
    var atlas = false
    @MainActor final class Surface: NSView {
        weak var model: Workspace?
        let atlas: Bool
        private let title = NSTextField(labelWithString: "")
        private let counts = NSTextField(labelWithString: "")
        private let scale = NSTextField(labelWithString: "100%")
        private let smaller = NSButton(title: "−", target: nil, action: nil)
        private let larger = NSButton(title: "+", target: nil, action: nil)
        private let fit = NSButton(title: "适应窗口", target: nil, action: nil)
        private let divider = NSBox()
        let canvas = NativeGraphCanvas(frame: .zero)
        private(set) var data: ProjectGraphData?

        override var isFlipped: Bool { true }

        init(model: Workspace, atlas: Bool) {
            self.model = model
            self.atlas = atlas
            super.init(frame: .zero)
            wantsLayer = true
            layer?.backgroundColor = NSColor(srgbRed: 0.98, green: 0.98, blue: 0.985, alpha: 1).cgColor
            layer?.borderColor = NSColor(srgbRed: 0.83, green: 0.84, blue: 0.86, alpha: 1).cgColor
            layer?.borderWidth = 1
            layer?.cornerRadius = 9
            layer?.masksToBounds = true
            title.stringValue = atlas ? "专题与个股" : "项目关系图"
            title.font = .boldSystemFont(ofSize: 13)
            counts.textColor = .secondaryLabelColor
            counts.lineBreakMode = .byTruncatingTail
            scale.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            scale.alignment = .center
            divider.boxType = .separator
            for button in [smaller, larger, fit] {
                button.target = self
                button.action = #selector(adjustZoom(_:))
                button.controlSize = .small
                button.bezelStyle = .rounded
                button.font = .systemFont(ofSize: 12)
                addSubview(button)
            }
            smaller.setAccessibilityLabel("缩小")
            larger.setAccessibilityLabel("放大")
            canvas.setAccessibilityElement(true)
            canvas.setAccessibilityRole(.group)
            canvas.setAccessibilityLabel(atlas ? "Atlas 专题与个股关系图，双击节点打开" : "项目关系图，双击节点打开")
            canvas.onOpen = { [weak self] path in self?.open(path) }
            canvas.onZoom = { [weak self] percent in
                let label = String(percent) + "%"
                if self?.scale.stringValue != label { self?.scale.stringValue = label }
            }
            addSubview(title)
            addSubview(counts)
            addSubview(scale)
            addSubview(divider)
            addSubview(canvas)
        }
        required init?(coder: NSCoder) { nil }

        override func layout() {
            super.layout()
            let width = bounds.width
            let right = max(0, width - 8)
            let controls = right - 199
            let nameWidth = min(76, max(0, controls - 10))
            title.frame = CGRect(x: 10, y: 9, width: nameWidth, height: 18)
            counts.frame = CGRect(x: 92, y: 9, width: max(0, controls - 96), height: 18)
            smaller.frame = CGRect(x: controls, y: 6, width: 31, height: 24)
            scale.frame = CGRect(x: controls+31, y: 10, width: 56, height: 18)
            larger.frame = CGRect(x: controls+87, y: 6, width: 31, height: 24)
            fit.frame = CGRect(x: right-78, y: 6, width: 78, height: 24)
            divider.frame = CGRect(x: 1, y: 34, width: max(0,width-2), height: 1)
            canvas.frame = CGRect(x: 1, y: 35, width: max(0,width-2), height: max(0,bounds.height-36))
        }

        @objc private func adjustZoom(_ sender: NSButton) {
            if sender === fit { canvas.fit() }
            else { canvas.zoom(by: sender === larger ? 1.35 : 1/1.35) }
        }

        func attach(to host: NSView) {
            if superview != nil { detach() }
            frame = host.bounds
            autoresizingMask = [.width, .height]
            host.addSubview(self)
            canvas.resume()
        }

        func detach() {
            canvas.pause()
            removeFromSuperview()
        }

        func update(_ next: ProjectGraphData) {
            guard data != next else { return }
            data = next
            counts.stringValue = "\(next.nodes.count) 节点 · \(next.edges.count) 关系"
            counts.toolTip = counts.stringValue
            canvas.update(nodes: next.nodes, edges: next.edges)
        }

        private func open(_ path: String) {
            guard let model, superview != nil, data?.nodes.contains(where: { $0.path == path }) == true else { return }
            if atlas {
                let stock = path.hasPrefix("stock/")
                if let p = (stock ? model.stocks : model.projects).first(where: { (stock ? "stock/" : "topic/") + $0.id == path }) {
                    model.open(p, at: .overview)
                }
                return
            }
            if let e = model.snapshot.entry(at: path) { model.go(.entry(e.id)) }
            else if model.valid(.doc(path)) { model.go(.doc(path)) }
            else { model.attempt { try model.openMaterial(path) } }
        }
    }
    // SwiftUI can dismantle the old host after the new one has appeared.
    // Each host only releases the surface that is still attached to it.
    func makeNSView(context: Context) -> NSView {
        let host = NSView()
        let surface: Surface
        if !atlas, let existing = model.roadmapSurface {
            surface = existing
        } else {
            surface = Surface(model: model, atlas: atlas)
            if !atlas { model.roadmapSurface = surface }
        }
        surface.attach(to: host)
        return host
    }

    func updateNSView(_ host: NSView, context: Context) {
        guard let surface = host.subviews.first as? Surface else { return }
        let next = atlas ? ProjectGraphData(projects: model.projects, stocks: model.stocks) : ProjectGraphData(model.snapshot, hidden: model.hiddenGraphFilters)
        surface.update(next)
    }

    static func dismantleNSView(_ host: NSView, coordinator: Void) {
        (host.subviews.first as? Surface)?.detach()
    }
}
