import SwiftUI
import UniformTypeIdentifiers

/// The same title and destination are used by the picker and the outline drag.
struct PageLink: Codable, Transferable, Equatable {
    var title: String
    var href: String
    var detail: String

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: UTType(exportedAs: "local.feynman.research.page-link"))
    }

    static func material(_ source: String, title: String? = nil) -> Self {
        let label = title ?? materialLabel(source)
        if let colon = source.firstIndex(of: ":"), ["project", "library", "lakehouse"].contains(String(source[..<colon])) {
            let path = String(source[source.index(after: colon)...])
            let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~/")
            return Self(title: label, href: String(source[...colon]) + (path.addingPercentEncoding(withAllowedCharacters: allowed) ?? path), detail: path)
        }
        return Self(title: label, href: source, detail: source)
    }

    static func page(_ title: String, _ place: Place, in project: ProjectAt) -> Self {
        switch place {
        case .entry(let id): return Self(title: title, href: "feynman:" + id, detail: project.info.title)
        case .doc(let path):
            return material(["library:", "lakehouse:", "project:"].contains(where: path.hasPrefix) ? path : "project:" + path, title: title)
        default:
            return Self(title: title, href: researchURL(projectID: project.id, target: place.key).absoluteString, detail: project.info.title)
        }
    }

    static func researchURL(projectID: String, target: String, fragment: String? = nil) -> URL {
        var url = URLComponents()
        url.scheme = "feynman"
        url.host = "research"
        url.queryItems = [URLQueryItem(name: "project", value: projectID), URLQueryItem(name: "target", value: target)]
        url.fragment = fragment
        return url.url!
    }

    var fields: [String: String] { ["title": title, "href": href, "detail": detail] }

    static func files(workspace: URL, project: URL, lakehouse: URL?, excluding: Set<String>) -> [Self] {
        let root = workspace.standardizedFileURL.resolvingSymlinksInPath()
        let active = project.standardizedFileURL.resolvingSymlinksInPath().path + "/"
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey]
        var files: [Self] = []
        func enumerate(_ base: URL, prefix: String, skip: URL? = nil) {
            guard let walk = FileManager.default.enumerator(at: base, includingPropertiesForKeys: keys,
                    options: [.skipsHiddenFiles, .skipsPackageDescendants, .producesRelativePathURLs]) else { return }
            for case let url as URL in walk {
                if Task.isCancelled { return }
                let relative = url.relativePath
                let absolute = base.appendingPathComponent(relative).path
                if absolute == skip?.path { walk.skipDescendants(); continue }
                guard let info = try? url.resourceValues(forKeys: Set(keys)), info.isRegularFile == true, info.isSymbolicLink != true else { continue }
                let source: String
                if absolute.hasPrefix(active) {
                    let path = String(absolute.dropFirst(active.count))
                    if excluding.contains(path) { continue }
                    source = "project:" + path
                } else {
                    source = prefix + relative
                }
                files.append(material(source, title: url.lastPathComponent))
            }
        }
        let external = lakehouse?.standardizedFileURL.resolvingSymlinksInPath()
        enumerate(root, prefix: "library:")
        if let external, external.path != root.path, !external.path.hasPrefix(root.path + "/") {
            enumerate(external, prefix: "lakehouse:", skip: root)
        }
        return files
    }
}

extension Workspace {
    func pageLink(_ title: String, _ place: Place) -> PageLink? {
        project.map { PageLink.page(title, place, in: $0) }
    }

    func pageLink(_ item: ProjectSearchItem) -> PageLink? {
        switch item.target {
        case .entry(let id): return pageLink(item.title, .entry(id))
        case .document(let path): return pageLink(item.title, .doc(path))
        case .material(let source): return .material(source, title: item.title)
        }
    }

    var linkPages: [PageLink] {
        guard let project else { return [] }
        var pages: [PageLink] = []
        func add(_ title: String, _ place: Place) { pages.append(.page(title, place, in: project)) }
        add(isCompany ? PageCategory.compass.label : PageCategory.roadmap.label, .overview)
        if isCompany {
            for page in CompanyPage.allCases { add(page.category.label, .company(page)) }
        } else { add("Preliminary", .preliminary) }
        add("网页链接", .webLinks)
        for kind in snapshot.kinds { add(kind.englishLabel, .group(kind)) }
        for entry in snapshot.entries {
            pages.append(PageLink(title: entry.title, href: "feynman:" + entry.id, detail: entry.kind.englishLabel + " · " + entry.path))
        }
        for path in Set(snapshot.indexedDocuments).sorted() {
            add(searchIndex.itemsByKey["doc:" + path]?.title ?? snapshot.pageTitle(path), .doc(path))
        }
        pages += snapshot.unlistedMaterials.map { .material($0) }
        return pages
    }
}

extension View {
    @ViewBuilder func pageLinkDrag(_ link: PageLink?) -> some View {
        if let link { draggable(link) } else { self }
    }
}
