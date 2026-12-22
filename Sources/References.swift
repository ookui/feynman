import SwiftUI
import UniformTypeIdentifiers
import Quartz
import PDFKit

struct EntryActions: View {
    @ObservedObject var m: Workspace
    let entry: Entry
    var body: some View {
        EntryHierarchyActions(m: m, entry: entry)
        Button(entry.core ? "取消核心标记" : "标为核心条目") { m.toggleCore(entry) }
        Button("关联条目…") { m.dialog = .relate(entry) }
        if entry.kind == .references && m.project?.info.stock == nil { ReportLinksMenu(m: m, entry: entry) }
        Button("合并到其他条目…") { m.dialog = .merge(entry) }
        Divider()
        Button("删除…", role: .destructive) { m.dialog = .remove(entry) }
    }
}

private struct ReportLinksMenu: View {
    @ObservedObject var m: Workspace
    let entry: Entry
    var body: some View {
        Menu("关联基础报告") {
            ForEach(m.snapshot.reports, id: \.self) { path in
                Toggle(m.snapshot.pageTitle(path), isOn: Binding(get: { entry.reportLinks.contains(path) || entry.anchors.contains(where: { $0.report == path }) }, set: { on in
                    m.attempt {
                        if on {
                            guard var live = m.snapshot.resolve(entry.id) else { throw Failure("资料已删除。") }
                            if !live.reportLinks.contains(path) { live.reportLinks.append(path) }
                            try m.store(live)
                        } else {
                            try m.removeSourceRelation(.document(path), from: entry.id)
                        }
                    }
                }))
            }
        }.disabled(m.snapshot.reports.isEmpty)
    }
}

struct ReferenceFileDrop: ViewModifier {
    @ObservedObject var m: Workspace
    var enabled = true
    @State private var targeted = false
    func body(content: Content) -> some View {
        if enabled {
            content.contentShape(Rectangle())
                .onDrop(of: DroppedReference.acceptedTypes, isTargeted: $targeted) { providers in
                    guard let project = m.project else { return false }
                    Task { await m.importDroppedReferences(providers, into: project) }
                    return true
                }
                .overlay { if targeted { RoundedRectangle(cornerRadius: 6).strokeBorder(.tint, lineWidth: 2).allowsHitTesting(false) } }
        } else { content }
    }
}

struct AddReferenceActions: View {
    @ObservedObject var m: Workspace
    var body: some View {
        Button("导入文件…") { m.attach(library: false) }
        Button("引用库内文件…") { m.attach(library: true) }
        Button("添加链接…") { m.dialog = .editor(Editor(entry: Entry(kind: .references, title: ""))) }
    }
}

