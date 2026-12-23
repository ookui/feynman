import SwiftUI
import UniformTypeIdentifiers

enum Place: Hashable {
    case company(CompanyPage)
    case judgmentEditor, overview, preliminary, webLinks, group(Kind), entry(String), doc(String)
    var key: String {
        switch self { case .company(let page): return "company:" + page.rawValue; case .judgmentEditor: return "judgment-editor"; case .overview: return "home"; case .preliminary: return "preliminary"; case .webLinks: return "web-links"; case .group(let k): return "group:" + k.rawValue
        case .entry(let id): return "entry:" + id; case .doc(let path): return "doc:" + path }
    }
    init(_ key: String?) {
        guard let key else { self = .overview; return }
        let value = String(key.drop { $0 != ":" }.dropFirst())
        if key.hasPrefix("company:"), let page = CompanyPage(rawValue: value) { self = .company(page) }
        else if key == "judgment-history" { self = .overview }
        else if key == "judgment-editor" { self = .judgmentEditor }
        else if key == "preliminary" { self = .preliminary }
        else if key == "web-links" { self = .webLinks }
        else if key.hasPrefix("doc:") { self = .doc(value) }
        else if key.hasPrefix("entry:") { self = .entry(value) }
        else if key.hasPrefix("group:"), let k = Kind(rawValue: value) { self = .group(k) }
        else { self = .overview }
    }
}
enum HistoryMove { case back, forward, first, last }
private struct Visit {
    var projectID: String?
    var historyRecord: UUID? = nil
    var place: Place
    var anchor: Anchor?
    var passage: [Anchor] = []
    var fragment: String?
}
struct CloudCopy: Identifiable {
    let id = UUID()
    let version: NSFileVersion
    let content: String
}
struct Editor: Identifiable {
    let id = UUID()
    var entry: Entry?
    var path: String?
    var original: String?
    var anchor: Anchor?
    var returnTo: Place?
    var addToMemo = ""
    var cloudCopies: [CloudCopy] = []
}
enum Dialog: Identifiable {
    case create, settings, continueProject, editor(Editor), merge(Entry), relate(Entry), remove(Entry), removeMaterial(String), backlinks(String), cite(Entry)
    case submit(Entry), dependency(Entry), chooseChild(Entry), aiRun(UUID)
    var id: String {
        switch self {
        case .chooseChild(let e): return "choose-child:" + e.id
        case .submit(let e): return "submit:" + e.id
        case .dependency(let e): return "dependency:" + e.id
        case .aiRun(let id): return "ai-run:" + id.uuidString
        case .continueProject: return "continueProject"
        case .create: return "create"
        case .settings: return "settings"
        case .editor(let e): return e.id.uuidString
        case .merge(let e): return "merge:" + e.id
        case .relate(let e): return "relate:" + e.id
        case .removeMaterial(let key): return "remove-material:" + key
        case .remove(let e): return "remove:" + e.id
        case .backlinks(let path): return "backlinks:" + path
        case .cite(let e): return "publish:" + e.id
        }
    }
}
@MainActor final class Workspace: ObservableObject {
    @Published var root: URL?
    @Published var projects: [ProjectAt] = []
    @Published var stocks: [ProjectAt] = []
    @Published var company = CompanyState()
    @Published var aiRun: AIRun?
    @Published var stockBook = StockBook()
    var stockBookOriginal: String?
    @Published var stockHistorySelection: [String: Set<UUID>] = [:]
    var lastHistoryRecord: [String: UUID] = [:]
    @Published var historyScrollTarget: UUID?
    @Published var stockHistoryYear: [String: Int] = [:]
    @Published var project: ProjectAt?
    @Published var snapshot = Snapshot()
    @Published var place: Place = .overview
    @Published var inlineNote: InlineNoteDraft?
    let noteImages = NoteImageFiles()
    var readingPosition: (path: String, offset: Int)?
    @Published var dialog: Dialog?
    @Published var error: String?
    @Published var notice = ""
    @Published var headingFragment: String?
    @Published var focus: Anchor?
    @Published var passage: [Anchor] = []
    @Published var inspect = false {
        didSet { if !inspect && !passage.isEmpty { passage = [] } }
    }
    @Published private(set) var hiddenGraphFilters = PageCategory.defaultHiddenGraphFilters

    func toggleGraphFilter(_ category: PageCategory) {
        guard let project else { return }
        let key = category.graphFilterKey
        if !hiddenGraphFilters.insert(key).inserted { hiddenGraphFilters.remove(key) }
        preferences.set(hiddenGraphFilters.sorted(), forKey: "hiddenGraphFilters." + project.id)
    }

