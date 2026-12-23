import SwiftUI
import AppKit
import Combine

// SimaQ's Tana Light paper and sidebar use neutral sRGB grays.
let paper = Color(.sRGB, white: 244.0 / 255, opacity: 1)
let rail = Color(.sRGB, white: 238.0 / 255, opacity: 1)
let leaf = Color(red: 0.29, green: 0.35, blue: 0.45)
let ink = Color(.sRGB, white: 0.22, opacity: 1)
extension Kind {
    var tint: Color {
        switch self { case .concepts: return Color(red: 0.49,green: 0.39,blue: 0.65)
        case .events: return Color(red: 0.68,green: 0.41,blue: 0.26)
        case .entities: return Color(red: 0.32,green: 0.48,blue: 0.60)
        case .questions: return Color(red: 0.58,green: 0.46,blue: 0.19)
        default: return leaf }
    }
}
struct Tag: View {
    var text: String; var color: Color = leaf
    var body: some View { Text(text).font(.system(size: 10, weight: .medium)).foregroundStyle(color).padding(.horizontal,6).padding(.vertical,3).background(color.opacity(0.09), in: RoundedRectangle(cornerRadius: 4)) }
}
struct Primary: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13, weight: .medium)).padding(.horizontal,14).padding(.vertical,8).foregroundStyle(.white).background(.tint.opacity(configuration.isPressed ? 0.75 : 1), in: RoundedRectangle(cornerRadius: 7))
    }
}
@MainActor final class FeynmanDelegate: NSObject, NSApplicationDelegate {
    weak var workspace: Workspace?
    func applicationWillTerminate(_ notification: Notification) { workspace?.aiRun?.cancel() }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard workspace?.finishInlineNote() != false else { return .terminateCancel }
        guard let cleanup = workspace?.noteImages.cleanup else { return .terminateNow }
        Task {
            await cleanup.value
            sender.reply(toApplicationShouldTerminate:true)
        }
        return .terminateLater
    }
}

#if !FEYNMAN_TESTS
@main
#endif
struct FeynmanApp: App {
    @NSApplicationDelegateAdaptor(FeynmanDelegate.self) private var delegate
    @StateObject var model = Workspace()
    @ObservedObject private var shortcuts = ShortcutStore.shared
    var body: some Scene {
        Window("Feynman", id: "workspace") {
            MainView(model: model).onAppear { delegate.workspace = model }.frame(minWidth: 790, minHeight: 530).preferredColorScheme(.light).tint(leaf)
        }.windowStyle(.hiddenTitleBar).defaultSize(width: 1150, height: 770)
        .commands {
            CommandGroup(replacing: .newItem) { Button("New Project…") { model.dialog = .create }.keyboardShortcut(shortcuts[.newProject].shortcut) }
            CommandGroup(replacing: .appSettings) { Button("Settings…") { model.dialog = .settings }.keyboardShortcut(",") }
            MarkdownCommands(model: model)
            HistoryCommands(model: model)
            CommandMenu("Research") {
                Button("Atlas") { model.home() }.keyboardShortcut(shortcuts[.atlas].shortcut)
                Button("Refresh Files") { model.refresh() }.keyboardShortcut(shortcuts[.refresh].shortcut)
                if model.project?.info.stock == nil {
                    Button { model.researchProject() } label: {
                        if model.hasPreflight { Text("Continue Project Research…") } else { Text("Start Preliminary Research") }
                    }.disabled(model.project == nil)
                } else {
                    ForEach(CompanyTask.allCases) { task in
                        Button(task.title + "…") { model.launchCompany(task) }
                            .disabled(task == .thesis && model.stockBook.history.isEmpty)
                    }
                }
            }
        }
    }
}

private struct EditingNavigationKeys: FocusedValueKey { typealias Value = Bool }
extension FocusedValues {
    var editingNavigationKeys: Bool? {
        get { self[EditingNavigationKeys.self] }
        set { self[EditingNavigationKeys.self] = newValue }
    }
}
private struct HistoryCommands: Commands {
    @ObservedObject var model: Workspace
    @ObservedObject var shortcuts = ShortcutStore.shared
    @FocusedValue(\.editingNavigationKeys) var editing
    var body: some Commands {
        let backEnabled = model.canGoBack && model.dialog == nil
        let forwardEnabled = model.canGoForward && model.dialog == nil
        let usingArrows = editing != true && model.inlineNote == nil
        CommandMenu("History") {
            Button("Back") { model.navigate(.back) }.keyboardShortcut(shortcuts[.back].shortcut).disabled(!backEnabled)
            Button("Forward") { model.navigate(.forward) }.keyboardShortcut(shortcuts[.forward].shortcut).disabled(!forwardEnabled)
            Divider()
            Button("Go to First Page") { model.navigate(.first) }.keyboardShortcut(.leftArrow)
                .disabled(!backEnabled || !usingArrows)
            Button("Go to Last Page") { model.navigate(.last) }.keyboardShortcut(.rightArrow)
                .disabled(!forwardEnabled || !usingArrows)
        }
    }
}

