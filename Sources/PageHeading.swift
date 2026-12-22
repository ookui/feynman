import SwiftUI

enum PageCategory {
    case atlas, stock, compass, project, roadmap, report, kind(Kind), webLinks, log, memo, images, documents
    case company(CompanyPage), judgment

    var graphFilterKey: String {
        switch self {
        case .kind(let kind): return kind.rawValue
        case .webLinks: return Kind.references.rawValue
        default: return label
        }
    }

    static let defaultHiddenGraphFilters: Set<String> = [
        PageCategory.images.graphFilterKey, PageCategory.report.graphFilterKey,
        Kind.events.rawValue, Kind.references.rawValue
    ]

    init(document path: String) {
        switch path {
        case "log.md": self = .log
        case "memo.md": self = .memo
        default: self = path.hasPrefix("reports/") ? .report : .kind(.references)
        }
    }

    var label: String {
        switch self {
        case .images: return "Images"
        case .documents: return "Documents"
        case .stock: return "Stocks"
        case .compass: return "Compass"
        case .atlas: return "Atlas"
        case .project: return "Project"
        case .roadmap: return "Roadmap"
        case .report: return "Reports"
        case .kind(let kind): return kind.englishLabel
        case .webLinks: return "Web Links"
        case .log: return "Log"
        case .memo: return "Memo"
        case .judgment: return "Judgment"
        case .company(let page): return page.englishLabel
        }
    }

    private var rgb: UInt32 {
        switch self {
        case .stock, .compass: return 0x197A67
        case .atlas: return 0x495AA6
        case .project, .roadmap: return 0xD72E78
        case .report: return 0x718615
        case .kind(.questions): return 0xC76509
        case .kind(.concepts): return 0xA53EC6
        case .kind(.entities): return 0x2464F5
        case .kind(.events): return 0x8054DC
        case .kind(.references), .images, .documents: return 0x2679CB
        case .webLinks: return 0x00858C
        case .log: return 0x16855D
        case .memo: return 0xBC4679
        case .judgment: return 0x9A3B5C
        case .company(.cruxes): return 0xC76509
        case .company(.snapshot): return 0x1F6FA8
        case .company(.checklist): return 0xB23A2E
        case .company(.scenarios): return 0x2E7D5B
        case .company(.timeline): return 0x8054DC
        case .company(.reports): return 0x718615
        }
    }

    var cssColor: String { String(format: "#%06X", rgb) }

    var color: Color {
        Color(.sRGB, red: Double(rgb >> 16) / 255,
                     green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
    }
}

struct CategoryTag: View {
    let category: PageCategory
    var compact = false
    var accent: PageCategory?