struct ReferenceDirectory: View {
    @ObservedObject var m: Workspace
    @State private var companyDocuments: [URL] = []
    var body: some View {
        let entries = m.snapshot.entries.filter { $0.kind == .references }
        let webCount = entries.filter(m.snapshot.isWebReference).count + m.snapshot.unlistedMaterials.filter(MaterialLinks.isWeb).count
        VStack(alignment: .leading, spacing: 0) {
            PageHeading(title: m.project?.info.stock == nil ? "参考资料" : "References", category: .kind(.references),
                        subtitle: "拖入 PDF 链接可下载原件，其他网页收进「网页链接」。也可直接拖入本地文件。") {
                PageActions {
                    AddReferenceActions(m: m)
                }.controlSize(.small)
            }
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if m.project?.info.stock != nil {
                        ForEach(companyDocuments, id: \.self) { file in
                            let path = "documents/" + file.lastPathComponent
                            let workbook = StockFiles.workbookTypes.contains(file.pathExtension.lowercased())
                            fileRow(file.lastPathComponent, symbol: workbook ? "tablecells" : "doc", core: path == m.stockBook.mainModel) {
                                m.openStockFile(path)
                            }.contextMenu {
                                Button("复制文档链接") { m.copyEvidence(file.lastPathComponent, target: "file:" + path) }
                                if workbook && path != m.stockBook.mainModel {
                                    Button("设为主模型") { m.attempt { try m.modifyBook { $0.mainModel = path } } }
                                }
                                removeMaterial("project:" + path)
                            }
                        }
                    }
                    fileRow("网页链接（" + String(webCount) + "）", symbol: "link") { m.go(.webLinks) }
                    ForEach(entries.filter { !m.snapshot.isWebReference($0) }) { entry in
                        fileRow(entry.title, symbol: "doc", core: entry.core) { m.go(.entry(entry.id)) }
                            .contextMenu { EntryActions(m: m, entry: entry) }
                    }
                    ForEach(m.snapshot.unlistedMaterials.filter { !MaterialLinks.isWeb($0) }, id: \.self) { source in
                        fileRow(materialLabel(source), symbol: "doc") { m.attempt { m.go(.entry(try m.registerMaterial(source).id)) } }
                            .contextMenu { removeMaterial(source) }
                    }
                }.padding(.horizontal, 16)
            }
        }.modifier(ReferenceFileDrop(m: m))
        .task(id: m.revision) {
            guard let company = m.project, company.info.stock != nil else { companyDocuments = []; return }
            m.attempt { companyDocuments = try StockFiles.documents(in: company) }
        }
    }
    private func removeMaterial(_ source: String) -> some View {
        Button("删除…", role: .destructive) { m.dialog = .removeMaterial(source) }
    }
    private func fileRow(_ title: String, symbol: String, core: Bool = false, open: @escaping () -> Void) -> some View {
        VStack(spacing: 0) {
            Button(action: open) {
                HStack {
                    Label { Text(title).fontWeight(core ? .bold : .regular).foregroundStyle(ink) } icon: {
                        Image(systemName: symbol).foregroundStyle(PageCategory.kind(.references).color)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                }
                    .padding(.vertical, 10).contentShape(Rectangle())
            }.buttonStyle(SidebarLinkStyle(color: PageCategory.kind(.references).color, verticalInset: 0))
            Divider()
        }
    }
}

struct ReferencePage: View {
    @Environment(\.activeAccent) private var accent
    @ObservedObject var m: Workspace
    var body: some View {
        let links = m.snapshot.entries.filter(m.snapshot.isWebReference)
        let unlisted = m.snapshot.unlistedMaterials.filter(MaterialLinks.isWeb)
        VStack(alignment: .leading, spacing: 0) {
            PageHeading(title: "网页链接", category: .webLinks) {
                Button("添加链接…") { m.dialog = .editor(Editor(entry: Entry(kind: .references, title: ""))) }
            }
            Divider()
            List {
                ForEach(links) { entry in
                    Button { m.go(.entry(entry.id)) } label: { Label(entry.title, systemImage: "link").fontWeight(entry.core ? .bold : .regular) }
                        .buttonStyle(SidebarLinkStyle(color: (accent ?? .webLinks).color)).contextMenu { EntryActions(m: m, entry: entry) }
                }
                ForEach(unlisted, id: \.self) { source in
                    Button(materialLabel(source)) { m.attempt { m.go(.entry(try m.registerMaterial(source).id)) } }
                        .buttonStyle(SidebarLinkStyle(color: (accent ?? .webLinks).color))
                        .contextMenu { Button("删除…", role: .destructive) { m.dialog = .removeMaterial(source) } }
                }
                if links.isEmpty && unlisted.isEmpty { Text("尚未添加网页链接。").foregroundStyle(.secondary) }
            }
        }.modifier(ReferenceFileDrop(m: m))
    }
}

struct ReferenceFilePage: View {
    @ObservedObject var m: Workspace
    let entry: Entry
    var document: String?
    @State private var selection: String?

    private func citingTitle(_ path: String) -> String {
        if let entry = m.snapshot.entry(at: path) { return entry.title }
        if let draft = m.stockBook.draft, path == draft.path { return draft.title.clean.isEmpty ? "投资判断草稿" : draft.title }
        if let record = historyRecord(path) { return record.title }
        return m.snapshot.pageTitle(path)
    }

    private func historyRecord(_ path: String) -> Judgment? {
        m.stockBook.history.first { path == ".history-" + $0.id.uuidString + ".md" }
    }

