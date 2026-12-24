import AppKit

/// Project notes use system typography and an adaptive, neutral table grid.
final class EditorStyle: NoteEditorAppearance {
    static let current = EditorStyle()
    static let attributePrefix = "Feynman"
    static let setextTitles = false
    static let quotedHeadingsInOutline = true
    static let wikiPrefix: String? = nil
    static let inlineScripts = false
    static var defaultHighlight: String { UserDefaults.standard.string(forKey:"textHighlightColor") ?? "person" }
    static var defaultLanguage: String { Bundle.main.preferredLocalizations.first ?? "en" }
    static let highlightChoices = [
        ("person","浅黄绿"),("mom","杏橙"),("investlog","薄荷绿"),("org","浅蓝"),
        ("books","灰蓝"),("event","淡紫"),("insight","丁香紫"),("project","浅粉"),("clear","Clear Highlight")
    ]
    static func highlightTitle(_ key: String, in language: String) -> String {
        NSLocalizedString(key, comment:"")
    }
    static func tableActionTitle(_ key: String, language: String, hans: String, hant: String) -> String {
        switch key {
        case "Select Table", "Copy Table", "Cut Table", "Delete Table", "Fit Columns to Content":
            return language.hasPrefix("zh-Hant") ? hant : language.hasPrefix("zh") ? hans : key
        default: return NSLocalizedString(key, comment:"")
        }
    }

    let isTana = false
    let isDark = false
    let bodyColor = NSColor(srgbRed:0.22,green:0.22,blue:0.22,alpha:1)
    let bodyFont = NSFont.systemFont(ofSize:14)
    let bodyLineHeight: CGFloat = 23
    let muted = NSColor(srgbRed:0.34,green:0.34,blue:0.36,alpha:1)
    let border = NSColor(calibratedWhite:0.78,alpha:1)
    let link = NSColor(srgbRed:0.224,green:0.349,blue:0.533,alpha:1)
    var accent: NSColor { link }
    let selection = NSColor.selectedTextBackgroundColor
    let searchHitText = NSColor(srgbRed:0.18,green:0.18,blue:0.18,alpha:1)
    let searchCurrent = NSColor.systemYellow
    var searchCurrentText: NSColor { searchHitText }
    let surface = NSColor(srgbRed:0.918,green:0.918,blue:0.918,alpha:1)
    let tableCodeFill: NSColor? = nil
    let checkedOutline: NSColor? = nil
    let bulletCenter: CGFloat = 2
    private let quoteBorder = NSColor(calibratedWhite:0.77,alpha:1)
    func color(_ name: String, _ fallback: NSColor) -> NSColor {
        switch name {
        case "quote-border": return quoteBorder
        case "task-border": return .secondaryLabelColor
        default: return fallback
        }
    }
    func size(_ name: String, _ fallback: CGFloat) -> CGFloat { fallback }
    func font(_ name: String, _ size: CGFloat, weight: NSFont.Weight? = nil) -> NSFont {
        switch name {
        case "table-font", "table-header-font":
            let bold = name == "table-header-font" || weight == .bold
            return .monospacedDigitSystemFont(ofSize:size,weight:bold ? .semibold : .regular)
        case "monospace": return .monospacedSystemFont(ofSize:size,weight:.regular)
        default: return .boldSystemFont(ofSize:size)
        }
    }
    @MainActor func styleTable(field: NSTextView, toolbar: NSStackView) {
        field.selectedTextAttributes = [.backgroundColor:NativeTableStyle.textSelection,.foregroundColor:NativeTableStyle.ink]
        field.insertionPointColor = NativeTableStyle.ink
    }
}

extension NativeMarkdown {
    static func highlightName(_ name: String) -> String { name }
    static func highlightFill(_ name: String) -> NSColor? { colors[name] }
    static func markStart(_ color: String) -> String { "<mark data-hl=\"\(color)\">" }
    static var markFill: NSColor { colors["person"]! }
    static var markText: NSColor { EditorStyle.current.searchHitText }
    static var explicitMarkText: NSColor { markText }
    // Links and quoted text keep their original foreground inside a mark.
    static func bodyMarkInk(legacy: Bool) -> NSColor? { nil }
    static func strong(_ storage: NSTextStorage, in range: NSRange, face: String, size: CGFloat) {
        storage.addAttribute(.font, value:NSFont.boldSystemFont(ofSize:size), range:range)
    }
    static let codeAttributes: [Key:Any] = [
        .font:NSFont.monospacedSystemFont(ofSize:13,weight:.regular),
        .backgroundColor:EditorStyle.current.surface, codeKey:true
    ]
}
