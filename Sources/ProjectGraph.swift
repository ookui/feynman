import SwiftUI
import WebKit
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
        var links = Set<[Int]>()
        for (index, stock) in stocks.enumerated() {
            for link in stock.info.stock?.links ?? [] {
                if let topic = projects.firstIndex(where: { $0.id == link.projectID }) {
                    links.insert([topic, projects.count + index])
                }
            }
        }
        edges = links.sorted { $0.lexicographicallyPrecedes($1) }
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
        var links = Set<[Int]>()
        func connect(_ from: String, _ to: String) {
            if let a = indices[from], let b = indices[to], a != b { links.insert([a,b]) }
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
        edges = links.sorted { $0.lexicographicallyPrecedes($1) }
    }
}

struct ProjectGraph: NSViewRepresentable {
    @ObservedObject var model: Workspace
    var atlas = false
    @MainActor final class Surface: WKWebView, WKNavigationDelegate, WKScriptMessageHandler {
        weak var model: Workspace?
        let atlas: Bool
        var ready = false
        var data: ProjectGraphData?
        init(model: Workspace, atlas: Bool) {
            self.model = model
            self.atlas = atlas
            super.init(frame: .zero, configuration: WKWebViewConfiguration())
            navigationDelegate = self
        }
        required init?(coder: NSCoder) { nil }

        func loadGraphPage() {
            ready = false
            if let url = Bundle.main.url(forResource: "graph", withExtension: "html") {
                loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
            }
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            ready = false
            if superview != nil { loadGraphPage() }
        }

        func attach(to host: NSView) {
            if superview != nil { detach() }
            frame = host.bounds
            autoresizingMask = [.width, .height]
            host.addSubview(self)
            configuration.userContentController.add(self, name: "graph")
            if ready {
                evaluateJavaScript("projectGraph.pause(false)")
                draw()
            } else if !isLoading {
                loadGraphPage()
            }
        }

        func detach() {
            configuration.userContentController.removeScriptMessageHandler(forName: "graph")
            if ready { evaluateJavaScript("projectGraph.pause(true)") }
            removeFromSuperview()
        }
        func draw() {
            guard ready, superview != nil, let data, let value = try? json(data) else { return }
            evaluateJavaScript("updateGraph(" + value + ", " + (atlas ? "true" : "false") + ")")
        }
        func webView(_ web: WKWebView, didFinish navigation: WKNavigation!) { ready = true; draw() }
        @MainActor func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let model, superview != nil, let path = message.body as? String, data?.nodes.contains(where: { $0.path == path }) == true else { return }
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
        if surface.data != next {
            surface.data = next
            surface.draw()
        }
    }

    static func dismantleNSView(_ host: NSView, coordinator: Void) {
        (host.subviews.first as? Surface)?.detach()
    }
}
