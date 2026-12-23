import SwiftUI
import AppKit

struct MarkdownCommands: Commands {
    @ObservedObject var model: Workspace
    @ObservedObject var shortcuts = ShortcutStore.shared
    private var editable: Bool { model.currentNotePath.map(model.canEditNote) == true && model.dialog == nil }
    private func item(_ title: LocalizedStringKey, _ id: String, _ key: Character? = nil, _ modifiers: EventModifiers = .command) -> some View {
        Button(title) { model.editorCommand(id) }
            .keyboardShortcut(key.map { KeyboardShortcut(KeyEquivalent($0), modifiers: modifiers) })
            .disabled(!editable)
    }
    private func item(_ shortcut: AppShortcut, _ id: String) -> some View {
        Button(LocalizedStringKey(shortcut.title)) { model.editorCommand(id) }
            .keyboardShortcut(shortcuts[shortcut].shortcut)
            .disabled(!editable)
    }
    var body: some Commands {
        CommandGroup(replacing: .undoRedo) {
            Button("Undo") { model.editHistory(redo: false) }.keyboardShortcut("z")
            Button("Redo") { model.editHistory(redo: true) }.keyboardShortcut("z", modifiers: [.command, .shift])
        }
        CommandGroup(after: .pasteboard) {
            Divider()
            item("Edit Markdown", "open")
            item(.insertLink, "edit.link")
            Button("Find in Document…") { model.findInPage() }.keyboardShortcut(shortcuts[.findInPage].shortcut)
                .disabled(model.currentNotePath == nil || model.dialog != nil)
            Button("Find Next") { model.pageFind.step(1) }.keyboardShortcut(shortcuts[.findNext].shortcut)
                .disabled(model.currentNotePath == nil || model.dialog != nil)
            Button("Find Previous") { model.pageFind.step(-1) }.keyboardShortcut(shortcuts[.findPrevious].shortcut)
                .disabled(model.currentNotePath == nil || model.dialog != nil)
            Button("Search Project") { model.searchDocument = nil; NotificationCenter.default.post(name: .focusProjectSearch, object: model) }
                .keyboardShortcut(shortcuts[.searchProject].shortcut).disabled(model.project == nil || model.dialog != nil)
        }
        CommandMenu("Paragraph") {
            ForEach(1...6, id: \.self) { level in
                item("Heading \(level)", "paragraph.h" + String(level), Character(String(level)))
            }
            item("Body Text","paragraph.paragraph","0")
            item("Block Quote","paragraph.quote")
            item("Bulleted List","paragraph.bullet")
            item("Numbered List","paragraph.ordered")
            item("Task List","paragraph.task")
            item(.codeBlock,"paragraph.code")
            item("Display Math","paragraph.math")
            item("Mermaid Diagram","paragraph.mermaid")
            item("Table of Contents","paragraph.toc")
        }
        CommandGroup(replacing: .textFormatting) {
            item("Inline Math","format.math")
            item(.bold,"format.bold")
            item(.italic,"format.italic")
            item("Strikethrough","format.strike")
            item(.highlight,"format.highlight")
            item("Highlight Color…","format.highlight.choose")
            item("Clear Highlight","format.highlight.clear")
            item(.inlineCode,"format.code")
        }
        CommandMenu("Table") {
            item(.insertTable,"table.insert")
            item("Insert Row Above","table.rowAbove")
            item("Insert Row Below","table.rowBelow")
            item("Insert Column Left","table.columnLeft")
            item("Insert Column Right","table.columnRight")
            item("Delete Row","table.deleteRow")
            item("Delete Column","table.deleteColumn")
            item("Move Row Up","table.moveRowUp")
            item("Move Row Down","table.moveRowDown")
            item("Move Column Left","table.moveColumnLeft")
            item("Move Column Right","table.moveColumnRight")
            item("Align Column Left","table.alignLeft")
            item("Center Column","table.alignCenter")
            item("Align Column Right","table.alignRight")
        }
        CommandGroup(after: .sidebar) {
            Button { model.go(.overview) } label: { Text(model.project?.info.stock == nil ? "Roadmap" : "Company Home") }
                .keyboardShortcut(shortcuts[.roadmap].shortcut)
                .disabled(model.project == nil || model.dialog != nil)
        }
    }
}

extension Notification.Name {
    static let focusProjectSearch = Notification.Name("Feynman.focusProjectSearch")
}

extension Workspace {
    var currentNotePath: String? {
        switch place {
        case .judgmentEditor: return stockBook.draft?.path
        case .doc(let path): return path
        case .entry(let id): return snapshot.resolve(id)?.path
        default: return nil
        }
    }

    func editHistory(redo: Bool) {
        if dialog == nil, let reader = noteReader, reader.path == currentNotePath,
           let view = NSApp.keyWindow?.firstResponder as? NSView, view.isDescendant(of: reader) {
            reader.undoEdit(redo: redo)
        } else {
            NSApp.sendAction(Selector(redo ? "redo:" : "undo:"), to: nil, from: nil)
        }
    }

    func editorCommand(_ command: String) {
        guard let reader = noteReader, reader.path == currentNotePath, dialog == nil else { return }
        reader.perform(command)
    }
}
