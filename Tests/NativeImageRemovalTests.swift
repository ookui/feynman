import AppKit

@main @MainActor struct NativeImageRemovalTests {
    static func main() async throws {
        _ = NSApplication.shared
        func check(_ ok:Bool, _ message:String) throws { if !ok { throw Failure(message) } }
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at:root) }
        let project = try Files.create(root,title:"图片回收",intent:"")
        let other = try Files.create(root,title:"其他专题",intent:"")
        let folder = project.url.appendingPathComponent("concepts/assets")
        let bin = root.appendingPathComponent("temporary-bin")
        try fm.createDirectory(at:folder,withIntermediateDirectories:true)
        try fm.createDirectory(at:bin,withIntermediateDirectories:true)
        let svg = Data("<svg xmlns='http://www.w3.org/2000/svg' width='70' height='30'><rect width='30' height='20'/></svg>".utf8)
        func put(_ name:String) throws -> URL {
            let file = folder.appendingPathComponent(name)
            try svg.write(to:file,options:.withoutOverwriting)
            return file
        }
        func exists(_ url:URL) -> Bool { fm.fileExists(atPath:url.path) }
        let single = try put("single.svg"), shared = try put("共同 文件.svg"), twice = try put("twice.svg")
        let replaced = try put("change.svg"), unsafe = try put("real.svg")
        let synced = try put("synced.svg")
        let untouched = try put("old.svg"), remote = try put("cross.svg")
        let alias = folder.appendingPathComponent("alias.svg")
        try fm.createSymbolicLink(at:alias,withDestinationURL:unsafe)
        let outside = project.url.appendingPathComponent("concepts/manual.svg")
        try svg.write(to:outside)
        let one = "![单独](assets/single.svg){width=50}{align=center}"
        let repeatImage = "![两次](assets/twice.svg)"
        let body = ["前文",one,repeatImage,repeatImage,"![共享](assets/共同%20文件.svg)",
                    "![跨专题](assets/cross.svg)","![同名换图](assets/change.svg)",
                    "![先替换](assets/synced.svg)","![链接](assets/alias.svg)","![外部](manual.svg)","后文"].joined(separator:"\n\n")
        let entry = Entry(kind:.concepts,title:"图片",body:body)
        let url = project.url.appendingPathComponent(entry.path)
        let original = try Data(entry.encoded().utf8)
        try original.write(to:url)
        try Data(#"<img alt="其他页面" src="concepts/assets/%E5%85%B1%E5%90%8C%20%E6%96%87%E4%BB%B6.svg">"#.utf8)
            .write(to:project.url.appendingPathComponent("memo.md"))
        try Data("[原图](../图片回收/concepts/assets/cross.svg)\n\n![](assets/single.svg)".utf8)
            .write(to:other.url.appendingPathComponent("memo.md"))
        try Data().write(to:project.url.appendingPathComponent(".报告.pdf.icloud"))
        let model = Workspace(initialRoot:root)
        model.open(project,at:.entry(entry.id))
        let reader = NativeReaderView(model:model)
        model.noteReader = reader
        defer { reader.detach() }
        // Exercise the actual reference checks, including undo, without putting
        // fixtures in the user's Trash or depending on a particular volume.
        var moved = 0
        model.noteImages.moveToTrash = { image in
            guard image.deletingLastPathComponent().path == folder.path else { throw Failure("误删其他目录") }
            let target = bin.appendingPathComponent(UUID().uuidString)
            try fm.moveItem(at:image,to:target)
            moved += 1
            return target
        }
        reader.present(path:entry.path,body:body,editable:true)
        func remove(_ raw:String) throws {
            guard let block = reader.blocks.first(where:{ $0.raw == raw }) else { throw Failure("未找到图片 " + raw) }
            reader.text.setSelectedRange(block.range)
            reader.text.deleteBackward(nil)
        }
        func save() async throws {
            try check(model.finishInlineNote(),"保存失败 " + (model.inlineNote?.status ?? ""))
            await model.noteImages.cleanup?.value
        }
        try remove(one)
        try check(exists(single) && moved == 0,"保存前图片已删除")
        reader.undoEdit(redo:false)
        try await save()
        try check(exists(single) && moved == 0 && reader.text.string == body,"撤销时误删原图")
        try remove(one)
        try await save()
        try check(!exists(single) && moved == 1,"单独引用未回收 " + model.notice)
        reader.undoEdit(redo:false)
        try check(reader.text.string == body && exists(single),"保存后撤销未恢复文件")
        try check(try Data(contentsOf:single) == svg,"恢复后图片字节变化")
        reader.undoEdit(redo:true)
        try await save()
        try check(!exists(single) && moved == 2,"重做删除失败")
        try remove(repeatImage)
        try await save()
        try check(exists(twice),"同页还有引用时误删")
        try Data("new version".utf8).write(to:synced,options:.atomic)
        reader.text.setSelectedRange(reader.documentRange)
        reader.text.insertText("只保留正文",replacementRange:reader.documentRange)
        try Data("changed".utf8).write(to:replaced,options:.atomic)
        try await save()
        try check(!exists(twice) && exists(untouched) && exists(unsafe) && exists(alias) && exists(outside) &&
                  exists(shared) && exists(remote) && exists(synced) && exists(replaced) && moved == 3,"引用、文件身份、目录保护失败 " + model.notice)
        let pasted = try put("pasted.svg")
        reader.replace(reader.documentRange,with:"![刚粘贴](assets/pasted.svg)")
        reader.undoEdit(redo:false)
        try await save()
        try check(!exists(pasted),"粘贴立即撤销留下了文件")
        let last = try put("conflict.svg")
        reader.replace(reader.documentRange,with:"![冲突](assets/conflict.svg)")
        try await save()
        try remove("![冲突](assets/conflict.svg)")
        try original.write(to:url,options:.atomic)
        try check(!model.finishInlineNote() && exists(last),"冲突时误删文件")
        print("通过删除、保存前后撤销、重做、同页和跨页引用、替身、文件替换、粘贴撤销和保存冲突测试")
    }
}