    @Published var showEntryRelations = true
    @Published var revision = 0
    @Published var expanded: Set<String> = [] {
        didSet {
            if let project, project.info.stock == nil, expanded != oldValue { preferences.set(expanded.sorted(), forKey: "outlineExpanded." + project.id) }
        }
    }
    @Published var searchOptions = ProjectSearchOptions() { didSet { updateSearch() } }
    @Published var searchDocument: String? { didSet { updateSearch() } }
    /// Search every project and stock in the working folder, not only the open one.
    @Published var searchAll = false {
        didSet {
            guard searchAll != oldValue else { return }
            if searchAll { rebuildOtherIndexes() } else { othersTask?.cancel(); indexingOthers = false }
            updateSearch()
        }
    }
    @Published private(set) var indexingOthers = false
    private var otherIndexes: [(project: ProjectAt, index: ProjectSearchIndex)] = []
    private var othersTask: Task<Void, Never>?
    let pageFind = PageFind()
    /// The Markdown view that shows the current page, read-only attachments included.
    weak var pageReader: NativeReaderView?

    func searchTitle(of path: String) -> String { snapshot.entry(at: path)?.title ?? snapshot.pageTitle(path) }
    @Published var searchLanding: SearchOccurrence?
    @Published var searchNavigation: UUID?
    weak var noteReader: NativeReaderView?
    private var searchOrigin: Visit?
    @Published var search = "" {
        didSet {
            if searchOrigin == nil, !search.isEmpty, project != nil { searchOrigin = currentVisit }
            updateSearch()
        }
    }

    /// Returns true when the field should relinquish keyboard focus.
    func escapeSearch() -> Bool {
        if !search.isEmpty {
            search = ""
            return false
        }
        guard finishInlineNote() else { return false }
        if var origin = searchOrigin, origin.projectID == project?.id {
            if !valid(origin.place) { origin = Visit(projectID: project?.id, place: .overview) }
            if place != origin.place {
                if valid(place) { previousVisits.append(currentVisit) }
                nextVisits = []
            }
            display(origin)
        }
        searchOrigin = nil
        searchDocument = nil
        return true
    }

    func leaveEmptySearch() {
        if search.isEmpty { searchOrigin = nil }
    }
    @Published private(set) var searchIndex = ProjectSearchIndex()
    @Published private(set) var searchHits: [ProjectSearchHit] = []
    @Published private(set) var searchPending = false
    @Published private(set) var indexing = false
    @Published private(set) var retainedSearchKeys: [String] = []
    private var indexTask: Task<Void, Never>?
    private var searchTask: Task<Void, Never>?

    var retainedItems: [ProjectSearchItem] {
        var seen = Set<String>()
        return retainedSearchKeys.compactMap { searchIndex.itemsByKey[$0] }.filter { seen.insert($0.id).inserted }
    }

    func retainSearchItems(_ items: [ProjectSearchItem]) {
        guard let project else { return }
        var existing = Set(retainedItems.map(\.id))
        retainedSearchKeys += items.filter { existing.insert($0.id).inserted }.map(\.id)
        preferences.set(retainedSearchKeys, forKey: "searchPins." + project.id)
    }

    func removeRetainedItem(_ item: ProjectSearchItem) {
        guard let project else { return }
        retainedSearchKeys.removeAll { $0 == item.id || searchIndex.itemsByKey[$0]?.id == item.id }
        preferences.set(retainedSearchKeys, forKey: "searchPins." + project.id)
    }

    func openSearchItem(_ item: ProjectSearchItem) {
        switch item.target {
        case .entry(let id): if let entry = snapshot.resolve(id) { go(.entry(entry.id)) }
        case .document(let path): go(.doc(path))
        case .material(let source):
            attempt {
                if let file = try? assetURL(source), Self.isWebDocument(file) {
                    try openAsset(file)
                } else {
                    go(.entry(try registerMaterial(source).id))
                }
            }
        }
    }

    func openSearchOccurrence(_ hit: ProjectSearchHit, _ occurrence: SearchOccurrence?) {
        guard finishInlineNote() else { return }
        if let owner = hit.owner {
            let query = search
            open(owner)
            guard project?.id == owner.id else { return }
            var local = hit
            local.owner = nil
            openSearchOccurrence(local, occurrence)
            search = query
            return
        }
        if case .material = hit.item.target { openSearchItem(hit.item) }
        if let occurrence {
            if let entry = snapshot.entry(at: occurrence.path) { go(.entry(entry.id)) }
            else if valid(.doc(occurrence.path)) { go(.doc(occurrence.path)) }
            else { openSearchItem(hit.item) }
            searchLanding = occurrence
        } else { openSearchItem(hit.item) }
        searchNavigation = UUID()
    }

