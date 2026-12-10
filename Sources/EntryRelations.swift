import SwiftUI

private enum RelationLabel {
    static let web = "Web Links"
    static let quote = "Quotes"
}

enum RelationTarget: Hashable {
    case entry(String), quote(Anchor), asset(String), document(String)
    /// A company question's industry basis: an entry in another (topic) project.
    case topic(project: String, entry: String)
}

struct RelationMenu: View {
    @ObservedObject var model: Workspace
    let entry: Entry
    let target: RelationTarget

    @ViewBuilder var body: some View {
        switch target {
        case .entry(let id):
            if let other = model.snapshot.resolve(id),
               !Set(entry.links).isDisjoint(with: [other.id] + other.aliases) ||
               !Set(other.links).isDisjoint(with: [entry.id] + entry.aliases) {
                Button("解除手动关联") { model.attempt { try model.setRelation(from: entry.id, to: id, present: false) } }
            }
        case .quote(let anchor):
            if entry.anchors.contains(anchor) {
                Button("解除这处引文关联") { model.attempt { try model.removeSourceRelation(.quote(anchor), from: entry.id) } }
            }
        case .document(let path):
            if entry.reportLinks.contains(path) || entry.anchors.contains(where: { $0.report == path }) {
                Button("解除与此文档的关联") { model.attempt { try model.removeSourceRelation(.document(path), from: entry.id) } }
            }
        case .asset(let path):
            Button("解除资料关联") { model.attempt { try model.removeSourceRelation(.asset(path), from: entry.id) } }
            if path.hasPrefix("library:") { Button("查看反链") { model.dialog = .backlinks(path) } }
        case .topic(let project, let id):
            if let state = model.company.dependencies[entry.id]?.first(where: { $0.dependency.project == project && $0.dependency.entry == id }) {
                Button("移除这条行业依据") { model.attempt { try model.removeDependency(state.dependency, from: entry.id) } }
            }
        }
    }
}

private struct RelationNode: Identifiable {
    var target: RelationTarget
    var title: String
    var typeLabel: String
    var detail: String
    var icon: RelationIcon
    /// Comes from an industry topic rather than this project.
    var industry = false
    var id: RelationTarget { target }
}

/// Marks what comes from an industry topic: the topic colour, used for the tag, the ring and the branch.
private enum IndustryMark {
    static var color: Color { PageCategory.project.color }
    static let label = "行业依据"
}

private struct IndustryTag: View {
    var body: some View {
        Text(IndustryMark.label).font(.system(size: 9, weight: .semibold)).foregroundStyle(.white)
            .padding(.horizontal, 4).padding(.vertical, 1)
            .background(IndustryMark.color, in: RoundedRectangle(cornerRadius: 3))
            .fixedSize()
    }
}