    var body: some View {
        HStack(spacing: 3) {
            Text("#").foregroundStyle((accent ?? category).color)
            if !compact { Text(verbatim: category.label).foregroundStyle(accent == nil ? category.color : ink) }
        }
            .font(.system(size: compact ? 14 : 12, weight: .medium))
            .padding(.horizontal, compact ? 0 : 6)
            .frame(width: compact ? 18 : nil, height: compact ? 18 : 22)
            .background((accent ?? category).color.opacity(0.10), in: RoundedRectangle(cornerRadius: 4))
            .accessibilityHidden(compact)
    }
}

struct QuestionStatusButton: View {
    @ObservedObject var m: Workspace
    let question: Entry
    var body: some View {
        Button { m.toggleQuestionStatus(question.id) } label: {
            Text(question.answered ? "已回答" : "待回答")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(question.answered ? Color(red: 0.34, green: 0.24, blue: 0.02) : .secondary)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(question.answered ? Color.yellow.opacity(0.7) : Color.secondary.opacity(0.12), in: Capsule())
        }.buttonStyle(StatusActionStyle()).fixedSize().help(question.answered ? "切回待回答" : "标为已回答")
    }
}

private struct ActiveAccentKey: EnvironmentKey {
    static let defaultValue: PageCategory? = nil
}

extension EnvironmentValues {
    /// The colour family of the current company page. Topic pages leave it empty.
    var activeAccent: PageCategory? {
        get { self[ActiveAccentKey.self] }
        set { self[ActiveAccentKey.self] = newValue }
    }
}

struct PageHeading<Content: View>: View {
    let title: String
    let category: PageCategory
    @Environment(\.activeAccent) private var companyAccent
    private var accent: PageCategory { companyAccent ?? category }
    var titleSize: CGFloat = 28
    var showsTag = true
    var metadata: String = ""
    var subtitle: String = ""
    var subtitleFont: Font = .body
    var status: QuestionStatusButton? = nil
    var editableTitle: EntryPageTitle? = nil
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            if let editableTitle { editableTitle }
            else { Text(title).font(.system(size: titleSize, weight: .bold))
                .foregroundStyle(ink).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading) }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) {
                    tags.fixedSize()
                    Spacer(minLength: 0)
                    actions.fixedSize()
                }
                VStack(alignment: .leading, spacing: 10) {
                    tags
                    actions.frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            if !subtitle.isEmpty {
                Text(subtitle).font(subtitleFont).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
        .padding(.horizontal, 24).padding(.top, 22).padding(.bottom, 18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            ZStack {
                LinearGradient(colors: [.white, .white, paper], startPoint: .top, endPoint: .bottom)
                EllipticalGradient(colors: [accent.color.opacity(0.15), accent.color.opacity(0.05), .clear],
                                   center: UnitPoint(x: 0.47, y: 0.12), startRadiusFraction: 0, endRadiusFraction: 0.85)
            }
        }
    }

    private var actions: some View {
        let color = companyAccent == nil ? accent.color : ink
        return content().buttonStyle(HeadingActionStyle(color: color)).menuStyle(.button).menuIndicator(.hidden)
            .tint(accent.color).foregroundStyle(color)
    }

    private var tags: some View {
        HStack(spacing: 8) {
            if showsTag { CategoryTag(category: category, accent: companyAccent).fixedSize() }
            status
            if !metadata.isEmpty {
                Text(metadata).font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}

/// Shared by every button and menu in a page heading. The fill deepens and
/// gains an outline under the pointer to show that it can be clicked.
struct HeadingActionStyle: ButtonStyle {
    let color: Color
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13)).lineLimit(1)
            .padding(.horizontal, 12).frame(minHeight: 24)
            .contentShape(Rectangle())
            .modifier(HeadingActionHighlight(color: color, pressed: configuration.isPressed))
    }
}

/// A custom button style does not draw the system's menu arrow.
struct HeadingMenuLabel: View {
    let title: String
    let symbol: String?
    init(_ title: String, symbol: String? = nil) { self.title = title; self.symbol = symbol }
    var body: some View {
        HStack(spacing: 6) {
            if let symbol { Image(systemName: symbol) }
            Text(title)
            Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).accessibilityHidden(true)
        }
    }
}

struct HeadingActionHighlight: ViewModifier {
    let color: Color
    var pressed = false
    @State var hovered = false
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        let active = hovered && isEnabled
        content.opacity(isEnabled ? 1 : 0.4)
            .background(color.opacity(pressed ? 0.32 : active ? 0.22 : 0.09), in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(color.opacity(active ? 0.45 : 0)))
            .onHover { hovered = $0 }
    }
}

private struct StatusActionStyle: ButtonStyle {
    private struct Outline: ViewModifier {
        @State private var hovered = false
        func body(content: Content) -> some View {
            content.overlay(Capsule().strokeBorder(ink.opacity(hovered ? 0.45 : 0))).onHover { hovered = $0 }
        }
    }
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.contentShape(Capsule()).opacity(configuration.isPressed ? 0.7 : 1).modifier(Outline())
    }
}

struct ResearchActionStyle: ButtonStyle {
    private struct Hover: ViewModifier {
        @State private var hovered = false
        func body(content: Content) -> some View { content.brightness(hovered ? -0.1 : 0).onHover { hovered = $0 } }
    }
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13))
            .padding(.horizontal, 12)
            .frame(minHeight: 24)
            .foregroundStyle(.white)
            .background(.tint.opacity(configuration.isPressed ? 0.75 : 1),
                        in: RoundedRectangle(cornerRadius: 6))
            .modifier(Hover())
    }
}

// Keep action labels at their natural size and move whole controls onto the next line.
struct PageActions: Layout {
    private let spacing: CGFloat = 8

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (size: CGSize, frames: [CGRect]) {
        var frames: [CGRect] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            usedWidth = max(usedWidth, x + size.width)
            rowHeight = max(rowHeight, size.height)
            x += size.width + spacing
        }
        return (CGSize(width: usedWidth, height: y + rowHeight), frames)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews, width: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let layout = arrange(subviews, width: bounds.width)
        for (subview, frame) in zip(subviews, layout.frames) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                          anchor: .topLeading, proposal: ProposedViewSize(frame.size))
        }
    }
}