    private func resetSearch(for project: ProjectAt?) {
        searchOrigin = nil
        indexTask?.cancel()
        indexing = false
        searchIndex = ProjectSearchIndex()
        searchDocument = nil
        searchLanding = nil
        search = ""
        retainedSearchKeys = project.flatMap { preferences.stringArray(forKey: "searchPins." + $0.id) } ?? []
        if project == nil { searchAll = false } else if searchAll { rebuildOtherIndexes() }
    }

    private func rebuildOtherIndexes() {
        othersTask?.cancel()
        guard let project else { return }
        let others = (projects + stocks).filter { $0.id != project.id }
        let previous = Dictionary(otherIndexes.map { ($0.project.id, $0.index) }, uniquingKeysWith: { first, _ in first })
        indexingOthers = true
        let worker = Task.detached(priority: .utility) { () -> [(project: ProjectAt, index: ProjectSearchIndex)] in
            var result: [(project: ProjectAt, index: ProjectSearchIndex)] = []
            for item in others {
                if Task.isCancelled { break }
                guard let snapshot = try? Files.scan(item.url) else { continue }
                result.append((item, ProjectSearchIndex(snapshot: snapshot, root: item.url, previous: previous[item.id] ?? ProjectSearchIndex())))
            }
            return result
        }
        othersTask = Task {
            let indexes = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled else { return }
            otherIndexes = indexes
            indexingOthers = false
            updateSearch(clearResults: false)
        }
    }

    private func rebuildSearchIndex(_ project: ProjectAt) {
        indexTask?.cancel()
        indexing = true
        let worker = Task.detached(priority: .utility) { [snapshot, searchIndex] in
            ProjectSearchIndex(snapshot: snapshot, root: project.url, previous: searchIndex)
        }
        indexTask = Task {
            let index = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled else { return }
            searchIndex = index
            indexing = false
            updateSearch(clearResults: false)
        }
    }

    private func updateSearch(clearResults: Bool = true) {
        searchTask?.cancel()
        if clearResults { searchHits = [] }
        searchPending = !search.clean.isEmpty
        guard searchPending else { return }
        let others = searchAll ? otherIndexes.filter { $0.project.id != project?.id } : []
        searchTask = Task { [searchIndex, search, searchOptions, searchDocument] in
            try? await Task.sleep(for: .milliseconds(90))
            guard !Task.isCancelled else { return }
            let worker = Task.detached(priority: .userInitiated) {
                searchIndex.results(search, options: searchOptions, document: searchDocument) + others.flatMap { other in
                    other.index.results(search, options: searchOptions).map { hit in
                        var hit = hit
                        hit.owner = other.project
                        return hit
                    }
                }
            }
            let hits = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled else { return }
            searchHits = hits
            searchPending = false
        }
    }

