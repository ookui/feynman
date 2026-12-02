import Foundation

extension Kind {
    var supportsChildren: Bool { self == .questions || self == .concepts }
    var childLabel: String { self == .concepts ? "子概念" : "子问题" }
}

/// The parent field is directional. Ordinary research links carry no hierarchy.
struct EntryHierarchy {
    private var parents: [String: String] = [:]
    private var grouped: [String: [Entry]] = [:]

    init(entries: [Entry] = [], offsets: [String: Int] = [:]) {
        // Follow older parent chains to their root. Break legacy cycles at a stable ID.
        var roots: [String: String] = [:]
        for entry in entries where entry.kind.supportsChildren && roots[entry.id] == nil {
            var path: [String] = []
            var positions: [String: Int] = [:]
            var node = entry
            var root: String
            while true {
                if let known = roots[node.id] { root = known; break }
                if let start = positions[node.id] { root = path[start...].min()!; break }
                positions[node.id] = path.count
                path.append(node.id)
                guard let index = offsets[node.parent], entries[index].kind == entry.kind else { root = node.id; break }
                node = entries[index]
            }
            for id in path { roots[id] = root }
        }
        for entry in entries {
            guard let root = roots[entry.id], root != entry.id else { continue }
            parents[entry.id] = root
            grouped[root, default: []].append(entry)
        }
    }

    func parentID(of entry: Entry) -> String? { parents[entry.id] }
    func children(of entry: Entry) -> [Entry] { grouped[entry.id] ?? [] }

    func accepts(_ child: Entry, under parent: Entry) -> Bool {
        parent.kind.supportsChildren && child.kind == parent.kind && child.id != parent.id &&
            parents[parent.id] == nil && parents[child.id] != parent.id && grouped[child.id] == nil
    }
}

extension Entry {
    mutating func setParent(_ newParent: Entry?, in snapshot: Snapshot) {
        if let old = snapshot.resolve(parent) {
            let ids = Set([old.id] + old.aliases)
            links.removeAll { ids.contains($0) }
        }
        parent = newParent?.id ?? ""
        if let newParent {
            if !links.contains(where: { snapshot.resolve($0)?.id == newParent.id }) { links.append(newParent.id) }
            if snapshot.isStock && role.isEmpty { role = "sub" }
        } else if role == "sub" { role = "" }
    }
}

extension Files {
    // Older versions allowed a stock subquestion to acquire children of its own.
    // Repair resolvable chains before moves so those children stay with the displayed root.
    static func flattenLegacyParents(in root: URL) throws {
        try locked(root) {
            let snapshot = try scan(root, indexSources: false)
            for var entry in snapshot.entries where snapshot.hasNestedParent(entry) {
                entry.setParent(snapshot.hierarchy.parentID(of: entry).flatMap(snapshot.resolve), in: snapshot)
                try save(child(root, entry.path), entry.encoded(), expected: entry.original)
            }
        }
    }
}

extension Snapshot {
    func hasNestedParent(_ entry: Entry) -> Bool {
        guard entry.kind.supportsChildren, let direct = resolve(entry.parent), direct.kind == entry.kind else { return false }
        return hierarchy.parentID(of: entry) != direct.id
    }
}

extension Workspace {
    func newChild(of parent: Entry) {
        guard let live = snapshot.resolve(parent.id), live.kind.supportsChildren, snapshot.hierarchy.parentID(of: live) == nil else { return }
        var child = Entry(kind: live.kind, title: "")
        child.setParent(live, in: snapshot)
        dialog = .editor(Editor(entry: child))
    }

    func moveEntry(_ childID: String, under parentID: String?) throws {
        try updateEntry(childID) { child in
            guard child.id == childID else { throw Failure("条目已合并，请重新选择。") }
            let parent = parentID.flatMap(snapshot.resolve)
            if let parentID {
                guard let parent, parent.id == parentID, snapshot.hierarchy.accepts(child, under: parent) else {
                    throw Failure("请选择同类的顶层条目作为上级，带有子项的条目不能再移动到其他条目下。")
                }
            }
            child.setParent(parent, in: snapshot)
        }
    }
}