struct EntryRelations: View {
    @ObservedObject var model: Workspace
    let entry: Entry
    let graphWidth: CGFloat
    private var fonts = RelationGraphFonts()
    @AppStorage("entryRelationsList") private var list = false
    @State private var hovered: RelationTarget?
    @State private var showOverview = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var nodes: [RelationNode] {
        var related = model.snapshot.related(to: entry)
        let existing = Set(related.map(\.id))
        let citing = model.snapshot.citations[entry.id] ?? []
        related += model.snapshot.entries.filter { other in
            other.id != entry.id && !existing.contains(other.id) &&
            (citing.contains(other.path) || (other.kind == .references && model.snapshot.citations[other.id]?.contains(entry.path) == true))
        }
        func node(for other: Entry) -> RelationNode {
            let web = other.kind == .references && model.snapshot.isWebReference(other)
            let typeLabel = web ? RelationLabel.web : other.kind.englishLabel
            return RelationNode(target: .entry(other.id), title: other.title, typeLabel: typeLabel,
                         detail: other.kind == .questions ? typeLabel + (other.answered ? " · 已回答" : " · 待回答") : typeLabel,
                         icon: web ? .web : RelationIcon(other.kind))
        }
        var result = related.filter { $0.kind == .questions }.map(node)
        var seen = Set<Anchor>()
        func add(_ anchor: Anchor, owner: String? = nil) {
            guard seen.insert(anchor).inserted else { return }
            let source = [model.snapshot.pageTitle(anchor.report), anchor.section].filter { !$0.isEmpty }.joined(separator: " · ")
            let label = owner.map { $0 + "的出处" } ?? (anchor.report.hasPrefix("reports/") ? "报告原文" : "原文出处")
            result.append(RelationNode(target: .quote(anchor), title: anchor.quote, typeLabel: RelationLabel.quote, detail: [RelationLabel.quote, label, source].filter { !$0.isEmpty }.joined(separator: " · "),
                                       icon: .quote))
        }
        for anchor in entry.anchors { add(anchor) }
        if entry.kind == .questions && !entry.anchors.contains(where: { $0.report.hasPrefix("reports/") }) {
            for other in related where [.entities, .concepts, .events].contains(other.kind) {
                for anchor in other.anchors where anchor.report.hasPrefix("reports/") { add(anchor, owner: other.title) }
            }
        }
        result += related.filter { $0.kind != .questions }.map(node)
        let documents = Set(entry.reportLinks).union(entry.kind == .references ? citing : [])
        for path in documents.sorted() where model.snapshot.entry(at: path) == nil && model.valid(.doc(path)) {
            let category = PageCategory(document: path)
            result.append(RelationNode(target: .document(path), title: model.snapshot.pageTitle(path), typeLabel: category.label,
                                       detail: category.label, icon: path == "memo.md" ? .memo : .report))
        }
        if entry.kind == .references { return result }
        for asset in Set(entry.assets).sorted() {
            if let ref = model.snapshot.reference(for: asset, from: entry.path), related.contains(where: { $0.id == ref.id }) { continue }
            let icon = RelationIcon(material: asset)
            let typeLabel = icon == .web ? RelationLabel.web : (icon == .library ? "Library Items" : "Attachments")
            result.append(RelationNode(target: .asset(asset), title: (asset as NSString).lastPathComponent,
                                       typeLabel: typeLabel, detail: typeLabel,
                                       icon: icon))
        }
        // Keep industry sources after local entries in the list.
        if entry.kind == .questions, model.project?.info.stock != nil {
            for state in model.company.dependencies[entry.id] ?? [] {
                let kind = state.kind ?? .questions
                let status = state.status == .changed ? " · 已更新" : state.status == .missing ? " · 已移走" : ""
                result.append(RelationNode(target: .topic(project: state.dependency.project, entry: state.dependency.entry), title: state.title,
                                           typeLabel: kind.englishLabel, detail: "专题「" + state.topic + "」" + status,
                                           icon: RelationIcon(kind), industry: true))
            }
        }
        return result
    }

    private func open(_ target: RelationTarget) {
        switch target {
        case .entry(let id): model.go(.entry(id))
        case .document(let path): model.go(.doc(path))
        case .topic(let project, let id):
            if let state = model.company.dependencies[entry.id]?.first(where: { $0.dependency.project == project && $0.dependency.entry == id }),
               state.status != .missing { model.openDependency(state) }
            else { model.error = "这条行业依据已移走或删除。" }
        case .quote(let anchor):
            if model.valid(.doc(anchor.report)) { model.go(.doc(anchor.report), anchor: anchor) }
            else { model.error = "出处文件尚未同步或已移走。" }
        case .asset(let path): model.attempt {
            if let ref = model.snapshot.reference(for: path, from: entry.path) { model.go(.entry(ref.id)) }
            else if model.snapshot.unlistedMaterials.contains(path) { model.go(.entry(try model.registerMaterial(path).id)) }
            else { try model.openMaterial(path) }
        }
        }
    }