struct MainView: View {
    @ObservedObject var model: Workspace
    @State private var sidebar = true
    @State private var searchFocusRequest = 0
    @FocusState private var searchFocused: Bool
    @State private var historyKeyMonitor: Any?
    @AppStorage("outlineWidth") private var outlineWidth = 236.0
    @AppStorage("relationsWidth") private var relationsWidth = 0.0
    @AppStorage("judgmentWidth") private var judgmentWidth = 380.0
    let timer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()
    var body: some View {
        GeometryReader { geometry in
            let accent = model.companyAccent(for: model.place)
            let maxOutline = max(155, min(490, geometry.size.width - 555))
            let outline = max(155, min(outlineWidth, maxOutline))
            let available = geometry.size.width - (sidebar ? outline + 9 : 0)
            let maxRelations = max(220, available - 303)
            let preferred = relationsWidth > 0 ? relationsWidth : min(780, max(465, available * 0.49))
            let relations = max(220, min(preferred, maxRelations))
            HStack(spacing: 0) {
            if sidebar {
                Sidebar(searchFocused: $searchFocused, m: model, focusRequest: searchFocusRequest)
                    .padding(.top, geometry.safeAreaInsets.top).frame(width: outline).background(rail)
                PaneDivider(label: "大纲宽度", width: outline, direction: 1) {
                    outlineWidth = max(155, min($0, maxOutline))
                }
            }
            VStack(spacing: 0) {
                HStack(spacing: 3) {
                    Button { sidebar.toggle() } label: { Image(systemName:"sidebar.left") }.help("切换大纲")
                    if !sidebar && model.project != nil {
                        Button { model.home(); sidebar = true } label: { Image(systemName: "house").foregroundStyle(PageCategory.atlas.color) }.help("Atlas")
                    }
                    if model.project != nil || model.canGoBack || model.canGoForward {
                        Button { if model.canGoBack { model.navigate(.back) } else { model.home() } } label: { Image(systemName:"chevron.left") }.help(model.canGoBack ? "返回上一页" : "返回项目列表")
                        Button { model.navigate(.forward) } label: { Image(systemName:"chevron.right") }.help("前进").disabled(!model.canGoForward)
                    }
                    HStack(spacing: 7) {
                        if let company = model.project, company.info.stock != nil {
                            StockWindowTitle(company: company)
                        } else {
                            Text(model.project?.info.title ?? PageCategory.atlas.label)
                                .foregroundStyle(model.project == nil ? PageCategory.atlas.color : leaf)
                        }
                    }.lineLimit(1)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                        .overlay(WindowTitleSurface())
                    if let p = model.project {
                        if p.info.stock != nil { StockTopicsButton(m: model, company: p).id(p.id) }
                        Button { model.copyEvidence(model.displayedEntry?.title ?? model.currentNotePath.map(documentLabel) ?? p.info.title, target: model.place.key) } label: { Image(systemName:"link") }.help("复制此页的 Markdown 研究链接")
                        Button { NSWorkspace.shared.activateFileViewerSelecting([p.url]) } label: { Image(systemName:"folder") }.help("在 Finder 中显示项目")
                        Button { if model.displayedEntry != nil { model.showEntryRelations.toggle() } else { model.inspect.toggle() } } label: { Image(systemName:"sidebar.right") }.help(model.isCompany && model.displayedEntry?.kind == .questions ? "显示判断栏与关系图" : "显示关联与出处")
                    }
                    Button { model.dialog = .settings } label: { Label("Settings", systemImage:"gearshape").labelStyle(.titleAndIcon) }.buttonStyle(.borderless).fixedSize().help("Settings")
                }.buttonStyle(ToolbarIconStyle()).foregroundStyle(leaf)
                    .padding(.leading, !sidebar && geometry.safeAreaInsets.top > 0 ? 82 : 14)
                    .padding(.trailing, 14).frame(height: 40)

                Divider()
                VSplitView {
                    HStack(spacing: 0) {
                        Group {
                            if let p = model.project { ProjectDetail(m:model,p:p) } else { LibraryView(m:model) }
                        }.frame(minWidth: 260, maxWidth: .infinity, maxHeight: .infinity)
                        if model.showEntryRelations, let entry = model.displayedEntry, model.project != nil,
                           model.isCompany && entry.kind == .questions {
                            // A company question keeps the body wide: the judgment pane has its own, narrower width.
                            let judgment = max(300, min(judgmentWidth, maxRelations))
                            PaneDivider(label: "判断栏宽度", width: judgment, direction: -1) {
                                judgmentWidth = max(300, min($0, maxRelations))
                            }
                            CompanyQuestionPane(m: model, entry: entry, graphWidth: judgment - 32).frame(width: judgment)
                        } else if model.showEntryRelations, let entry = model.displayedEntry, model.project != nil {
                            PaneDivider(label: "关系图宽度", width: relations, direction: -1) {
                                relationsWidth = max(220, min($0, maxRelations))
                            }
                            ScrollView {
                                EntryRelations(model: model, entry: entry, graphWidth: relations - 32).padding(16)
                            }.frame(width: relations)
                        } else if model.inspect, model.project != nil {
                            PaneDivider(label: "出处栏宽度", width: relations, direction: -1) {
                                relationsWidth = max(220, min($0, maxRelations))
                            }
                            Inspector(m:model).frame(width: relations)
                        }
                    }.environment(\.activeAccent, accent)
                    .tint(accent?.color ?? leaf)
                    .frame(minHeight:170)
                }
                if let run = model.aiRun, run.project.id == model.project?.id { AIRunBar(m: model, run: run) }
                if !model.notice.isEmpty || !model.snapshot.issues.isEmpty {
                    HStack { Text(model.notice.isEmpty ? model.snapshot.issues.joined(separator:" · ") : model.notice).font(.caption); Spacer(); Button("关闭") { model.notice = ""; model.snapshot.issues = [] }.buttonStyle(.plain) }.padding(8).background(rail)
                }
            }.background(paper)
            }.ignoresSafeArea(.container, edges: .top)
        }.foregroundStyle(ink).onReceive(NotificationCenter.default.publisher(for: .focusProjectSearch)) { _ in sidebar = true; searchFocusRequest += 1 }.onReceive(timer) { _ in model.poll() }
        .onAppear {
            guard historyKeyMonitor == nil else { return }
            historyKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                guard let window = event.window, window === NSApp.mainWindow, window.isKeyWindow,
                      window.attachedSheet == nil, NSApp.modalWindow == nil, model.dialog == nil,
                      (model.project != nil || model.canGoBack || model.canGoForward) else { return event }
                let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
                if event.keyCode == 53, modifiers.isEmpty, searchFocused {
                    if (window.firstResponder as? NSTextInputClient)?.hasMarkedText() == true { return event }
                    if !event.isARepeat, model.escapeSearch() { searchFocused = false }
                    return nil
                }
                let combo = KeyCombo(event: event), shortcuts = ShortcutStore.shared
                if combo == shortcuts[.findInPage], let content = window.contentView,
                   HTMLReportHost.focusSearch(in:content) { return nil }
                let move: HistoryMove
                switch combo {
                case shortcuts[.back]: move = .back
                case shortcuts[.forward]: move = .forward
                default:
                    guard modifiers == .command else { return event }
                    guard event.specialKey == .leftArrow || event.specialKey == .rightArrow else { return event }
                    if model.inlineNote != nil { return event }
                    if let editor = window.firstResponder as? NSTextView, editor.isEditable { return event }
                    move = event.specialKey == .leftArrow ? .first : .last
                }
                model.navigate(move)
                return nil
            }
        }
        .onDisappear {
            if let historyKeyMonitor { NSEvent.removeMonitor(historyKeyMonitor); self.historyKeyMonitor = nil }
        }
        .sheet(item: $model.dialog) { dialog in Panels(m:model,dialog:dialog).preferredColorScheme(.light).tint(leaf) }
        .onChange(of:model.error) { _, msg in
            if let msg { DispatchQueue.main.async { let alert = NSAlert(); alert.messageText = "未能完成操作"; alert.informativeText = msg; alert.addButton(withTitle:"好"); alert.runModal(); model.error = nil } }
        }
    }
}
// Only the navigation title and the native title strip above the fixed toolbar can zoom the window.
struct WindowTitleSurface: NSViewRepresentable {
    final class NavigationBar: NSView {
        private var monitor: Any?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
                guard let self, let window = self.window, event.window === window,
                      event.clickCount == 2, window.attachedSheet == nil,
                      !window.styleMask.contains(.fullScreen), !self.isHiddenOrHasHiddenAncestor else { return event }
                let title = self.convert(self.visibleRect.intersection(self.bounds), to: nil)
                guard !title.isEmpty else { return event }
                let point = event.locationInWindow
                if !title.contains(point) {
                    // fullSizeContentView can extend behind the native title bar. The
                    // toolbar's top edge also bounds the band in window coordinates.
                    guard point.y >= max(title.maxY, window.contentLayoutRect.maxY),
                          point.y < window.frame.height else { return event }
                    for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                        if let button = window.standardWindowButton(kind), !button.isHidden,
                           button.bounds.contains(button.convert(point, from: nil)) { return event }
                    }
                }
                window.performZoom(nil)
                return nil
            }
        }
        override var mouseDownCanMoveWindow: Bool { false }
        override func mouseDown(with event: NSEvent) {
            guard let window, visibleRect.contains(convert(event.locationInWindow, from: nil)) else { return }
            if event.clickCount == 2 { window.performZoom(nil) }
            else { window.performDrag(with: event) }
        }
    }
    func makeNSView(context: Context) -> NavigationBar { NavigationBar() }
    func updateNSView(_ view: NavigationBar, context: Context) {}
}
private struct PaneDivider: View {
    let label: String
    let width: CGFloat
    let direction: CGFloat
    let change: (CGFloat) -> Void
    @State private var origin: CGFloat?
    @State private var hovered = false