    @Published private var previousVisits: [Visit] = []
    @Published private var nextVisits: [Visit] = []
    var canGoBack: Bool { !previousVisits.isEmpty }
    var canGoForward: Bool { !nextVisits.isEmpty }
    private var currentVisit: Visit { Visit(projectID: project?.id, historyRecord: place == .overview && isCompany ? project.flatMap { lastHistoryRecord[$0.id] } : nil, place: place, anchor: focus, passage: passage, fragment: headingFragment) }
    var roadmapSurface: ProjectGraph.Surface?
    var generation = 0
    var refreshing = false
    var lastSignature: String?
    private var noteRefresh: Task<Void, Never>?
    private var repeatNoteRefresh = false
    var noteRefreshPending: Bool { noteRefresh != nil }
    private let preferences = UserDefaults.standard
    private let linkConfiguration: URLSessionConfiguration
    init(linkConfiguration: URLSessionConfiguration = .ephemeral, initialRoot: URL? = nil) {
        self.linkConfiguration = linkConfiguration
        let home = fm.homeDirectoryForCurrentUser
        let candidates = ["LakeHouse", "Library/Mobile Documents/com~apple~CloudDocs/LakeHouse"]
        root = initialRoot ?? preferences.string(forKey: "workspace").map { URL(fileURLWithPath: $0) } ?? candidates.map { home.appendingPathComponent($0) }.first { fm.fileExists(atPath: $0.path) }
        refreshProjects()
    }
    func attempt(_ body: () throws -> Void) { do { try body() } catch { self.error = error.localizedDescription } }
    func refreshProjects() {
        guard let root else { return }
        attempt { projects = try Files.projects(root) }
        attempt {
            stocks = try Files.catalog(root, stocks: true)
            if let active = project, active.info.stock != nil, let latest = stocks.first(where: { $0.id == active.id }), latest != active {
                project = latest
            }
        }
    }
    func chooseFolder(_ text: String) -> URL? {
        let panel = NSOpenPanel(); panel.message = text; panel.canChooseFiles = false; panel.canChooseDirectories = true
        return panel.runModal() == .OK ? panel.url : nil
    }
    func setRoot(_ value: URL) {
        guard finishInlineNote() else { return }
        home(); previousVisits = []; nextVisits = []; stockHistorySelection = [:]; stockHistoryYear = [:]
        root = value; projects = []; stocks = []; preferences.set(value.path, forKey: "workspace"); refreshProjects()
    }
    func open(_ p: ProjectAt, at destination: Place? = nil, fragment: String? = nil) {
        guard finishInlineNote() else { return }
        if project?.id == p.id { go(destination ?? .overview, fragment: fragment); return }
        if project != nil || destination != nil { previousVisits.append(currentVisit) }
        nextVisits = []
        loadProject(p)
        if let destination { display(Visit(projectID: p.id, place: valid(destination) ? destination : .overview, fragment: fragment)) }
    }
    private func loadProject(_ p: ProjectAt) {
        roadmapSurface = nil
        historyScrollTarget = nil
        generation += 1; project = p; snapshot = Snapshot(); lastSignature = nil; resetSearch(for: p); focus = nil; headingFragment = nil; inspect = false
        hiddenGraphFilters = preferences.stringArray(forKey: "hiddenGraphFilters." + p.id).map(Set.init) ?? PageCategory.defaultHiddenGraphFilters
        stockBook = StockBook(); stockBookOriginal = nil; company = CompanyState()
        refresh()
        let dest = Place(preferences.string(forKey: "last." + p.id))
        let restored = canonicalVisit(Visit(projectID: p.id, place: dest))
        place = valid(restored.place) ? restored.place : .overview
        headingFragment = restored.fragment
        if p.info.stock != nil {
            expanded = [Kind.questions.rawValue]
        } else if let saved = preferences.stringArray(forKey: "outlineExpanded." + p.id) {
            expanded = Set(saved)
        } else {
            expanded = Set(snapshot.entries.map { $0.kind.rawValue } + ["reports"])
            if !snapshot.looseAssets.isEmpty { expanded.insert(Kind.references.rawValue) }
        }
    }
    func valid(_ p: Place) -> Bool {
        switch p {
        case .preliminary: return project?.info.stock == nil
        case .group(let kind): return snapshot.kinds.contains(kind)
        case .company: return project?.info.stock != nil
        case .judgmentEditor: return project?.info.stock != nil && stockBook.draft != nil
        case .entry(let id): return snapshot.resolve(id) != nil
        case .doc(let path):
            guard !snapshot.deletedPaths.contains(path), allowsDocument(path) else { return false }
            if snapshot.indexedDocuments.contains(path) { return true }
            guard let url = try? documentURL(path) else { return false }
            if Self.isWebDocument(url) {
                // A library alias or a symlink may resolve into a restricted project directory.
                guard let key = try? documentKey(for: url), allowsDocument(key),
                      !snapshot.deletedPaths.contains(key) else { return false }
            } else if !Self.isMarkdown(url) && referenceDocument(path) == nil { return false }
            return (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        default: return true
        }
    }
    func home() {
        guard finishInlineNote() else { return }
        if project != nil { previousVisits.append(currentVisit); nextVisits = [] }
        loadAtlas()
        refreshProjects()
    }
    private func loadAtlas() {
        roadmapSurface = nil
        historyScrollTarget = nil
        generation += 1; project = nil; place = .overview; snapshot = Snapshot(); notice = ""; focus = nil; headingFragment = nil; inspect = false; resetSearch(for: nil)
        stockBook = StockBook(); stockBookOriginal = nil; company = CompanyState()
    }
    func go(_ p: Place, anchor: Anchor? = nil, fragment: String? = nil) {
        guard finishInlineNote() else { return }
        guard project?.info.stock == nil || valid(p) else { return }
        if place != p || focus != anchor || headingFragment != fragment {
            if valid(place) { previousVisits.append(currentVisit) }
            nextVisits = []
        }
        display(Visit(projectID: project?.id, place: p, anchor: anchor, fragment: fragment))
    }
    func navigate(_ move: HistoryMove) {
        guard finishInlineNote() else { return }
        let backward = move == .back || move == .first
        let steps = backward ? previousVisits.count : nextVisits.count
        guard steps > 0 else { return }
        var visit = currentVisit
        for _ in 0..<(move == .first || move == .last ? steps : 1) {
            if backward {
                nextVisits.append(visit)
                visit = previousVisits.removeLast()
            } else {
                previousVisits.append(visit)
                visit = nextVisits.removeLast()
            }
        }
        if visit.projectID != project?.id {
            if let id = visit.projectID {
                guard let target = (projects + stocks).first(where: { $0.id == id }) else { notice = "项目已移走。"; return }
                loadProject(target)
            } else { loadAtlas(); refreshProjects() }
        }
        if !valid(visit.place) { visit.place = .overview }
        visit.passage.removeAll { snapshot.owners(of: [$0]).isEmpty }
        if let anchor = visit.anchor, snapshot.owners(of: [anchor]).isEmpty { visit.anchor = nil }
        display(visit)
    }
    private func canonicalVisit(_ visit: Visit) -> Visit { visit }
    private func display(_ destination: Visit) {
        let visit = canonicalVisit(destination)
        let p = visit.place
        historyScrollTarget = visit.historyRecord
        searchNavigation = nil
        searchLanding = nil
        readingPosition = nil
        place = p; focus = visit.anchor; headingFragment = visit.fragment; notice = ""; inspect = visit.anchor != nil; passage = visit.passage
        if let project { preferences.set(p.key, forKey: "last." + project.id) }
        if case .entry(let id) = p, let e = snapshot.resolve(id) { expanded.insert(e.kind.rawValue) }
    }
    func refresh() {
        noteRefresh?.cancel()
        noteRefresh = nil
        repeatNoteRefresh = false
        refresh(using: nil)
    }

    // Autosave has already checked the file version and written the draft.
    // Parse links and images off the main thread, with at most one scan in
    // flight. If another save arrives, discard the older snapshot and rescan.
    func scheduleNoteRefresh() {
        guard let p = project else { return }
        if noteRefreshPending { repeatNoteRefresh = true; return }
        let token = generation
        noteRefresh = Task { [weak self, snapshot] in
            guard !Task.isCancelled else { return }
            let result = await Task.detached(priority: .utility) {
                let stamp = Self.signature(p.url, stock: p.info.stock != nil)
                return (stamp, try Files.scan(p.url, reusing: snapshot))
            }.result
            guard !Task.isCancelled, let self else { return }
            self.noteRefresh = nil
            guard self.generation == token, self.project?.url == p.url else { return }
            if self.repeatNoteRefresh {
                self.repeatNoteRefresh = false
                self.scheduleNoteRefresh()
                return
            }
            switch result {
            case .success(let (stamp, loaded)):
                self.lastSignature = stamp
                self.applyFileChanges(loaded)
            case .failure(let error):
                self.error = error.localizedDescription
            }
        }
    }

    private func refresh(using loaded: Snapshot?) {
        var prepared = loaded
        if let active = project, active.info.stock != nil, !fm.fileExists(atPath: active.url.path) {
            refreshProjects()
            guard let relocated = stocks.first(where: { $0.id == active.id }) else {
                notice = "公司目录已移走。"; return
            }
            project = relocated
            prepared = nil
        }
        guard let project else { refreshProjects(); return }
        attempt {
            if project.info.stock != nil {
                let (book, raw) = try StockFiles.load(project)
                if raw != stockBookOriginal { stockBook = book; stockBookOriginal = raw }
            } else if fm.fileExists(atPath: project.url.appendingPathComponent("annotations").path) {
                try Files.upgradeLegacySelections(in: project.url)
                prepared = nil
            }
            snapshot = try prepared ?? Files.scan(project.url, reusing: snapshot)
            if snapshot.entries.contains(where: snapshot.hasNestedParent) {
                try Files.flattenLegacyParents(in: project.url)
                snapshot = try Files.scan(project.url)
            }
            if snapshot.needsLinkCleanup {
                try Files.resumeLinkCleanup(in: project.url)
                snapshot = try Files.scan(project.url)
            }
            if snapshot.needsArchiveUpdate {
                try Files.updateArchivedAssets(in: project.url)
                snapshot = try Files.scan(project.url)
            }
            if project.info.stock != nil { company = CompanyFiles.load(project, snapshot: snapshot, topics: projects) }
            previousVisits.removeAll { $0.projectID == project.id && !valid($0.place) }
            nextVisits.removeAll { $0.projectID == project.id && !valid($0.place) }
            passage.removeAll { snapshot.owners(of: [$0]).isEmpty }
            if let focus, snapshot.owners(of: [focus]).isEmpty { self.focus = nil }
            rebuildSearchIndex(project)
            revision += 1
        }
    }
    private func applyFileChanges(_ loaded: Snapshot?) {
        let known = Set(snapshot.entries.map(\.kind))
        refresh(using: loaded)
        for k in Set(snapshot.entries.map(\.kind)).subtracting(known) { expanded.insert(k.rawValue) }
        if !valid(place) { go(.overview) }
    }
    // Poll lightweight file metadata off the UI thread; only reread documents after a change.
    func poll() {
        guard let p = project, !refreshing, !noteRefreshPending else { return }
        refreshing = true
        let token = generation, version = revision
        DispatchQueue.global(qos: .utility).async {
            let stamp = Self.signature(p.url, stock: p.info.stock != nil)
            DispatchQueue.main.async {
                self.refreshing = false
                guard token == self.generation, version == self.revision, !self.noteRefreshPending,
                      self.lastSignature != stamp else { return }
                if self.inlineNote != nil { self.scheduleNoteRefresh(); return }
                self.lastSignature = stamp
                self.applyFileChanges(nil)
            }
        }
    }
    nonisolated static func signature(_ root: URL, stock: Bool = false) -> String {
        var dirs = ["", "references/files", Files.referenceMetadataDirectory]
        if stock { dirs += Kind.companyKinds.map(\.rawValue) + ["reports", "documents"] }
        else { dirs += Kind.allCases.map(\.rawValue) + ["reports", "annotations", "documents"] }
        let keys: [URLResourceKey] = [.contentModificationDateKey,.fileSizeKey]
        return dirs.flatMap { dir -> [String] in
            let base = dir.isEmpty ? root : root.appendingPathComponent(dir)
            let urls = (try? fm.contentsOfDirectory(at: base, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
            return urls.filter { !stock || !dir.isEmpty || Self.companyFiles.contains($0.lastPathComponent) }.map { url in
                let v = try? url.resourceValues(forKeys: Set(keys))
                return dir + "/" + url.lastPathComponent + ":\(v?.contentModificationDate?.timeIntervalSince1970 ?? 0):\(v?.fileSize ?? 0)"
            }
        }.sorted().joined(separator: "|")
    }
    nonisolated static let companyFiles: Set<String> = ["project.json", "research.json", "snapshot.json", "checklist.json", "scenarios.json", "lakehouse.json", "checklist-review.json", "log.md", "preflight.done"]
    static func isMarkdown(_ url: URL) -> Bool { ["md", "markdown", "mdown"].contains(url.pathExtension.lowercased()) }
    static func isWebDocument(_ url: URL) -> Bool {
        url.isFileURL && (HTMLAttachmentView.supports(url) || MHTMLPreview.supports(url))
    }

    func documentURL(_ path: String) throws -> URL {
        if path.hasPrefix("library:") || path.hasPrefix("lakehouse:") || path.hasPrefix("project:") {
            return try assetURL(path)
        }
        guard let project else { throw Failure("请先打开一个项目。") }
        return try Files.child(project.url, path)
    }

    func documentKey(for url: URL) throws -> String {
        let target = url.standardizedFileURL.resolvingSymlinksInPath().path
        func relative(to base: URL?) -> String? {
            guard let base else { return nil }
            let prefix = base.standardizedFileURL.resolvingSymlinksInPath().path + "/"
            return target.hasPrefix(prefix) ? String(target.dropFirst(prefix.count)) : nil
        }
        if let path = relative(to: project?.url) { return path }
        if let path = relative(to: root) { return "library:" + path }
        if let path = relative(to: try? lakehouseRoot()) { return "lakehouse:" + path }
        throw Failure("链接超出当前工作目录。")
    }

    func referenceDocument(_ path: String) -> Entry? {
        if let entry = snapshot.entry(at: path) { return entry.kind == .references ? entry : nil }
        if snapshot.indexedDocuments.contains(path) { return nil }
        let key = ["project:", "library:", "lakehouse:"].contains(where: path.hasPrefix) ? path : "project:" + path
        return snapshot.reference(for: key, from: path)
    }

    var displayedEntry: Entry? {
        switch place {
        case .entry(let id): return snapshot.resolve(id)
        case .doc(let path): return referenceDocument(path)
        default: return nil
        }
    }

    private func allowsDocument(_ path: String) -> Bool {
        guard project?.info.stock != nil else { return true }
        let relative = path.hasPrefix("project:") ? String(path.dropFirst(8)) : path
        let topicOnly = ["memo.md", "README.md", "questions.md", "companies.md", "challenge.md"]
        if topicOnly.contains(relative) { return false }
        let directory = relative.split(separator: "/").first.map(String.init) ?? ""
        return directory != "annotations" && Kind(rawValue: directory).map { Kind.companyKinds.contains($0) } != false
    }

    func canEditNote(_ path: String) -> Bool {
        guard !path.hasPrefix("library:"), !path.hasPrefix("lakehouse:"),
              !path.hasPrefix("references/"), !path.hasPrefix("project:references/"),
              let file = try? documentURL(path), Self.isMarkdown(file),
              let key = try? documentKey(for: file), !key.hasPrefix("library:"), !key.hasPrefix("lakehouse:"),
              allowsDocument(key), !key.hasPrefix("references/"), referenceDocument(key) == nil else { return false }
        return project?.info.stock == nil || key != "log.md"
    }

    func toggleCore(_ entry: Entry) {
        if inlineNote?.path == entry.path, !finishInlineNote() { return }
        attempt {
            guard let project, var live = try Files.scan(project.url).resolve(entry.id) else { throw Failure("条目已移走。") }
            live.core.toggle()
            try store(live)
        }
    }

    func toggleQuestionStatus(_ id: String) {
        guard let entry = snapshot.resolve(id), entry.kind == .questions else { return }
        if inlineNote?.path == entry.path, !finishInlineNote() { return }
        attempt {
            guard let project, var live = try Files.scan(project.url).resolve(id), live.kind == .questions else { throw Failure("问题已移走。") }
            live.answered.toggle()
            try store(live)
        }
    }
    func text(_ path: String) throws -> String? {
        try Files.contents(documentURL(path))
    }
    func create(_ title: String, intent: String, legacy: URL? = nil) {
        guard let root else { error = "请先选择工作目录。"; return }
        attempt {
            let p = try Files.create(root, title: title, intent: intent, legacy: legacy)
            refreshProjects(); dialog = nil; open(p)
        }
    }
    func editDoc(_ path: String, append: String = "") {
        if place != .doc(path) { go(.doc(path)) }
        guard place == .doc(path) else { return }
        beginInlineNote(path, mode: .rich, append: append)
    }
    func store(_ e: Entry) throws {
        guard let project else { throw Failure("请先打开项目。") }
        defer { refresh() }
        try Files.write(e, in: project.url)
    }
    enum SourceRelation {
        case quote(Anchor), document(String), asset(String)
    }

    func removeSourceRelation(_ relation: SourceRelation, from id: String) throws {
        guard let project, let entry = snapshot.resolve(id) else { throw Failure("条目已移走。") }
        guard inlineNote?.path != entry.path || finishInlineNote() else { throw Failure("请先处理正文的保存冲突。") }
        guard var live = try Files.scan(project.url).resolve(id) else { throw Failure("条目已移走。") }
        switch relation {
        case .quote(let anchor): live.anchors.removeAll { $0 == anchor }
        case .document(let path):
            live.reportLinks.removeAll { $0 == path }
            live.anchors.removeAll { $0.report == path }
        case .asset(let path): live.assets.removeAll { $0 == path }
        }
        try store(live)
    }

    func setRelation(from source: String, to target: String, present: Bool) throws {
        guard let project else { throw Failure("请先打开一个项目。") }
        if let path = inlineNote?.path, [source, target].contains(where: { snapshot.resolve($0)?.path == path }),
           !finishInlineNote() { throw Failure("请先处理正文的保存冲突。") }
        defer { refresh() }
        try Files.setRelation(from: source, to: target, present: present, in: project.url)
    }
    var hasPreflight: Bool { snapshot.completed || !snapshot.reports.isEmpty }
    func researchProject() {
        guard let project, project.info.stock == nil else { return }
        if hasPreflight { dialog = .continueProject } else { launch(.preflight) }
    }
    func attach(library: Bool, to entry: Entry? = nil) {
        guard let project, let root else { error = "请先打开项目。"; return }
        let directory = (library ? try? lakehouseRoot() : nil) ?? root
        let prefix = directory.resolvingSymlinksInPath().standardizedFileURL.path == root.resolvingSymlinksInPath().standardizedFileURL.path ? "library:" : "lakehouse:"
        let mode: ReferenceFileMode = library ? .library(directory: directory, prefix: prefix) : .copy
        let panel = NSOpenPanel()
        panel.title = library ? "关联知识库资料" : "添加参考资料"
        panel.prompt = library ? "关联" : "添加"
        panel.message = library ? "选择知识库中已有的文件" : "所选文件将复制到项目的「参考资料」中"
        panel.directoryURL = library ? directory : nil
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        // Present on the workbench after the More menu has finished tracking the click.
        DispatchQueue.main.async {
            let workbench = NSApp.mainWindow ?? NSApp.orderedWindows.first { $0.isVisible && $0.canBecomeMain && !($0 is NSPanel) }
            guard let workbench else { self.error = "请先打开工作台窗口。"; return }
            panel.beginSheetModal(for: workbench) { response in
                guard response == .OK else { return }
                let files = panel.urls.map { DroppedReference(url: $0) }
                Task { await self.importReferences(files, into: project, mode: mode, ownerID: entry?.id) }
            }
        }
    }

    func importDroppedReferences(_ providers: [NSItemProvider], into destination: ProjectAt) async {
        var items: [DroppedReference] = [], failures: [String] = []
        for provider in providers {
            do { items += try await DroppedReference.read(provider) }
            catch { failures.append(error.localizedDescription) }
        }
        await importReferences(items, into: destination, failures: failures)
    }

    func importReferences(_ items: [DroppedReference], into destination: ProjectAt, mode: ReferenceFileMode = .copy,
                          ownerID: String? = nil, failures initialFailures: [String] = []) async {
        if project?.id == destination.id, items.contains(where: { !$0.url.isFileURL }) { notice = "正在识别链接并下载 PDF…" }
        let (ids, failures) = await Task.detached(priority: .userInitiated) { [linkConfiguration] in
            var ids: [String] = [], failures = initialFailures
            for dropped in items {
                do {
                    let url = dropped.url
                    if url.isFileURL {
                        let id = try Files.registerFile(url, mode: mode, ownerID: ownerID, in: destination.url)
                        if !ids.contains(id) { ids.append(id) }
                    } else {
                        ids.append(try await dropped.importLink(into: destination.url, configuration: linkConfiguration))
                    }
                } catch { failures.append(dropped.url.lastPathComponent + "：" + error.localizedDescription) }
            }
            return (ids, failures)
        }.value
        if project?.id == destination.id {
            refresh()
            if let first = ids.first {
                let webOnly = ids.allSatisfy { snapshot.resolve($0).map(snapshot.isWebReference) == true }
                if let ownerID {
                    let title = snapshot.resolve(ownerID)?.title ?? "条目"
                    notice = "已将 \(ids.count) 项参考资料关联到「\(title)」"
                } else {
                    go(ids.count == 1 ? .entry(first) : webOnly ? .webLinks : .group(.references))
                    notice = webOnly ? "已收录网页链接" : "已导入 \(ids.count) 项资料"
                }
                expanded.insert(Kind.references.rawValue)
            } else { notice = "" }
        }
        if !failures.isEmpty { error = failures.joined(separator: "\n") }
    }

    func assetURL(_ source: String) throws -> URL {
        let asset = snapshot.archivedDestinations[source] ?? source
        if asset.hasPrefix("lakehouse:") { return try Files.child(lakehouseRoot(), String(asset.dropFirst("lakehouse:".count))) }
        if asset.hasPrefix("library:"), let root { return try Files.child(root, String(asset.dropFirst(8))) }
        if asset.hasPrefix("project:"), let project {
            let url = try Files.child(project.url, String(asset.dropFirst(8)))
            if snapshot.deletedPaths.contains(String(url.path.dropFirst(project.url.resolvingSymlinksInPath().standardizedFileURL.path.count + 1))) { throw Failure("条目已删除。") }
            return url
        }
        throw Failure("资料引用格式无效。")
    }
    func openAsset(_ url: URL, fragment: String? = nil) throws {
        guard fm.fileExists(atPath: url.path) else { throw Failure("文件尚未在本机同步，或路径已变更。") }
        let ext = url.pathExtension.lowercased()
        if Self.isWebDocument(url) {
            // Registered files use their existing reference page. Opening a loose
            // document must not create a Markdown reference or change the file.
            let path = try documentKey(for: url)
            guard valid(.doc(path)), Self.isWebDocument(try documentURL(path)) else {
                throw Failure("无法预览此网页文件。")
            }
            go(.doc(path), fragment: fragment)
            return
        }
        if let path = try? documentKey(for: url) {
            guard !snapshot.deletedPaths.contains(path) else { throw Failure("条目已删除。") }
            if Self.isMarkdown(url) || referenceDocument(path) != nil {
                go(.doc(path), fragment: fragment)
                return
            }
        }
        guard !Self.isMarkdown(url) else { throw Failure("链接超出当前工作目录。") }
        if ["pdf","txt","json","svg","png","jpg","jpeg","xlsx","csv","doc","docx","ppt","pptx","webp","gif","tiff","heic","rtf","xls"].contains(ext) {
            guard NSWorkspace.shared.open(url) else { throw Failure("没有可打开此文件的应用。") }
        } else { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }
}

extension Workspace {
    func registerMaterial(_ source: String) throws -> Entry {
        if let existing = snapshot.reference(for: source, from: "") { return existing }
        guard snapshot.unlistedMaterials.contains(source) else { throw Failure("资料已更新，请刷新后重试。") }
        let file = source.hasPrefix("https://") || source.hasPrefix("http://") ? URL(string: source) : try assetURL(source)
        guard let file else { throw Failure("无效的资料地址。") }
        var item = Entry(kind: .references, title: file.deletingPathExtension().lastPathComponent)
        item.assets = [source]
        try store(item)
        return snapshot.resolve(item.id) ?? item
    }

    func lakehouseRoot() throws -> URL {
        let home = fm.homeDirectoryForCurrentUser
        for candidate in [root, home.appendingPathComponent("LakeHouse"), home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs/LakeHouse")].compactMap({ $0 }) {
            if fm.fileExists(atPath: candidate.appendingPathComponent("AGENTS.md").path),
               (try? candidate.appendingPathComponent("Library").resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                return candidate.resolvingSymlinksInPath().standardizedFileURL
            }
        }
        throw Failure("未找到 LakeHouse 的 Library 和 AGENTS.md，请在设置中选择知识库根目录。")
    }

}