    var body: some View {
        let items = nodes
        return VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 9) {
                    heading(count: items.count)
                    Spacer(minLength: 8)
                    viewPicker
                }
                VStack(alignment: .leading, spacing: 6) {
                    heading(count: items.count)
                    viewPicker
                }
            }
            if items.isEmpty {
                Text("暂无关联").font(.callout).foregroundStyle(.secondary)
            } else if list {
                ScrollView {
                    LazyVStack(spacing: 4) { ForEach(items) { node in nodeButton(node, lines: nil) } }
                }.frame(height: CGFloat(items.count) * 53)
            } else {
                network(items)
            }
            if items.contains(where: \.industry) { IndustryLegend() }
        }.onChange(of: entry.id) { _, _ in hovered = nil; showOverview = false }
    }

    private func heading(count: Int) -> some View {
        HStack(spacing: 8) {
            Text("关联").font(.headline)
            Text("\(count)").font(.caption.monospacedDigit()).foregroundStyle(leaf)
            if [.concepts, .entities, .events].contains(entry.kind) {
                Button("新建问题") {
                    var question = Entry(kind: .questions, title: "")
                    question.links = [entry.id]
                    model.dialog = .editor(Editor(entry: question))
                }.buttonStyle(.link).font(.caption)
            }
        }.fixedSize()
    }

    private var viewPicker: some View {
        HStack(spacing: 2) {
            viewTab("关系图", isList: false)
            viewTab("列表", isList: true)
        }.padding(2).background(Color(white: 0.88), in: RoundedRectangle(cornerRadius: 7))
        .accessibilityElement(children: .contain).accessibilityLabel("关联视图")
    }

    private func viewTab(_ title: String, isList: Bool) -> some View {
        let selected = list == isList
        return Button { list = isList } label: {
            Text(title).font(.system(size: 12, weight: selected ? .semibold : .regular))
                .foregroundStyle(Color(white: selected ? 0.18 : 0.36))
                .frame(minWidth: 45, minHeight: 22)
                .background(selected ? Color.white : .clear, in: RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
        .onMoveCommand { direction in
            if direction == .left { list = false }
            if direction == .right { list = true }
        }
    }

    private func nodeButton(_ node: RelationNode, lines: Int?) -> some View {
        Button { open(node.target) } label: {
            HStack(spacing: 8) {
                RelationEmblem(icon: node.icon, size: 27).overlay { if node.industry { IndustryRing(size: 27) } }
                VStack(alignment: .leading, spacing: 2) {
                    Text(node.title).font(.system(size: 12, weight: .medium)).foregroundStyle(ink).lineLimit(lines)
                    HStack(spacing: 4) {
                        if node.industry { IndustryTag() }
                        Text(node.detail).font(.system(size: 10)).foregroundStyle(node.industry ? IndustryMark.color : node.icon.color).lineLimit(1)
                    }
                }.multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }.padding(.horizontal, 8).padding(.vertical, 4)
                .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                .contentShape(Rectangle())
        }.buttonStyle(SidebarLinkStyle(horizontalInset: 0, verticalInset: 0))
        .background(node.industry ? IndustryMark.color.opacity(0.06) : Color.white.opacity(0.87), in: RoundedRectangle(cornerRadius: 7))
        .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(node.industry ? IndustryMark.color.opacity(0.45) : Color.gray.opacity(0.24)).allowsHitTesting(false) }
        .help(node.title + "\n" + node.detail)
        .contextMenu { RelationMenu(model: model, entry: entry, target: node.target) }
    }

    private func network(_ items: [RelationNode]) -> some View {
        // Resolve the graph once, including links through pre-merge identifiers.
        let peers = Dictionary(uniqueKeysWithValues: model.snapshot.entries.map { ($0.id, $0) })
        var indexByID: [String: Int] = [:]
        for (i, node) in items.enumerated() {
            if case .entry(let id) = node.target, let peer = peers[id] {
                for key in [id] + peer.aliases { indexByID[key] = i }
            }
        }
        var edges = Set<PeerEdge>()
        for (i, node) in items.enumerated() {
            if case .entry(let id) = node.target, let peer = peers[id] {
                for link in peer.links {
                    if let j = indexByID[link], i != j { edges.insert(PeerEdge(i, j)) }
                }
            }
        }
        let layout = RelationGroupLayout(types: items.map(\.typeLabel), width: graphWidth,
                                         parentSize: fonts.parent, parentWrapped: fonts.parentWrapped,
                                         childSize: fonts.child, childWrapped: fonts.childWrapped)
        let overview = min(1, 680 / layout.height)
        let scale = showOverview ? overview : 1
        return ZStack(alignment: .topTrailing) {
            ZStack(alignment: .topLeading) {
                ForEach(layout.groups, id: \.type) { group in
                    let color = items[group.indices[0]].icon.color
                    let bounds = group.bounds
                    RoundedRectangle(cornerRadius: 9)
                        .fill(color.opacity(0.055))
                        .frame(width: bounds.width, height: bounds.height)
                        .position(x: bounds.midX, y: bounds.midY)
                    HStack(spacing: 5) {
                        Text(group.type).fontWeight(.semibold)
                        Text("\(group.indices.count)").monospacedDigit()
                    }
                    .font(.system(size: 11)).foregroundStyle(color)
                    .frame(width: bounds.width - 20, alignment: group.onLeft ? .trailing : .leading)
                    .position(x: bounds.midX, y: group.headerY)
                }
                Canvas { context, _ in
                    var trunk = Path()
                    trunk.move(to: layout.rootPort)
                    trunk.addLine(to: CGPoint(x: layout.rootPort.x, y: layout.groups.map(\.headerY).max() ?? layout.rootPort.y))
                    context.stroke(trunk, with: .color(.secondary.opacity(0.35)), lineWidth: 1)
                    for group in layout.groups {
                        let color = items[group.indices[0]].icon.color
                        let edgeX = group.onLeft ? group.bounds.maxX : group.bounds.minX
                        var twig = Path()
                        twig.move(to: CGPoint(x: layout.rootPort.x, y: group.headerY))
                        twig.addLine(to: CGPoint(x: edgeX, y: group.headerY))
                        context.stroke(twig, with: .color(color.opacity(0.55)), lineWidth: 1)
                        var previousY = group.headerY
                        for index in group.indices {
                            let point = layout.points[index]
                            let node = items[index]
                            let lineColor = node.industry ? IndustryMark.color : color
                            var branch = Path()
                            branch.move(to: CGPoint(x: edgeX, y: previousY))
                            branch.addLine(to: CGPoint(x: edgeX, y: point.y - 7))
                            branch.addQuadCurve(to: CGPoint(x: edgeX + (group.onLeft ? -7 : 7), y: point.y),
                                                control: CGPoint(x: edgeX, y: point.y))
                            previousY = point.y - 7
                            context.stroke(branch, with: .color(lineColor.opacity(hovered == node.id ? 0.85 : 0.35)),
                                           style: StrokeStyle(lineWidth: 1, dash: node.industry ? [4, 3] : []))
                        }
                    }
                    for edge in edges {
                        let active = items[edge.first].id == hovered || items[edge.second].id == hovered
                        let path = layout.peerLink(from: layout.points[edge.first], to: layout.points[edge.second])
                        context.stroke(path, with: .color(.secondary.opacity(active ? 0.85 : 0.28)),
                                       style: StrokeStyle(lineWidth: active ? 1.6 : 1, dash: [2, 3]))
                    }
                }.allowsHitTesting(false).accessibilityHidden(true)
                hub(layout)
                ForEach(layout.groups, id: \.type) { group in
                    ForEach(group.indices, id: \.self) { index in
                        let node = items[index]
                        graphNode(node, left: group.onLeft, width: group.bounds.width - 16, height: layout.rowHeight)
                            .position(x: group.bounds.midX, y: layout.points[index].y)
                    }
                }
            }
            .frame(width: graphWidth, height: layout.height)
            .scaleEffect(scale, anchor: .top)
            .frame(width: graphWidth, height: layout.height * scale, alignment: .top)
            if overview < 1 {
                Button { showOverview.toggle() } label: {
                    Image(systemName: showOverview ? "plus.magnifyingglass" : "minus.magnifyingglass")
                }.buttonStyle(.borderless)
                .help(showOverview ? "放大查看，可滚动浏览" : "显示全部关联")
                .accessibilityLabel(showOverview ? "放大关系图" : "显示全部关联")
            }
        }
    }

    private func hub(_ layout: RelationGroupLayout) -> some View {
        let typeLabel = "当前 · " + entry.kind.englishLabel
        let icon = RelationIcon(entry.kind)
        let title = VStack(alignment: layout.twoColumns ? .center : .leading, spacing: 2) {
            Text(typeLabel).font(.system(size: 10, weight: .semibold)).foregroundStyle(icon.color)
            graphTitle(entry.title, size: fonts.parent, compactSize: fonts.parentWrapped, weight: .bold)
        }
        return Group {
            if layout.twoColumns {
                VStack(spacing: 3) {
                    RelationEmblem(icon: icon, size: RelationEmblem.hubSize, isHub: true)
                    title.multilineTextAlignment(.center)
                }.frame(width: graphWidth - 56).position(x: graphWidth / 2, y: layout.hubY)
            } else {
                HStack(spacing: 8) {
                    RelationEmblem(icon: icon, size: RelationEmblem.hubSize, isHub: true)
                    title
                }.frame(width: graphWidth - 23, alignment: .leading)
                    .position(x: (graphWidth - 23) / 2, y: layout.hubY)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(typeLabel + "，" + entry.title).help(typeLabel + "\n" + entry.title)
    }

    private func graphTitle(_ title: String, size: Int, compactSize: Int, weight: Font.Weight) -> some View {
        ViewThatFits(in: .horizontal) {
            Text(verbatim: title).font(.system(size: CGFloat(size), weight: weight)).lineLimit(1).fixedSize()
            Text(verbatim: title).font(.system(size: CGFloat(compactSize), weight: weight)).lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }.foregroundStyle(ink)
    }

    private func graphNode(_ node: RelationNode, left: Bool, width: CGFloat, height: CGFloat) -> some View {
        let active = hovered == node.id
        let dot = RelationEmblem(icon: node.icon, size: 24)
            .overlay { if node.industry { IndustryRing(size: 24) } }
        let label = VStack(alignment: left ? .trailing : .leading, spacing: 1) {
            if node.industry { IndustryTag() }
            graphTitle(node.title, size: fonts.child, compactSize: fonts.childWrapped, weight: active ? .semibold : .regular)
                .multilineTextAlignment(left ? .trailing : .leading)
        }
        return Button { open(node.target) } label: {
            HStack(spacing: 6) {
                if left { Spacer(minLength: 0); label }
                dot
                if !left { label; Spacer(minLength: 0) }
            }.frame(width: width, height: height)
                .contentShape(Rectangle())
                .background(active ? node.icon.color.opacity(0.1) : .clear, in: RoundedRectangle(cornerRadius: 5))
        }.buttonStyle(.plain)
        .onHover { inside in
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) {
                if inside { hovered = node.id } else if active { hovered = nil }
            }
        }.help(node.title + "\n" + node.detail)
        .accessibilityLabel(node.title + "，" + node.detail)
        .contextMenu { RelationMenu(model: model, entry: entry, target: node.target) }
    }
}

private struct PeerEdge: Hashable {
    let first: Int
    let second: Int
    init(_ a: Int, _ b: Int) { first = min(a, b); second = max(a, b) }
}

private extension RelationGroupLayout {
    func peerLink(from a: CGPoint, to b: CGPoint) -> Path {
        // Enter and leave on the icon side, keeping the dotted line outside the titles.
        let laneA = a.x < rootPort.x ? rootPort.x - 7 : rootPort.x + 7
        let laneB = b.x < rootPort.x ? rootPort.x - 7 : rootPort.x + 7
        let midY = (a.y + b.y) / 2
        let turn = min(10, abs(midY - a.y)) * (b.y >= a.y ? 1 : -1)
        var path = Path()
        path.move(to: CGPoint(x: a.x + (a.x < rootPort.x ? 12 : -12), y: a.y))
        path.addQuadCurve(to: CGPoint(x: laneA, y: a.y + turn),
                          control: CGPoint(x: laneA, y: a.y))
        path.addLine(to: CGPoint(x: laneA, y: midY))
        path.addLine(to: CGPoint(x: laneB, y: midY))
        path.addLine(to: CGPoint(x: laneB, y: b.y - turn))
        path.addQuadCurve(to: CGPoint(x: b.x + (b.x < rootPort.x ? 12 : -12), y: b.y),
                          control: CGPoint(x: laneB, y: b.y))
        return path
    }
}

private struct IndustryRing: View {
    let size: CGFloat
    var body: some View {
        RoundedRectangle(cornerRadius: (size + 6) * 0.28, style: .continuous)
            .strokeBorder(IndustryMark.color, lineWidth: 1.5)
            .frame(width: size + 6, height: size + 6)
            .allowsHitTesting(false)
    }
}

/// Explains the two kinds of branch once the graph mixes them.
private struct IndustryLegend: View {
    var body: some View {
        HStack(spacing: 14) {
            HStack(spacing: 5) {
                Capsule().fill(Color(white: 0.72)).frame(width: 18, height: 1.5)
                Text("本项目条目")
            }
            HStack(spacing: 5) {
                Path { p in p.move(to: CGPoint(x: 0, y: 1)); p.addLine(to: CGPoint(x: 18, y: 1)) }
                    .stroke(IndustryMark.color, style: StrokeStyle(lineWidth: 1.5, dash: [5, 3])).frame(width: 18, height: 2)
                Text("来自行业专题")
            }
        }.font(.system(size: 10)).foregroundStyle(.secondary).accessibilityElement(children: .combine)
    }
}