    var body: some View {
        ZStack {
            Rectangle().fill(Color.gray.opacity(0.28)).frame(width: 1)
            if hovered || origin != nil {
                Capsule().fill(leaf.opacity(0.65)).frame(width: 3, height: 32)
            }
        }.frame(width: 9).frame(maxHeight: .infinity)
        .background(paper).contentShape(Rectangle())
        .onHover { inside in
            hovered = inside
            if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
        }
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .onChanged { drag in
                let start = origin ?? width
                if origin == nil { origin = start }
                change(start + direction * drag.translation.width)
            }
            .onEnded { _ in origin = nil })
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label).accessibilityValue("\(Int(width)) 点")
        .accessibilityAdjustableAction { step in change(width + (step == .increment ? 24 : -24)) }
        .help("拖动调整" + label)
    }
}

private struct StockWindowTitle: View {
    let company: ProjectAt
    private var name: some View {
        Text(verbatim: company.stockDisplayName)
            .font(.system(size: 17, weight: .bold, design: .serif))
            .foregroundStyle(Color(red: 0.09, green: 0.26, blue: 0.23))
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                name
                if let ticker = company.info.stock?.ticker.clean, !ticker.isEmpty {
                    Text(verbatim: ticker).font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(leaf)
                }
            }.fixedSize()
            name
        }
        .lineLimit(1).padding(.horizontal, 9).padding(.vertical, 3)
        .background(PageCategory.stock.color.opacity(0.075), in: RoundedRectangle(cornerRadius: 5))
    }
}

