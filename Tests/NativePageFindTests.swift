import AppKit
import SwiftUI

// Find in page, configurable shortcuts and model settings. No window or real preferences are used.
@main @MainActor struct NativePageFindTests {
    static func check(_ ok: Bool, _ message: String) throws { if !ok { throw Failure(message) } }

    static func main() async throws {
        _ = NSApplication.shared
        let root = fm.temporaryDirectory.appendingPathComponent("Feynman-Find-" + UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let project = try Files.create(root, title: "页内查找", intent: "")
        defer { UserDefaults.standard.removeObject(forKey: "last." + project.id) }
        let body = "Investment 与**資本开支**。\n\n[来源](https://invest.example/invest)\n\n| 公司 | 资本开支 |\n| --- | --- |\n| 甲 | invest |\n\n结尾 investor。"
        let entry = Entry(kind: .concepts, title: "查找", body: body)
        try Files.write(entry, in: project.url)
        let model = Workspace(initialRoot: root)
        model.open(project, at: .entry(entry.id))
        let view = NativeReaderView(model: model)
        model.noteReader = view
        defer { view.detach() }
        view.present(path: entry.path, body: body, editable: true)
        let source = body as NSString

        let find = model.pageFind
        find.open(in: view)
        find.query = "invest"
        try check(find.active && find.count == 3 && find.current == 1, "页内查找应匹配词的一部分，且不计链接地址：\(find.count)")
        try check(view.findRanges.allSatisfy { source.substring(with: $0).lowercased() == "invest" }, "命中范围对应原文")
        find.step(-1)
        try check(find.current == 3 && view.searchRange == view.findRanges.last, "上一处从开头回到末尾")
        find.step(1)
        try check(find.current == 1, "下一处从末尾回到开头")
        find.query = "资本开支"
        try check(find.count == 2, "简繁体同时匹配，含表格")
        find.query = "没有这个词"
        try check(find.count == 0 && find.current == 0 && view.searchRange == nil, "没有匹配")
        find.query = "invest"
        let changed = body + " invest"
        view.present(path: entry.path, body: changed, editable: true)
        try await Task.sleep(for: .milliseconds(80))
        try check(find.count == 4, "正文更新后重新计数")
        find.close()
        try check(!find.active && view.findRanges.isEmpty && view.searchRange == nil, "关闭后清除高亮")

        model.searchDocument = entry.path
        try check(model.searchTitle(of: entry.path) == "查找", "搜索范围显示条目标题，不显示内部 ID")
        model.searchDocument = nil

        let suite = "feynman-shortcuts-" + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suite) else { throw Failure("无法隔离偏好设置") }
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("Cmd+Shift+G", forKey: "overviewShortcut")
        let store = ShortcutStore(defaults: defaults)
        try check(store[.roadmap] == KeyCombo("Shift+Cmd+G") && store[.findInPage].symbols == "⌘F" && store[.searchProject].symbols == "⇧⌘F", "默认键位，并保留原有 Roadmap 设置")
        try check(store.assign(KeyCombo("Shift+Cmd+F")!, to: .findInPage) != nil && store.assign(KeyCombo("Cmd+C")!, to: .findInPage) != nil && store[.findInPage].symbols == "⌘F", "拒绝冲突键位")
        try check(store.assign(KeyCombo("Option+Cmd+F")!, to: .findInPage) == nil && ShortcutStore(defaults: defaults)[.findInPage].symbols == "⌥⌘F", "修改后保存")
        try check(KeyCombo("F") == nil && KeyCombo("Shift+F") == nil, "必须包含修饰键")
        store.restoreDefaults()
        try check(!store.customized && ShortcutStore(defaults: defaults)[.roadmap].symbols == "⌘G", "恢复默认")
        var used: [KeyCombo] = []
        for item in AppShortcut.allCases {
            try check(!used.contains(item.defaultCombo) && store.conflict(item.defaultCombo, for: item) == nil, "默认键位冲突：" + item.rawValue)
            used.append(item.defaultCombo)
        }

        let home = root.appendingPathComponent("home")
        try fm.createDirectory(at: home.appendingPathComponent(".codex"), withIntermediateDirectories: true)
        try Data("model = \"m-one\" # 注释\nmodel_reasoning_effort = \"high\"\n[profiles.x]\nmodel = \"other\"\n".utf8).write(to: home.appendingPathComponent(".codex/config.toml"))
        try Data(#"{"models":[{"slug":"m-one","display_name":"M One","visibility":"list","supported_reasoning_levels":[{"effort":"low"},{"effort":"ultra"}]},{"slug":"m-hidden","visibility":"hide"}]}"#.utf8)
            .write(to: home.appendingPathComponent(".codex/models_cache.json"))
        let models = ResearchProvider.codex.models(home: home)
        try check(models.map(\.id) == ["m-one"] && ResearchProvider.codex.efforts(for: "m-one", in: models) == ["low", "ultra"], "读取 Codex 可用模型及思考程度")
        try check(ResearchProvider.codex.configured(home: home) == ModelChoice(model: "m-one", effort: "high"), "读取 Codex 默认模型")
        try check(ResearchProvider.claude.modelArguments(ModelChoice(model: "opus", effort: "max")) == ["--model", "opus", "--effort", "max"] &&
                  ResearchProvider.codex.modelArguments(ModelChoice(model: "m-one", effort: "low")) == ["--model", "m-one", "-c", "model_reasoning_effort=\"low\""] &&
                  ResearchProvider.claude.modelArguments(ModelChoice()).isEmpty, "模型参数")
        print("PASS 页内查找、快捷键、模型设置")
    }
}
