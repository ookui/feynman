import SwiftUI
import UniformTypeIdentifiers

private struct EntryDrag: Codable, Transferable {
    let projectID: String
    let entryID: String
    let link: PageLink
    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: UTType(exportedAs: "local.feynman.research.outline-entry"))
        ProxyRepresentation(exporting: \.link)
    }
}

struct EntryHierarchyActions: View {
    @ObservedObject var m: Workspace
    let entry: Entry

    var body: some View {
        if entry.kind.supportsChildren {
            if m.snapshot.hierarchy.parentID(of: entry) == nil {
                Menu("增加" + entry.kind.childLabel) {
                    Button("新建" + entry.kind.childLabel + "…") { m.newChild(of: entry) }
                    Button("从已有条目中选择…") { m.dialog = .chooseChild(entry) }
                }
            } else {
                Button(entry.kind == .questions ? "移回顶层问题" : "移回顶层概念") {
                    m.attempt { try m.moveEntry(entry.id, under: nil) }
                }
            }
        }
    }
}

/// One continuous guide per sibling group, ending at the last child's midpoint.
struct ChildGuide: Shape {
    var last: Bool
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let x = rect.minX + 8
        path.move(to: CGPoint(x: x, y: rect.minY))
        path.addLine(to: CGPoint(x: x, y: last ? rect.midY : rect.maxY))
        path.move(to: CGPoint(x: x, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        return path
    }
}

struct EntryTreeBranch: View {
    @ObservedObject var m: Workspace
    let root: Entry
    var flagSection = false
    var body: some View {
        let children = m.isCompany ? m.subQuestions(of: root) : m.snapshot.hierarchy.children(of: root)
        VStack(alignment: .leading, spacing: 0) {
            EntryTreeRow(m: m, entry: root, flagSection: flagSection)
            ForEach(children) { child in
                HStack(spacing: 0) {
                    ChildGuide(last: child.id == children.last?.id)
                        .stroke(Color.secondary.opacity(0.48), lineWidth: 1)
                        .frame(width: 22).accessibilityHidden(true)
                    EntryTreeRow(m: m, entry: child)
                }
            }
        }
        .padding(.leading, m.isCompany ? 26 : 42)
    }
}

private struct EntryTreeRow: View {
    @ObservedObject var m: Workspace
    let entry: Entry
    var flagSection = false
    @State private var targeted = false

    private var color: Color { flagSection ? CompanyPage.checklist.category.color : PageCategory.kind(entry.kind).color }

    private var row: some View {
        Button { m.go(.entry(entry.id)) } label: {
            HStack(spacing: 5) {
                if flagSection {
                    let status = m.checklistItems.first { $0.id == entry.check }.map { m.checkStatus($0) } ?? .flag
                    Image(systemName: status.symbol).font(.system(size: 9)).foregroundStyle(status.color)
                }
                let title = flagSection && entry.title.hasPrefix("排雷：") ? String(entry.title.dropFirst(3)) : entry.title
                Text((entry.core ? "★ " : "") + title)
                    .fontWeight(entry.core ? .bold : .regular).foregroundStyle(entry.candidate ? Color.secondary : ink).lineLimit(1)
                Spacer(minLength: 0)
                if entry.candidate { Text("候选").font(UI.label).foregroundStyle(color) }
                else if m.isCompany && entry.answered { Image(systemName: "checkmark").font(.caption2).foregroundStyle(.secondary) }
                else if !m.isCompany && entry.origin == "预研提取" { Tag(text: entry.origin, color: Color(white: 0.42)) }
            }
        }
        .buttonStyle(SidebarLinkStyle(selected: m.place == .entry(entry.id), color: color))
        .help(entry.title)
        .contextMenu { EntryActions(m: m, entry: entry) }
    }

    @ViewBuilder private var dragSource: some View {
        if let project = m.project {
            let link = PageLink.page(entry.title, .entry(entry.id), in: project)
            if m.snapshot.hierarchy.children(of: entry).isEmpty {
                row.draggable(EntryDrag(projectID: project.id, entryID: entry.id, link: link))
            } else { row.draggable(link) }
        } else { row }
    }

    var body: some View {
        if m.snapshot.hierarchy.parentID(of: entry) == nil {
            dragSource
                .background(color.opacity(targeted ? 0.18 : 0), in: RoundedRectangle(cornerRadius: 5))
                .dropDestination(for: EntryDrag.self) { items, _ in
                    guard items.count == 1, let item = items.first, item.projectID == m.project?.id,
                          let child = m.snapshot.resolve(item.entryID), m.snapshot.hierarchy.accepts(child, under: entry) else { return false }
                    do { try m.moveEntry(child.id, under: entry.id); return true }
                    catch { m.error = error.localizedDescription; return false }
                } isTargeted: { targeted = $0 }
        } else { dragSource }
    }
}
