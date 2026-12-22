import AppKit
import SwiftUI

private struct SidebarHost: View {
    @ObservedObject var m: Workspace
    @FocusState private var focused: Bool
    var body: some View { Sidebar(searchFocused: $focused, m: m) }
}

@main @MainActor struct NativeHeadingTests {
    static func check(_ value: Bool, _ message: String) throws { if !value { throw Failure(message) } }

    /// Set FEYNMAN_SNAPSHOTS to a folder to keep the rendered views.
    static func render(_ view: some View, _ size: NSSize, _ name: String) async throws -> NSBitmapImageRep {
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height).background(paper)
            .preferredColorScheme(.light).environment(\.controlActiveState, .key))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = host
        for _ in 0..<8 { host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(50)) }
        guard let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw Failure("无法绘制界面") }
        host.cacheDisplay(in: host.bounds, to: image)
        if let folder = ProcessInfo.processInfo.environment["FEYNMAN_SNAPSHOTS"] {
            try image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
        }
        window.contentView = nil
        return image
    }

    /// Green text and fill, the Stocks color, as opposed to the blue of Entities.
    static func greenPixels(_ image: NSBitmapImageRep) -> Int {
        var count = 0
        for y in 0..<image.pixelsHigh { for x in 0..<image.pixelsWide {
            guard let c = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
            if c.greenComponent > c.redComponent + 0.05, c.greenComponent >= c.blueComponent { count += 1 }
        } }
        return count
    }

    static func main() async throws {
        _ = NSApplication.shared
        let root = fm.temporaryDirectory.appendingPathComponent("heading-tests-" + UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let topic = try Files.create(root, title: "AI 医药", intent: "")
        let tempus = Entry(kind: .entities, title: "Tempus（TEM）", body: "正文第一段。")
        let absci = Entry(kind: .entities, title: "Absci（ABSI）", body: "正文。")
        let question = Entry(kind: .questions, title: "数据价值有何不同？", body: "回答。")
        for entry in [tempus, absci, question] { try Files.write(entry, in: topic.url) }
        let m = Workspace(initialRoot: root)
        m.open(topic, at: .entry(absci.id))
        m.expanded = [Kind.entities.rawValue]
        let side = NSSize(width: 290, height: 620), page = NSSize(width: 820, height: 420)
        let before = greenPixels(try await render(SidebarHost(m: m), side, "sidebar-before"))
        _ = try Files.createStock(root, name: "Tempus", ticker: "TEM US", link: StockLink(projectID: topic.id, entityID: tempus.id))
        m.refreshProjects()
        try check(m.stock(for: tempus) != nil && m.stock(for: absci) == nil, "个股关联判断错误")
        let after = greenPixels(try await render(SidebarHost(m: m), side, "sidebar"))
        try check(after > before + 500, "已建立个股深研的条目未高亮 \(before) → \(after)")
        for (entry, name) in [(tempus, "entity"), (question, "question")] {
            m.go(.entry(entry.id))
            _ = try await render(ProjectDetail(m: m, p: m.project!), page, name)
        }
        m.open(m.stocks[0], at: .overview)
        _ = try await render(ProjectDetail(m: m, p: m.project!).environment(\.activeAccent, m.companyAccent(for: .overview)), page, "company")
        func action(_ hovered: Bool) -> some View {
            Text("关联…").padding(8).modifier(HeadingActionHighlight(color: PageCategory.kind(.entities).color, hovered: hovered)).padding(6)
        }
        let plain = try await render(action(false), NSSize(width: 90, height: 50), "action")
        let hovered = try await render(action(true), NSSize(width: 90, height: 50), "action-hover")
        try check(plain.tiffRepresentation != hovered.tiffRepresentation, "悬停时按钮没有变化")
        print("通过个股深研条目高亮、专题实体页首与按钮悬停测试")
    }
}
