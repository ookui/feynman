import SwiftUI
import AppKit

/// A key with at least one of ⌘, ⌥ or ⌃, stored as text such as "Cmd+Shift+F".
struct KeyCombo: Equatable {
    let key: Character
    let modifiers: EventModifiers

    init?(key: Character, modifiers: EventModifiers) {
        guard let value = String(key).lowercased().first, value.isASCII,
              value.isLetter || value.isNumber || "[]\\;',./`-=".contains(value),
              !modifiers.intersection([.command, .option, .control]).isEmpty else { return nil }
        self.key = value
        self.modifiers = modifiers.intersection([.command, .option, .control, .shift])
    }

    init?(_ text: String) {
        let parts = text.split(separator: "+").map { String($0).clean }
        guard let last = parts.last, last.count == 1, let character = last.first else { return nil }
        var flags: EventModifiers = []
        for part in parts.dropLast() {
            switch part.lowercased() {
            case "cmd", "command", "⌘": flags.insert(.command)
            case "shift", "⇧": flags.insert(.shift)
            case "opt", "alt", "option", "⌥": flags.insert(.option)
            case "ctrl", "control", "⌃": flags.insert(.control)
            default: return nil
            }
        }
        self.init(key: character, modifiers: flags)
    }

    init?(event: NSEvent) {
        guard let character = (event.characters(byApplyingModifiers: []) ?? event.charactersIgnoringModifiers)?.first else { return nil }
        var flags: EventModifiers = []
        if event.modifierFlags.contains(.command) { flags.insert(.command) }
        if event.modifierFlags.contains(.shift) { flags.insert(.shift) }
        if event.modifierFlags.contains(.option) { flags.insert(.option) }
        if event.modifierFlags.contains(.control) { flags.insert(.control) }
        self.init(key: character, modifiers: flags)
    }

    var text: String {
        var parts: [String] = []
        if modifiers.contains(.control) { parts.append("Ctrl") }
        if modifiers.contains(.option) { parts.append("Option") }
        if modifiers.contains(.shift) { parts.append("Shift") }
        if modifiers.contains(.command) { parts.append("Cmd") }
        return (parts + [String(key).uppercased()]).joined(separator: "+")
    }

    var symbols: String {
        (modifiers.contains(.control) ? "⌃" : "") + (modifiers.contains(.option) ? "⌥" : "") +
            (modifiers.contains(.shift) ? "⇧" : "") + (modifiers.contains(.command) ? "⌘" : "") + String(key).uppercased()
    }

    var shortcut: KeyboardShortcut { KeyboardShortcut(KeyEquivalent(key), modifiers: modifiers) }
}

/// Menu commands whose keys can be changed in Settings.
enum AppShortcut: String, CaseIterable, Identifiable {
    case findInPage, findNext, findPrevious, searchProject
    case roadmap, atlas, back, forward
    case newProject, refresh
    case insertLink, bold, italic, highlight, inlineCode, codeBlock, insertTable

    var id: Self { self }
    /// The Roadmap key was configurable before the others and keeps its saved value.
    var storageKey: String { self == .roadmap ? "overviewShortcut" : "shortcut." + rawValue }

    var title: String {
        switch self {
        case .findInPage: return "Find in Document…"
        case .findNext: return "Find Next"
        case .findPrevious: return "Find Previous"
        case .searchProject: return "Search Project"
        case .roadmap: return "Roadmap / Company Home"
        case .atlas: return "Atlas"
        case .back: return "Back"
        case .forward: return "Forward"
        case .newProject: return "New Project…"
        case .refresh: return "Refresh Files"
        case .insertLink: return "Insert Link…"
        case .bold: return "Bold"
        case .italic: return "Italic"
        case .highlight: return "Highlight"
        case .inlineCode: return "Inline Code"
        case .codeBlock: return "Code Block"
        case .insertTable: return "Insert Table…"
        }
    }

    var localizedTitle: String { NSLocalizedString(title, comment: "") }

    var defaultCombo: KeyCombo {
        let text: String
        switch self {
        case .findInPage: text = "Cmd+F"
        case .findNext: text = "Option+Cmd+G"
        case .findPrevious: text = "Option+Shift+Cmd+G"
        case .searchProject: text = "Shift+Cmd+F"
        case .roadmap: text = "Cmd+G"
        case .atlas: text = "Shift+Cmd+L"
        case .back: text = "Cmd+["
        case .forward: text = "Cmd+]"
        case .newProject: text = "Cmd+N"
        case .refresh: text = "Cmd+R"
        case .insertLink: text = "Cmd+K"
        case .bold: text = "Cmd+B"
        case .italic: text = "Cmd+I"
        case .highlight: text = "Shift+Cmd+H"
        case .inlineCode: text = "Cmd+E"
        case .codeBlock: text = "Option+Cmd+C"
        case .insertTable: text = "Option+Cmd+T"
        }
        return KeyCombo(text)!
    }

