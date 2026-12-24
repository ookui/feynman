import AppKit

@main @MainActor struct NativeImageFileDropTests {
    static func main() throws {
        _ = NSApplication.shared
        func check(_ ok: Bool, _ reason: String) throws { if !ok { throw Failure(reason) } }
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at:root) }
        let project = try Files.create(root,title:"图片拖入",intent:"")
        let svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="96" height="64"><circle cx="16" cy="16" r="12"/></svg>"#
        let first = root.appendingPathComponent("甲 [原图].svg")
        let second = root.appendingPathComponent("乙😀.svg")
        let invalid = root.appendingPathComponent("无效.svg")
        for file in [first,second] { try Data(svg.utf8).write(to:file) }
        try Data("bad".utf8).write(to:invalid)
        func item(_ url: URL) -> NSPasteboardItem {
            let input = NSPasteboardItem()
            input.setString(url.absoluteString,forType:.fileURL)
            input.setData(Data([1,2]),forType:.png)
            return input
        }
        let items = [item(first),item(second)]
        guard let files = ImageFileDrop.files(items) else { throw Failure("未识别拖入图片") }
        try check(files == [first,second] && ImageFileDrop.files(items + [item(root.appendingPathComponent("x.pdf"))]) == nil,
                  "拖入顺序变化或误处理混合附件")
        let id = UUID().uuidString
        let a = svg + ImageMetadata(row:id,weight:1,title:"原图").suffix
        let b = svg + ImageMetadata(row:id,weight:3,caption:"说明").suffix
        let body = "前文\n\n" + a + "\n" + b + "\n\n后文"
        let entry = Entry(kind:.concepts,title:"并排",body:body)
        try Files.write(entry,in:project.url)
        let model = Workspace(initialRoot:root)
        model.open(project,at:.entry(entry.id))
        let reader = NativeReaderView(model:model)
        model.noteReader = reader
        defer { reader.detach() }
        reader.present(path:entry.path,body:body,editable:true)
        reader.layoutSubtreeIfNeeded()
        reader.positionBlocks()
        reader.layoutSubtreeIfNeeded()
        guard let source = reader.blocks.first?.view as? NativeMediaView else { throw Failure("缺少原图") }
        let point = NSPoint(x:source.frame.maxX-5,y:source.frame.minY + (source.column?.pictureHeight ?? 0)/2)
        guard let drop = reader.imageDrop(at:point,from:nil), drop.placement == .right else { throw Failure("未命中右侧") }
        let before = reader.text.subviews.count
        let session = ImageFileDrop()
        session.begin(items)
        session.update(in:reader,at:point)
        try check(reader.text.subviews.count == before+1 && reader.text.subviews.last?.frame == drop.guide &&
                  reader.draft == nil, "拖入预览未显示指示线或过早写入草稿")
        session.end()
        try check(reader.text.subviews.count == before,"取消拖入后指示线残留")
        let folder = try model.documentURL(entry.path).deletingLastPathComponent().appendingPathComponent("assets")
        try check(!reader.dropImageFiles([first,invalid],at:drop) && reader.text.string == body, "部分失败仍修改正文")
        try check(try fm.contentsOfDirectory(atPath:folder.path).isEmpty, "失败后留下拖入副本")
        model.error = nil
        try check(reader.dropImageFiles(files,at:drop),"批量插入失败")
        let media = reader.blocks.compactMap { $0.view as? NativeMediaView }
        try check(media.count == 4 && media.allSatisfy { $0.source.metadata.row == id } &&
                  media.map { $0.source.metadata.weight } == [1,2,2,3] &&
                  media[1].source.title == first.lastPathComponent && media[2].source.title == second.lastPathComponent,
                  "批量插入顺序、标注或比例错误")
        for image in media[1...2] {
            guard let url = image.sourceURL else { throw Failure("拖入后无法定位副本") }
            try check(try Data(contentsOf:url) == Data(svg.utf8) && !files.contains(url), "原件未独立复制")
        }
        reader.undoEdit(redo:false)
        try check(reader.text.string == body, "批量拖入未一次撤销")
        let above = NativeReaderView.ImageDrop(target:source,placement:.above,guide:.zero)
        try check(reader.dropImageFiles([second],at:above) && reader.blocks.count == 3 &&
                  reader.blocks.first?.imageRow == nil && reader.text.string.contains(a + "\n" + b),
                  "向上拖入未独立成行或改变了原图")
        try check(try Data(contentsOf:first) == Data(svg.utf8) && Data(contentsOf:second) == Data(svg.utf8),
                  "拖入或撤销损坏原件")
        print("通过 Finder 图片批量拖入、混合附件、指示线、比例与顺序、上方插入、撤销及失败回滚")
    }
}