private struct ToolbarIconStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(width: 26, height: 26)
            .contentShape(Rectangle())
            .modifier(ButtonHighlight(selected: false, color: leaf, pressed: configuration.isPressed))
    }
}

private struct OutlineLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon.frame(width: 18)
            configuration.title
        }
    }
}

struct SidebarDisclosure: View {
    let expanded: Bool
    let title: String
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            Image(systemName: expanded ? "chevron.down" : "chevron.right")
                .font(.caption2).frame(width: 16, height: 18)
        }
        .buttonStyle(SidebarLinkStyle(fullWidth: false, horizontalInset: 3))
        .accessibilityLabel((expanded ? "收起" : "展开") + title)
        .help((expanded ? "收起" : "展开") + title)
    }
}

struct SidebarLinkStyle: ButtonStyle {
    var selected = false
    var color = leaf
    var fullWidth = true
    var horizontalInset: CGFloat = 6
    var verticalInset: CGFloat = 4

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(maxWidth: fullWidth ? .infinity : nil, alignment: .leading)
            .padding(.horizontal, horizontalInset)
            .padding(.vertical, verticalInset)
            .contentShape(Rectangle())
            .modifier(ButtonHighlight(selected: selected, color: color, pressed: configuration.isPressed))
    }
}

private struct ButtonHighlight: ViewModifier {
    var selected: Bool
    var color: Color
    var pressed: Bool
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovered = false

