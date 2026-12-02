import Foundation

@main struct EntryHierarchyTests {
    static func check(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
        guard try value() else { throw Failure(message) }
    }

    static func rejected(_ message: String, _ work: () throws -> Void) throws {
        do { try work() } catch is Failure { return }
        throw Failure(message)
    }

    @MainActor static func main() throws {
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let topic = try Files.create(root, title: "专题", intent: "")
        let stock = try Files.createStock(root, name: "个股", ticker: "", link: nil)
        let m = Workspace(initialRoot: root)
        for (project, kind) in [(topic, Kind.questions), (topic, .concepts), (stock, .questions)] {
            m.open(project, at: .overview)
            var first = Entry(kind: kind, title: "上级一")
            first.aliases = ["old-" + first.id]
            let second = Entry(kind: kind, title: "上级二")
            var existing = Entry(kind: kind, title: "已有条目", body: "保留正文")
            existing.links = [first.id]
            existing.answered = true
            if m.isCompany { existing.role = "crux"; existing.candidate = true }
            try m.store(first)
            try m.store(second)
            try m.store(existing)
            try check(m.snapshot.hierarchy.parentID(of: existing) == nil, "普通关联不能推定为上下级")

            m.newChild(of: first)
            guard case .editor(let draft)? = m.dialog, var child = draft.entry else { throw Failure("新建子项") }
            child.title = "新建子项"
            try m.store(child)
            m.dialog = nil
            m.newChild(of: child)
            try check(m.dialog == nil, "子项不能再建子项")
            try m.moveEntry(existing.id, under: first.id)
            try check(Set(m.snapshot.hierarchy.children(of: first).map(\.id)) == [existing.id, child.id], "两个子项都在上级之下")
            try rejected("禁止带子项的条目降级") { try m.moveEntry(first.id, under: second.id) }
            try rejected("禁止向子项拖放") { try m.moveEntry(second.id, under: child.id) }
            try rejected("禁止自指") { try m.moveEntry(second.id, under: second.id) }
            let event = Entry(kind: .events, title: "事件")
            try m.store(event)
            try rejected("禁止跨类型") { try m.moveEntry(event.id, under: second.id) }
            try m.moveEntry(existing.id, under: second.id)
            let reopened = try Files.scan(project.url)
            let moved = reopened.resolve(existing.id)!
            try check(moved.parent == second.id && moved.body == existing.body && moved.answered, "重读后上级、正文和问题状态")
            try check(moved.links == [second.id], "换上级更新关系图连线")
            if m.isCompany {
                try check(!m.candidateCruxes.contains { $0.id == existing.id }, "已归入树的候选问题不在顶层重复出现")
            }
            try m.moveEntry(existing.id, under: nil)
            if m.isCompany { try check(m.candidateCruxes.contains { $0.id == existing.id }, "恢复候选身份") }

            // The draft was valid when opened, but its intended parent is now a child.
            m.newChild(of: second)
            guard case .editor(let stale)? = m.dialog, let staleChild = stale.entry else { throw Failure("并发草稿") }
            m.dialog = nil
            try m.moveEntry(second.id, under: first.id)
            try rejected("锁内复查阻止旧草稿创建第三层") { try Files.write(staleChild, in: project.url) }
            try rejected("合并不能造成第三层") {
                try Files.merge(m.snapshot.resolve(first.id)!, into: m.snapshot.resolve(second.id)!, at: project.url)
            }

            // Simulate the old menu writing a grandchild and an alias-based child.
            var legacy = Entry(kind: kind, title: "旧孙项")
            legacy.parent = child.id
            legacy.links = [child.id]
            try Files.save(Files.child(project.url, legacy.path), legacy.encoded(), expected: nil)
            var viaAlias = Entry(kind: kind, title: "旧编号引用")
            viaAlias.parent = first.aliases[0]
            try Files.save(Files.child(project.url, viaAlias.path), viaAlias.encoded(), expected: nil)
            m.refresh()
            try check(m.snapshot.resolve(legacy.id)?.parent == first.id && m.snapshot.hierarchy.parentID(of: viaAlias) == first.id, "展平历史多层关系，识别别名")
            try m.moveEntry(child.id, under: nil)
            try check(m.snapshot.hierarchy.parentID(of: legacy) == first.id, "提升旧中间节点后层级稳定")
            try Files.merge(m.snapshot.resolve(first.id)!, into: m.snapshot.resolve(existing.id)!, at: project.url)
            m.refresh()
            try check(m.snapshot.hierarchy.parentID(of: legacy) == existing.id, "父级合并后跟随保留条目")
            try m.updateEntry(existing.id) { $0.deleted = true }
            try check(m.snapshot.resolve(legacy.id)?.parent == "" && m.snapshot.resolve(viaAlias.id)?.parent == "", "删除上级，子项回到顶层")
        }
        try check(!m.snapshot.kinds.contains(.concepts), "个股只有问题层级")
        print("PASS 专题问题、专题概念、个股问题：新建、改挂、提升、层级限制、保存冲突、合并、删除与旧数据。")
    }
}
