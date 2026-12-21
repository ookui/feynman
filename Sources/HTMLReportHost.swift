import SwiftUI
import AppKit

/// The main executable and Markdown reader do not link WebKit. The signed
/// attachment component is instantiated only while displaying a local report.
struct HTMLReportHost: NSViewControllerRepresentable {
    let file: URL
    let fragment: String?
    let match: String
    @Binding var reading: Bool

    @MainActor static func focusSearch(in view: NSView) -> Bool {
        guard !view.isHidden else { return false }
        if let field = view as? NSSearchField, field.identifier?.rawValue == "FeynmanHTMLFind" {
            field.selectText(nil)
            return true
        }
        return view.subviews.contains(where: { focusSearch(in:$0) })
    }

    @MainActor final class Coordinator: NSObject {
        var reading: Binding<Bool>
        var last: [String] = []
        init(_ reading: Binding<Bool>) { self.reading = reading }
        @objc func read() { reading.wrappedValue = true }
    }

    @MainActor static func makeController() -> NSViewController? {
        #if FEYNMAN_TESTS
        let plugins = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("PlugIns")
        #else
        let plugins = Bundle.main.builtInPlugInsURL
        #endif
        guard let plugins, let bundle = Bundle(url: plugins.appendingPathComponent("HTMLReport.bundle")),
              bundle.bundleIdentifier == "local.feynman.research.HTMLReport",
              (try? bundle.loadAndReturnError()) != nil,
              let type = bundle.principalClass as? NSObject.Type else { return nil }
        return type.init() as? NSViewController
    }

    func makeCoordinator() -> Coordinator { Coordinator($reading) }
    func makeNSViewController(context: Context) -> NSViewController {
        if let controller = Self.makeController() { return controller }
        let fallback = NSViewController()
        fallback.view = NativeAttachmentView(frame:.zero)
        return fallback
    }
    func updateNSViewController(_ panel: NSViewController, context: Context) {
        if let plain = panel.view as? NativeAttachmentView { plain.open(file); return }
        let owner = context.coordinator
        owner.reading = $reading
        let state = [file.path,fragment ?? "",match]
        guard owner.last != state else { return }
        owner.last = state
        let reader = NSButton(title: match.isEmpty ? "静态阅读" : "查看命中原文",
                              target:owner, action:#selector(Coordinator.read))
        reader.controlSize = .small
        reader.toolTip = "显示不运行脚本的文字与图片"
        panel.representedObject = ["file":file, "fragment":fragment ?? "", "match":match, "reader":reader] as [String:Any]
    }
    static func dismantleNSViewController(_ panel: NSViewController, coordinator: Coordinator) {
        (panel.view as? NativeAttachmentView)?.stop()
        panel.representedObject = nil
    }
}