    static let groups: [(title: String, items: [AppShortcut])] = [
        ("搜索", [.findInPage, .findNext, .findPrevious, .searchProject]),
        ("导航", [.roadmap, .atlas, .back, .forward]),
        ("项目", [.newProject, .refresh]),
        ("编辑", [.insertLink, .bold, .italic, .highlight, .inlineCode, .codeBlock, .insertTable])
    ]

    /// Keys owned by macOS or by text editing. They are listed in Settings but cannot be reassigned.
    static let fixed: [(title: String, keys: String, combos: [String])] = [
        ("撤销 / 重做", "⌘Z / ⇧⌘Z", ["Cmd+Z", "Shift+Cmd+Z"]),
        ("剪切 / 复制 / 粘贴 / 全选", "⌘X / ⌘C / ⌘V / ⌘A", ["Cmd+X", "Cmd+C", "Cmd+V", "Cmd+A"]),
        ("保存并结束编辑", "⌘S", ["Cmd+S"]),
        ("标题 1–6 / 正文", "⌘1–⌘6 / ⌘0", (0...6).map { "Cmd+" + String($0) }),
        ("浏览历史的第一页 / 最后一页", "⌘← / ⌘→", []),
        ("设置", "⌘,", ["Cmd+,"]),
        ("隐藏 / 隐藏其他 / 最小化 / 关闭 / 退出", "⌘H / ⌥⌘H / ⌘M / ⌘W / ⌘Q", ["Cmd+H", "Option+Cmd+H", "Cmd+M", "Cmd+W", "Cmd+Q"]),
        ("全屏 / 切换窗口", "⌃⌘F / ⌘`", ["Ctrl+Cmd+F", "Cmd+`"])
    ]
}

@MainActor final class ShortcutStore: ObservableObject {
    static let shared = ShortcutStore()
    @Published private var saved: [AppShortcut: KeyCombo] = [:]
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        for item in AppShortcut.allCases {
            if let combo = defaults.string(forKey: item.storageKey).flatMap({ KeyCombo($0) }) { saved[item] = combo }
        }
    }

    subscript(_ item: AppShortcut) -> KeyCombo { saved[item] ?? item.defaultCombo }
    var customized: Bool { AppShortcut.allCases.contains { self[$0] != $0.defaultCombo } }

    /// The command that already uses this key, if any.
    func conflict(_ combo: KeyCombo, for item: AppShortcut) -> String? {
        if let other = AppShortcut.allCases.first(where: { $0 != item && self[$0] == combo }) { return other.localizedTitle }
        return AppShortcut.fixed.first { $0.combos.contains { KeyCombo($0) == combo } }?.title
    }

    /// Returns an explanation when the key cannot be used.
    @discardableResult func assign(_ combo: KeyCombo, to item: AppShortcut) -> String? {
        if let owner = conflict(combo, for: item) { return combo.symbols + " 已用于「" + owner + "」，请换一个组合键。" }
        if combo == item.defaultCombo {
            saved[item] = nil
            defaults.removeObject(forKey: item.storageKey)
        } else {
            saved[item] = combo
            defaults.set(combo.text, forKey: item.storageKey)
        }
        return nil
    }

    func restoreDefaults() {
        saved = [:]
        for item in AppShortcut.allCases { defaults.removeObject(forKey: item.storageKey) }
    }
}

struct ShortcutSettings: View {
    @ObservedObject private var store = ShortcutStore.shared
    @State private var recording: AppShortcut?
    @State private var problem: (item: AppShortcut, text: String)?
    @State private var monitor: Any?

    var body: some View {
        ForEach(AppShortcut.groups, id: \.title) { group in
            Section(group.title) {
                ForEach(group.items) { row($0) }
            }
        }
        Section("系统与编辑固定键位") {
            ForEach(AppShortcut.fixed, id: \.title) { item in
                LabeledContent(item.title) { Text(item.keys).foregroundStyle(.secondary) }
            }
        }
        Section {
            HStack {
                Text("点击键位后按下新的组合键，按 Esc 取消。").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("全部恢复默认") { stop(); problem = nil; store.restoreDefaults() }.disabled(!store.customized)
            }
        }.onDisappear { stop() }
    }

    private func row(_ item: AppShortcut) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent(item.localizedTitle) {
                HStack {
                    if store[item] != item.defaultCombo {
                        Button("恢复默认") {
                            stop()
                            problem = store.assign(item.defaultCombo, to: item).map { (item, $0) }
                        }.buttonStyle(.link)
                    }
                    Button { recording == item ? stop() : start(item) } label: {
                        Text(recording == item ? "请按组合键…" : store[item].symbols).frame(minWidth: 90)
                    }
                }
            }
            if let problem, problem.item == item { Text(problem.text).font(.caption).foregroundStyle(.orange) }
        }
    }

    private func start(_ item: AppShortcut) {
        stop()
        problem = nil
        recording = item
        // The monitor sees the keys before the menu bar, so recording ⌘F does not open the find bar.
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { stop(); return nil }
            guard let combo = KeyCombo(event: event) else {
                problem = (item, "请使用包含 ⌘、⌥ 或 ⌃ 的字母、数字或符号组合键。")
                return nil
            }
            problem = store.assign(combo, to: item).map { (item, $0) }
            stop()
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = nil
    }
}