    func body(content: Content) -> some View {
        let opacity = pressed ? 0.32 : selected ? (hovered ? 0.28 : 0.18) : (hovered ? 0.12 : 0)
        content.opacity(isEnabled ? 1 : 0.4)
            .background(color.opacity(isEnabled ? opacity : 0), in: RoundedRectangle(cornerRadius: 5))
            .onHover { hovered = $0 }
    }
}

struct Sidebar: View {
    @FocusState.Binding var searchFocused: Bool
    @State private var collapsedResults = Set<String>()
    @State private var rowLimits: [String:Int] = [:]
    @ObservedObject var m: Workspace
    var focusRequest = 0
    func row(_ label:String,_ category:PageCategory?,_ place:Place, hover: PageCategory? = nil) -> some View {
        Button { m.go(place) } label: {
            HStack(spacing: 6) {
                if let category { CategoryTag(category: category, compact: true) }
                Text(label).lineLimit(1)
                Spacer()
            }
        }.buttonStyle(SidebarLinkStyle(selected: m.place == place, color: (hover ?? category)?.color ?? leaf, verticalInset: 6))
        .pageLinkDrag(m.pageLink(label, place))
    }
    func toggle(_ name: String) {
        if m.expanded.contains(name) { m.expanded.remove(name) } else { m.expanded.insert(name) }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:0) {
            HStack(spacing:9) { Image(nsImage: NSApp.applicationIconImage).resizable().interpolation(.high).frame(width:32,height:32); Text("Feynman").font(.system(size:23,weight:.medium,design:.serif)).lineLimit(1).minimumScaleFactor(0.8) }.padding(.leading,18).padding(.top,17).padding(.bottom,20)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button { m.home() } label: {
                Label { Text(verbatim: "Atlas").font(.system(size: 16, weight: .bold)).foregroundStyle(ink) } icon: {
                    Image(systemName: "house").foregroundStyle(PageCategory.atlas.color)
                }
            }.buttonStyle(SidebarLinkStyle(selected: m.project == nil, color: PageCategory.atlas.color, horizontalInset: 8, verticalInset: 8)).pageLinkDrag(PageLink(title: "Atlas", href: "feynman://atlas", detail: "Atlas")).padding(.horizontal,10)
            Divider().padding(.vertical,8)
            if m.project != nil {
                HStack(spacing: 4) {
                    TextField("搜索标题和正文", text: $m.search).focused($searchFocused).task(id: focusRequest) { if focusRequest > 0 { searchFocused = true } }.focusedValue(\.editingNavigationKeys, true)
                        .textFieldStyle(.roundedBorder)
                        .onExitCommand {
                            if searchFocused, m.escapeSearch() { searchFocused = false }
                        }
                        .onChange(of: searchFocused) { _, focused in if !focused { m.leaveEmptySearch() } }
                    if !m.search.isEmpty {
                        Button { m.search = ""; m.searchDocument = nil } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(.secondary).help("清空搜索")
                    }
                }.padding(.horizontal,12).padding(.bottom,8)
                SearchSettingsMenu(m: m).padding(.horizontal, 12).padding(.bottom, 6)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        let retained = m.retainedItems
                        let pinned = Set(retained.map(\.id))
                        if m.search.clean.isEmpty {
                            if m.project?.info.stock == nil && !retained.isEmpty {
                                Text("已保留").font(.caption.bold()).foregroundStyle(.secondary)
                                ForEach(retained) { item in searchRow(item, snippet: nil, pinned: true) }
                                Divider().padding(.vertical, 6)
                            }
                            if m.isCompany {
                                Button { m.go(.overview) } label: {
                                    Label {
                                        Text(verbatim: PageCategory.compass.label)
                                            .font(.system(size: 13, weight: .semibold)).foregroundStyle(ink)
                                    } icon: { Image(systemName: "house").foregroundStyle(PageCategory.stock.color) }
                                    .labelStyle(OutlineLabelStyle())
                                }.buttonStyle(SidebarLinkStyle(selected: m.place == .overview, color: PageCategory.stock.color, verticalInset: 6))
                                    .pageLinkDrag(m.pageLink(PageCategory.compass.label, .overview))
                                    .help("打开公司首页").accessibilityIdentifier("stock.home")
                                    .padding(.bottom, 4)
                                CompanyOutline(m: m).labelStyle(OutlineLabelStyle())
                            } else { outline }
                        } else {
                            HStack {
                                if m.searchPending || m.indexing || m.indexingOthers { Text("正在搜索…") }
                                else { Text("搜索结果（\(m.searchHits.count)）") }
                                Spacer()
                                if m.searchHits.contains(where: { $0.owner == nil && !pinned.contains($0.id) }) {
                                    Button("保留全部") { m.retainSearchItems(m.searchHits.filter { $0.owner == nil }.map(\.item)) }
                                }
                            }.font(.caption).foregroundStyle(.secondary).padding(.vertical, 4)
                            if m.searchHits.isEmpty && !m.searchPending && !m.indexing && !m.indexingOthers {
                                Text("没有匹配的条目").font(.callout).foregroundStyle(.secondary).padding(.vertical, 8)
                            }
                            ForEach(m.searchHits) { hit in
                                VStack(alignment:.leading, spacing:2) {
                                    HStack(spacing:2) {
                                        searchRow(hit.item, snippet: hit.aliasRanges.isEmpty ? nil : hit.snippet, pinned:pinned.contains(hit.id), hit:hit)
                                        Text(String(hit.occurrences.count + (hit.titleMatch ? 1 : 0))).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                        SidebarDisclosure(expanded: !collapsedResults.contains(hit.id), title: hit.item.title) {
                                            if !collapsedResults.insert(hit.id).inserted { collapsedResults.remove(hit.id) }
                                        }
                                    }
                                    if !collapsedResults.contains(hit.id) {
                                        ForEach(Array(hit.occurrences.prefix(rowLimits[hit.id] ?? 5).enumerated()),id:\.offset) { _, o in
                                            Button { m.openSearchOccurrence(hit,o) } label: {
                                                VStack(alignment:.leading,spacing:2) {
                                                    if let page = o.page { Text("第 \(page) 页").foregroundStyle(.secondary) }
                                                    highlighted(o.before + o.match + o.after, ranges: [NSRange(location: o.before.utf16.count, length: o.match.utf16.count)]).lineLimit(2)
                                                }.font(.caption).foregroundStyle(.secondary)
                                            }.buttonStyle(SidebarLinkStyle(selected:m.searchLanding == o)).pageLinkDrag(hit.owner == nil ? m.pageLink(hit.item) : nil).padding(.leading,14)
                                        }
                                        if hit.occurrences.count > (rowLimits[hit.id] ?? 5) {
                                            Button("显示更多") { rowLimits[hit.id,default:5] += 25 }.buttonStyle(.link).padding(.leading,18)
                                        }
                                    }
                                    Divider()
                                }
                            }
                        }
                    }.padding(.horizontal,10)
                }
            } else {
                AtlasSidebar(m: m)
            }
            Spacer(minLength:4)
            Divider()
            Button { m.dialog = .settings } label: { Label { Text(m.root?.lastPathComponent ?? "选择工作目录") } icon: { Image(systemName: "folder") }.lineLimit(1) }.buttonStyle(SidebarLinkStyle()).foregroundStyle(.secondary).padding(8)
        }.font(.system(size:13)).onChange(of:m.search) { collapsedResults.removeAll(); rowLimits.removeAll() }
    }
    @ViewBuilder private var outline: some View {
        row(PageCategory.roadmap.label,.roadmap,.overview)
        row("我的 Memo",.memo,.doc("memo.md"))
        Divider().padding(.vertical,7)
        HStack(spacing: 2) {
            Button { if let report = m.snapshot.reports.last { m.go(.doc(report)) } else { m.go(.preliminary) } } label: {
                HStack {
                    Label { Text("Preliminary") } icon: { CategoryTag(category: .report, compact: true) }
                        .labelStyle(OutlineLabelStyle())
                    Spacer()
                    Text("\(m.snapshot.reports.count)").foregroundStyle(.secondary)
                }
            }.buttonStyle(SidebarLinkStyle())
                .pageLinkDrag(m.pageLink("Preliminary", m.snapshot.reports.last.map(Place.doc) ?? .preliminary))
            SidebarDisclosure(expanded: m.expanded.contains("reports"), title: "Preliminary") { toggle("reports") }
        }
        if m.expanded.contains("reports") { ForEach(m.snapshot.reports,id:\.self) { r in row(m.snapshot.pageTitle(r),nil,.doc(r), hover: .report).padding(.leading,40) } }
        ForEach(Kind.allCases) { k in
            let entries = m.snapshot.entries.filter { $0.kind == k }
            HStack(spacing:3) {
                Button { m.go(.group(k)); m.expanded.insert(k.rawValue) } label: {
                    HStack(spacing: 6) { CategoryTag(category: .kind(k), compact: true); Text(k.englishLabel).lineLimit(1).minimumScaleFactor(0.85); Spacer(minLength: 1); Text("\(entries.count + (k == .references ? m.snapshot.unlistedMaterials.count : 0))").font(.caption).foregroundStyle(.secondary) }
                }.buttonStyle(SidebarLinkStyle(selected: m.place == .group(k), color: PageCategory.kind(k).color))
                    .pageLinkDrag(m.pageLink(k.englishLabel, .group(k)))
                if k == .references {
                    Menu { AddReferenceActions(m: m) } label: { Image(systemName: "plus").font(.caption) }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("添加参考资料")
                } else {
                    Button { m.dialog = .editor(Editor(entry:Entry(kind:k,title:""))) } label:{ Image(systemName:"plus").font(.caption) }.buttonStyle(SidebarLinkStyle(fullWidth: false, horizontalInset: 3)).help("添加 " + k.englishLabel)
                }
                SidebarDisclosure(expanded: m.expanded.contains(k.rawValue), title: k.englishLabel) { toggle(k.rawValue) }
            }
            .modifier(ReferenceFileDrop(m: m, enabled: k == .references))
            if m.expanded.contains(k.rawValue) {
                if k == .references {
                    row("网页链接", .webLinks, .webLinks).padding(.leading, 27).modifier(ReferenceFileDrop(m: m))
                    ForEach(m.snapshot.unlistedMaterials.filter { !MaterialLinks.isWeb($0) },id:\.self) { path in
                        Button { m.attempt { m.go(.entry(try m.registerMaterial(path).id)) } } label: { Text((path as NSString).lastPathComponent).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle()) }.buttonStyle(SidebarLinkStyle(color: PageCategory.kind(k).color)).padding(.leading,42)
                            .pageLinkDrag(.material(path))
                            .contextMenu { Button("删除…", role: .destructive) { m.dialog = .removeMaterial(path) } }
                    }
                }
                if k.supportsChildren {
                    ForEach(entries.filter { m.snapshot.hierarchy.parentID(of: $0) == nil }) { root in
                        EntryTreeBranch(m: m, root: root)
                    }
                } else {
                    ForEach(entries.filter { !m.snapshot.isWebReference($0) }) { e in
                        // Companies with their own stock project stand out in the Stocks color.
                        let studied = k == .entities && m.stock(for: e) != nil
                        let tint = (studied ? PageCategory.stock : .kind(k)).color
                        Button { m.go(.entry(e.id)) } label: {
                            HStack(spacing:6) {
                                Text((e.core ? "★ " : "") + e.title).fontWeight(e.core ? .bold : studied ? .semibold : .regular)
                                    .foregroundStyle(studied ? tint : Color.primary).lineLimit(1); Spacer(minLength:0)
                                if e.origin == "预研提取" { Tag(text:e.origin,color:Color(white: 0.42)) }
                            }
                        }.buttonStyle(SidebarLinkStyle(selected: m.place == .entry(e.id), color: tint))
                            .background(tint.opacity(studied ? 0.10 : 0), in: RoundedRectangle(cornerRadius: 5))
                            .padding(.leading,42).help(studied ? e.title + " · 已建立个股深研" : e.title).contextMenu { EntryActions(m: m, entry: e) }
                            .pageLinkDrag(m.pageLink(e.title, .entry(e.id)))
                    }
                }
            }
        }
        Divider().padding(.vertical,7)
        row("过程日志",.log,.doc("log.md"))
    }

    private func highlighted(_ text: String, ranges: [NSRange]) -> Text {
        var value = AttributedString(text)
        for range in ranges {
            guard let indices = Range(range, in: text), let span = Range(indices, in: value) else { continue }
            value[span].backgroundColor = Color(red: 1, green: 0.84, blue: 0.39)
            value[span].foregroundColor = Color(white: 0.12)
        }
        return Text(value)
    }

    private func searchRow(_ item: ProjectSearchItem, snippet: String?, pinned: Bool, hit: ProjectSearchHit? = nil) -> some View {
        let foreign = hit?.owner != nil
        let core: Bool = { if !foreign, case .entry(let id) = item.target { return m.snapshot.resolve(id)?.core == true }; return false }()
        let selected: Bool = {
            if foreign { return false }
            switch item.target {
            case .entry(let id): return m.place == .entry(id)
            case .document(let path): return m.place == .doc(path)
            case .material: return false
            }
        }()
        return HStack(alignment: .top, spacing: 4) {
            Button { if let hit { m.openSearchOccurrence(hit,nil) } else { m.openSearchItem(item) } } label: {
                HStack(alignment: .top, spacing: 6) {
                    VStack(alignment: .leading, spacing: 3) {
                        if let owner = hit?.owner {
                            Text(owner.info.stock == nil ? owner.info.title : owner.stockLabel).font(.caption).foregroundStyle(PageCategory.project.color).lineLimit(1)
                        }
                        (Text(core ? "★ " : "") + highlighted(item.title, ranges: hit?.titleRanges ?? [])).fontWeight(core ? .bold : .regular).lineLimit(2)
                        if let snippet { highlighted(snippet, ranges: hit?.aliasRanges ?? []).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                    }
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.buttonStyle(SidebarLinkStyle(selected: selected)).help(item.title)
                .pageLinkDrag(foreign ? nil : m.pageLink(item))
            if !foreign {
                Button {
                    if pinned { m.removeRetainedItem(item) } else { m.retainSearchItems([item]) }
                } label: { Image(systemName: pinned ? "pin.fill" : "pin") }
                    .buttonStyle(SidebarLinkStyle(fullWidth: false, horizontalInset: 3)).foregroundStyle(pinned ? leaf : .secondary)
                    .help(pinned ? "取消保留" : "保留在左侧")
            }
        }
        .contextMenu {
            if !foreign, case .entry(let id) = item.target, let entry = m.snapshot.resolve(id) {
                EntryActions(m: m, entry: entry)
            }
        }
    }

}
/// Where and how the sidebar searches. The label sums up the current choice.
struct SearchSettingsMenu: View {
    @ObservedObject var m: Workspace
    private enum Scope: Hashable { case project, page, all }

    private var scope: Binding<Scope> {
        Binding { m.searchAll ? .all : m.searchDocument != nil ? .page : .project } set: { value in
            if m.searchAll != (value == .all) { m.searchAll = value == .all }
            let path = value == .page ? m.searchDocument ?? m.currentNotePath : nil
            if m.searchDocument != path { m.searchDocument = path }
        }
    }
    private func includes(_ key: String) -> Binding<Bool> {
        Binding { !m.searchOptions.excluded.contains(key) } set: { on in
            if on { m.searchOptions.excluded.remove(key) } else { m.searchOptions.excluded.insert(key) }
        }
    }
    private var summary: String {
        let place = m.searchAll ? "全部项目" : m.searchDocument.map { "「" + m.searchTitle(of: $0) + "」" } ?? "当前项目"
        return place + " · " + m.searchOptions.field.rawValue + (m.searchOptions.strict || !m.searchOptions.excluded.isEmpty ? " · 有筛选" : "")
    }

    var body: some View {
        Menu {
            Picker("搜索范围", selection: scope) {
                Text("当前项目").tag(Scope.project)
                if m.currentNotePath != nil || m.searchDocument != nil { Text("当前页面").tag(Scope.page) }
                Text("全部项目").tag(Scope.all)
            }.pickerStyle(.inline)
            Picker("匹配位置", selection: $m.searchOptions.field) {
                ForEach(ProjectSearchOptions.Field.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.inline)
            Menu("条目类型") {
                ForEach(Kind.allCases) { Toggle($0.label, isOn: includes($0.rawValue)) }
                Toggle("报告与项目文档", isOn: includes(ProjectSearchOptions.documents))
            }
            Divider()
            Toggle("精确短语", isOn: $m.searchOptions.exact)
            Toggle("区分大小写", isOn: $m.searchOptions.sensitive)
            Toggle("全词匹配", isOn: $m.searchOptions.whole)
            Toggle("正则表达式", isOn: $m.searchOptions.isRegex)
            Divider()
            Button("恢复默认搜索设置") { scope.wrappedValue = .project; m.searchOptions = ProjectSearchOptions() }
        } label: {
            Label { Text(verbatim: summary).lineLimit(1) } icon: { Image(systemName: "slider.horizontal.3") }
        }.menuStyle(.borderlessButton).font(.callout).foregroundStyle(.secondary).help("搜索设置").accessibilityLabel("搜索设置，" + summary)
    }
}

struct LibraryView: View {
    @ObservedObject var m: Workspace
    var body: some View {
        VStack(spacing: 0) {
            PageHeading(title: PageCategory.atlas.label, category: .atlas, showsTag: false) {
                HStack(spacing: 14) {
                    Label { Text("Projects · " + String(m.projects.count)).foregroundStyle(ink) } icon: {
                        Image(systemName: "square.fill").foregroundStyle(PageCategory.project.color)
                    }
                    Label { Text("Stocks · " + String(m.stocks.count)).foregroundStyle(ink) } icon: {
                        Image(systemName: "circle.fill").foregroundStyle(PageCategory.stock.color)
                    }
                }.font(.callout)
            }
            Divider()
            ProjectGraph(model: m, atlas: true)
        }
    }
}