    private func openCitation(_ path: String) {
        if let entry = m.snapshot.entry(at: path) { m.go(.entry(entry.id)) }
        else if path == m.stockBook.draft?.path { m.go(.judgmentEditor) }
        else if let record = historyRecord(path), let project = m.project {
            m.go(.overview)
            m.stockHistoryYear[project.id] = Calendar.current.component(.year, from: record.date)
            m.stockHistorySelection[project.id, default: []].insert(record.id)
            m.lastHistoryRecord[project.id] = record.id
            m.historyScrollTarget = record.id
        } else { m.go(.doc(path)) }
    }

    var body: some View {
        let sources = m.snapshot.sources(for: entry)
        let initial = document.map { $0.contains(":") ? $0 : "project:" + $0 }
        let landing = m.searchLanding
        let focusedSource = landing.map { "project:" + $0.path }
        let source = [focusedSource, selection, initial].compactMap { $0 }.first(where: sources.contains)
            ?? sources.first(where: { !MaterialLinks.isWeb($0) }) ?? sources.first
        let file = source.flatMap { MaterialLinks.isWeb($0) ? nil : try? m.assetURL($0) }
        VStack(alignment: .leading, spacing: 0) {
            PageHeading(title: entry.title, category: m.snapshot.isWebReference(entry) ? .webLinks : .kind(.references)) {
                PageActions {
                    let citing = (m.snapshot.citations[entry.id] ?? []).subtracting([entry.path]).sorted()
                    if !citing.isEmpty {
                        Menu {
                            ForEach(citing, id: \.self) { path in
                                Button(citingTitle(path)) { openCitation(path) }
                            }
                        } label: { HeadingMenuLabel("引用页面（\(citing.count)）") }.fixedSize()
                    }
                    if sources.count > 1 {
                        Menu {
                            ForEach(sources, id: \.self) { item in Button(materialLabel(item)) { m.searchLanding = nil; selection = item } }
                        } label: { HeadingMenuLabel("选择来源") }.fixedSize()
                    }
                    Button("关联…") { m.dialog = .relate(entry) }
                    if m.project?.info.stock == nil {
                        Button("引用到 Memo") { m.editDoc("memo.md", append: "[" + entry.title + "](feynman:" + entry.id + ")") }
                    }
                    Menu {
                        Button(entry.core ? "取消核心标记" : "标为核心条目") { m.toggleCore(entry) }
                        if m.project?.info.stock == nil { ReportLinksMenu(m: m, entry: entry) }
                        if let file { Button("在 Finder 中显示") { NSWorkspace.shared.activateFileViewerSelecting([file]) } }
                        let targets = m.snapshot.archiveSources(for: entry)
                        if targets.count == 1, let item = targets.first {
                            Button("保存到知识库 Library") { m.archive(entry, source: item) }
                        } else if !targets.isEmpty {
                            Menu("保存到知识库 Library") {
                                ForEach(targets, id: \.self) { item in Button(materialLabel(item)) { m.archive(entry, source: item) } }
                            }
                        }
                        Button("合并到其他条目…") { m.dialog = .merge(entry) }
                        Button("删除…", role: .destructive) { m.dialog = .remove(entry) }
                    } label: { HeadingMenuLabel("更多") }.fixedSize()
                }
            }
            Divider()
            if let source, MaterialLinks.isWeb(source) {
                Button("打开原网页") { m.attempt { try m.openMaterial(source) } }.buttonStyle(.link).padding()
                Reader(model: m, path: entry.path, bodyText: entry.body, allowsEditing: false)
            } else if let file, fm.fileExists(atPath: file.path) {
                if Workspace.isMarkdown(file), let path = try? m.documentKey(for: file) {
                    if let raw = try? m.text(path) {
                        Reader(model: m, path: path, bodyText: Document(raw).body, allowsEditing: false)
                    } else { Text("无法读取这份 Markdown 文件。").padding() }
                } else if HTMLAttachmentView.supports(file) {
                    HTMLAttachmentPage(url: file, hit: landing, fragment: m.headingFragment).id(m.searchNavigation?.uuidString.appending(file.path) ?? file.path)
                } else if MHTMLPreview.supports(file) {
                    MHTMLPreview(url: file).id(file)
                } else if file.pathExtension.lowercased() == "pdf" {
                    SearchPDFPreview(url:file, occurrence:landing, navigation:m.searchNavigation)
                } else if ["json","txt","csv"].contains(file.pathExtension.lowercased()), let landing,
                          let raw = try? String(contentsOf: file, encoding: .utf8) {
                    SearchTextPreview(text: raw, hit:landing).id(m.searchNavigation)
                } else if ["json", "txt", "csv"].contains(file.pathExtension.lowercased()),
                          let raw = try? String(contentsOf: file, encoding: .utf8) {
                    ScrollView([.horizontal, .vertical]) {
                        Text(verbatim: raw).font(.system(.body, design: .monospaced)).textSelection(.enabled).padding()
                    }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                } else {
                    FilePreview(url: file).id(file).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else if source != nil { Text("文件尚未同步或已移走。").padding() }
            else { Reader(model: m, path: entry.path, bodyText: entry.body, allowsEditing: false) }
        }.frame(maxHeight: .infinity, alignment: .top).modifier(ReferenceFileDrop(m: m))
    }
}

struct HTMLAttachmentPage: View {
    let url: URL
    let hit: SearchOccurrence?
    let fragment: String?
    @State private var reading = false

    var body: some View {
        VStack(spacing: 0) {
            if reading {
                HStack {
                    Button("返回交互页面") { reading = false }
                    Spacer()
                }.padding(6)
                if let hit, let raw = try? String(contentsOf: url, encoding: .utf8) {
                    SearchTextPreview(text: ProjectSearchIndex.htmlText(raw), hit: hit)
                } else {
                    HTMLAttachmentView(url: url)
                }
            } else {
                HTMLReportHost(file: url, fragment: fragment, match: hit?.match ?? "", reading: $reading)
            }
        }.frame(maxWidth:.infinity, maxHeight:.infinity)
    }
}

private struct FilePreview: NSViewRepresentable {
    let url: URL
    func makeNSView(context: Context) -> QLPreviewView {
        let preview = QLPreviewView(frame: .zero, style: .normal)!
        preview.previewItem = url as NSURL
        return preview
    }
    func updateNSView(_ view: QLPreviewView, context: Context) {}
}

extension Workspace {
    func openMaterial(_ original: String) throws {
        let source = snapshot.archivedDestinations[original] ?? original
        if let url = URL(string: source), ["https", "http"].contains(url.scheme?.lowercased() ?? "") {
            guard NSWorkspace.shared.open(url) else { throw Failure("无法打开来源网址。") }
        } else { try openAsset(assetURL(source)) }
    }
}

private struct SearchPDFPreview: NSViewRepresentable {
    let url: URL
    let occurrence: SearchOccurrence?
    let navigation: UUID?
    final class Coordinator { var last: UUID? }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        return view
    }
    func updateNSView(_ view: PDFView, context: Context) {
        if view.document?.documentURL != url { view.document = PDFDocument(url:url) }
        guard context.coordinator.last != navigation else { return }
        context.coordinator.last = navigation
        guard let hit = occurrence, let number = hit.page, let page = view.document?.page(at:number-1),
              let text = page.string, hit.start + hit.length <= text.utf16.count,
              let selection = page.selection(for:NSRange(location:hit.start,length:hit.length)) else {
            view.clearSelection()
            if navigation != nil, let first = view.document?.page(at: 0) { view.go(to: first) }
            return
        }
        view.setCurrentSelection(selection,animate:false)
        view.go(to:selection)
    }
}

private struct SearchTextPreview: NSViewRepresentable {
    let text: String
    let hit: SearchOccurrence
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        guard let view = scroll.documentView as? NSTextView else { return scroll }
        view.isEditable = false
        view.string = text
        view.font = .monospacedSystemFont(ofSize:13,weight:.regular)
        let range = NSRange(location:hit.start,length:hit.length)
        if NSMaxRange(range) <= text.utf16.count {
            view.textStorage?.addAttribute(.backgroundColor,value:NSColor.systemYellow.withAlphaComponent(0.45),range:range)
            DispatchQueue.main.async { view.scrollRangeToVisible(range) }
        }
        return scroll
    }
    func updateNSView(_ view: NSScrollView, context: Context) {}
}
