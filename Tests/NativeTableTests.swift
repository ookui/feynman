import AppKit

@main struct NativeTableTests {
    static func main() {
        let text = "A|B\n:-|-:\nx|y\nshort"
        var table = NativeTableModel(text)!
        precondition(table.columnCount == 2 && table.rowCount == 3 && table.alignments == [.left,.right])
        table.set("",at:.init())
        precondition(table[0,1] == "B" && table.markdown.hasSuffix("x|y\nshort"))
        table.set("ends\\",at:.init())
        precondition(table[0,0] == "ends\\")
        table.set("more",at:.init(row:2,column:1))
        precondition(table[2,1] == "more" && table[2,0] == "short")
        table.set("A|B",at:.init(row:1,column:0))
        precondition(table[1,0] == "A\\|B" && table[1,1] == "y")
        table.set("👩🏽‍💻\n中文",at:.init(row:1,column:1))
        let found = table.locate((table.markdown as NSString).range(of:"中文").location)
        precondition(found.cell == .init(row:1,column:1))
        precondition((table.markdown as NSString).substring(with:found.range) == "👩🏽‍💻<br>中文")
        let source = "  | 名字 | 备注 |\r\n  | :-: | --: |\r\n  | 甲 | **收入** |\r\n"
        var grid = NativeTableModel(source)!
        grid.set("乙",at:.init(row:1,column:0))
        precondition(grid.markdown == source.replacingOccurrences(of:"甲",with:"乙"))
        var widths: [CGFloat?] = [130,nil]
        let target = grid.operate("moveColumnRight",at:.init(),selection:grid.all,widths:&widths)
        precondition(target?.column == 1 && grid[1,1] == "乙" && grid.alignments == [.right,.center] && widths == [nil,130])
        let input = "第 1 格\t\"换行\n第二句\"\t\r\n\"包含\"\"引号\"\t\t第三格"
        let at = NativeTableCell(row:1,column:1)
        grid.paste(input,into:.init(at,at))
        precondition(grid.columnCount == 4 && grid.rowCount == 3)
        precondition(grid[1,2] == "换行<br>第二句" && grid[2,1] == "包含\"引号" && grid[2,3] == "第三格")
        let rect = NativeTableSelection(at,grid.last)
        precondition(NativeTableModel.cells(grid.tsv(rect)) == NativeTableModel.cells(input))
        grid.paste("单值",into:rect)
        precondition(grid[2,3] == "单值" && grid[1,0] == "**收入**")
        grid.paste("| 名称 | 链接 |\n|--|--|\n|甲|[原文](https://example.org)|",into:rect)
        precondition(grid[2,2] == "[原文](https://example.org)")
        widths = [nil,130,nil,nil]
        _ = grid.operate("deleteColumn",at:at,selection:rect,widths:&widths)
        precondition(grid.columnCount == 1 && widths == [nil] && grid[1,0] == "**收入**")
        _ = grid.operate("deleteRow",at:.init(),selection:grid.all,widths:&widths)
        precondition(grid.markdown.isEmpty)
        precondition(NativeTableModel("普通正文\n---") == nil)
        precondition(NativeTableModel("a|b\n:|---") == nil)
        precondition(NativeTableModel("a|b\n---|---|---") == nil)
        let narrow: [[CGFloat]] = [[30,54,42,65,42,42,42,42,48],[24,35,24,35,35,35,35,35,1400]]
        var automatic = Array<CGFloat?>(repeating:nil,count:9)
        let columns = automatic.indices.map { NativeTableGeometry.Column($0,measures:narrow) }
        let compact = NativeTableGeometry.widths(for:450,columns:columns,fixed:automatic)
        precondition(compact[8] >= 200 && compact[8] > 3*compact[2] && compact.reduce(0,+) > 450)
        let wide = NativeTableGeometry.widths(for:1100,columns:columns,fixed:automatic)
        precondition(wide[8] > compact[8] && abs(wide.reduce(0,+) - 1100) < 1)
        automatic[8] = 327
        for width: CGFloat in [450,1100] {
            precondition(NativeTableGeometry.widths(for:width,columns:columns,fixed:automatic)[8] == 327)
        }
        let short = [0,1].map { NativeTableGeometry.Column($0,measures:[[24,24],[72,96]]) }
        let fitted = NativeTableGeometry.widths(for:1120,columns:short,fixed:[nil,nil])
        precondition(fitted[0] >= 86 && fitted[1] >= 110 && fitted.reduce(0,+) < 240)
        // Repeated short values with one long explanation in columns 3–5.
        let sample: [[CGFloat]] = [[48,99,36,48,48,120],[60,27,24,24,24,96],[86,27,24,24,24,12],
                                   [84,27,24,203,24,144],[132,27,144,108,144,133]]
        let mixed = sample[0].indices.map { NativeTableGeometry.Column($0,measures:sample) }
        let auto = Array<CGFloat?>(repeating:nil,count:6)
        let smallGrid = NativeTableGeometry.widths(for:998,columns:mixed,fixed:auto)
        precondition((740...800).contains(smallGrid.reduce(0,+)) && smallGrid[0] >= 146 && smallGrid[1] >= 113)
        precondition(smallGrid[2] <= 105 && smallGrid[3] <= 140 && smallGrid[4] <= 105)
        precondition(NativeTableGeometry.widths(for:748,columns:mixed,fixed:auto)[0] >= 146)
        precondition(NativeTableGeometry.Column(2,measures:sample,keepTogether:true).preferred >= 158)
        let repeated: [[CGFloat]] = [[24],[144],[24],[144]]
        precondition(NativeTableGeometry.Column(0,measures:repeated).preferred >= 158)
        for start: CGFloat in [740,741,976,1176] {
            for end: CGFloat in [640,740,976,980,1176] {
                func right(_ width:CGFloat) -> CGFloat { width + max(0,(976-width)/2) }
                let dx = right(end)-right(start)
                precondition(start+NativeTableGeometry.resizeDelta(width:start,viewport:976,movement:dx) == end)
            }
        }
        var geometry = NativeTableGeometry()
        geometry.resize(widths:[50,100],heights:[30,42])
        precondition(geometry.at(.init(x:49.9,y:30)) == .init(row:1,column:0))
        precondition(geometry.at(.init(x:150,y:60)) == nil)
        precondition(geometry.resizeColumn(at:.init(x:44,y:0)) == 0)
        precondition(geometry.resizeColumn(at:.init(x:56,y:71)) == 0)
        precondition(geometry.resizeColumn(at:.init(x:150,y:70)) == 1)
        precondition(geometry.resizeColumn(at:.init(x:42,y:70)) == nil)
        precondition(geometry.resizeColumn(at:.init(x:50,y:72)) == nil)
        geometry.update(row:0,height:55)
        precondition(geometry.rect(.init(row:1,column:1)) == .init(x:50,y:55,width:100,height:42))
        print("通过表格源文保留、UTF-16 定位、转义、短行、矩形粘贴、行列与对齐、自动和固定列宽")
        if CommandLine.arguments.contains("--controls") { controls() }
    }

    @MainActor static func controls() {
        _ = NSApplication.shared
        let sample = [["业务","营收","占比"],["产品甲","**1,208.25**","−4.5%"],["产品乙","300亿元","—"]]
        let labels = sample.enumerated().map { i,row in
            row.map { NativeTableStyle.label($0,header:i == 0,align:.natural) }
        }
        precondition(NativeTableStyle.displayAlignment(.natural,labels:labels,column:0) == .natural)
        precondition(NativeTableStyle.displayAlignment(.natural,labels:labels,column:1) == .right)
        precondition(NativeTableStyle.displayAlignment(.natural,labels:labels,column:2) == .right)
        precondition(NativeTableStyle.displayAlignment(.center,labels:labels,column:1) == .center)
        precondition(NativeTableStyle.displayAlignment(.left,labels:labels,column:1) == .left)
        precondition(NativeTableStyle.inset(width:70,longest:60) == 7)
        precondition(NativeTableStyle.inset(width:105,longest:70) == 12)
        for appearance in [NSAppearance.Name.aqua,.darkAqua] {
            NSAppearance(named:appearance)!.performAsCurrentDrawingAppearance {
                func luminance(_ color:NSColor) -> CGFloat {
                    let rgb = color.usingColorSpace(.sRGB)!
                    let components = [rgb.redComponent,rgb.greenComponent,rgb.blueComponent]
                    let linear = components.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055)/1.055,2.4) }
                    return linear[0] * 0.2126 + linear[1] * 0.7152 + linear[2] * 0.0722
                }
                func contrast(_ a:NSColor, _ b:NSColor) -> CGFloat {
                    let x = luminance(a), y = luminance(b)
                    return (max(x,y)+0.05)/(min(x,y)+0.05)
                }
                for color in [NativeTableStyle.headingFill, NativeTableStyle.headingInk, NativeTableStyle.ink,
                              NativeTableStyle.surface, NativeTableStyle.stripe, NativeTableStyle.divider,
                              NativeTableStyle.headingDivider, NativeTableStyle.edge, NativeTableStyle.selectionOverlay,
                              NativeTableStyle.selectionEdge, NativeTableStyle.textSelection] {
                    let rgb = color.usingColorSpace(.sRGB)!
                    precondition(abs(rgb.redComponent - rgb.greenComponent) < 0.001 && abs(rgb.greenComponent - rgb.blueComponent) < 0.001)
                }
                precondition(contrast(NativeTableStyle.linkInk,NativeTableStyle.stripe) >= 4.5)
                precondition(contrast(NativeTableStyle.textSelection,NativeTableStyle.ink) >= 4.5)
                precondition(contrast(NativeTableStyle.headingFill,NativeTableStyle.headingInk) >= 4.5)
                precondition(contrast(NativeTableStyle.surface,NativeTableStyle.ink) >= 4.5)
                precondition(contrast(NativeTableStyle.stripe,NativeTableStyle.ink) >= 4.5)
            }
        }
        let financial = "| 业务 | 产量 | 备注 |\n|---|---|:---|\n| 甲 | 1,234 | 965 |\n| 乙 | 505 | 728 |"
        let financialView = NativeTableView(markdown:financial,onChange:{ _ in preconditionFailure("只读排版更改了原文") },onExit:{ _ in })
        financialView.frame = NSRect(x:0,y:0,width:720,height:financialView.height(for:720))
        financialView.layoutSubtreeIfNeeded()
        financialView.focus(row:1,column:1)
        let drawing = financialView.subviews.compactMap { $0 as? NSScrollView }.first!.documentView!
        let numericField = drawing.subviews.compactMap { $0 as? NSTextView }.first!
        precondition(numericField.alignment == .right)
        financialView.focus(row:1,column:2)
        precondition(numericField.alignment == .left)
        precondition(financialView.markdown == financial)
        print("通过表格明暗配色对比度、数字列与显式对齐、动态内边距和只读排版保真")
        let original = "| 公司 | 营收 | 说明 |\n|:---|---:|---|\n| [原文](https://example.org) | **42** | " + String(repeating:"市场空间",count:50) + " |"
        var changes = [String]()
        let view = NativeTableView(markdown:original,onChange:{changes.append($0)},onExit:{_ in})
        let narrow = view.height(for:320), wide = view.height(for:900)
        precondition(narrow > wide)
        view.frame = NSRect(x:0,y:0,width:900,height:wide)
        view.layoutSubtreeIfNeeded()
        view.focus(row:1,column:1)
        view.pasteCells("86\t说明\n59\t新增")
        precondition(changes.last == view.markdown && NativeTableModel(view.markdown)?[2,2] == "新增")
        precondition(view.perform(command:"table.columnLeft"))
        precondition(NativeTableModel(view.markdown)?.columnCount == 4)
        view.update(markdown: original)
        precondition(changes.count == 2 && view.markdown == original)
        view.highlight((original as NSString).range(of:"市场空间"))
        view.setPassages([((original as NSString).range(of:"市场空间"),.systemYellow)])
        view.focus(row:1,column:1)
        let scroll = view.subviews.compactMap { $0 as? NSScrollView }.first!
        let field = scroll.documentView!.subviews.compactMap { $0 as? NSTextView }.first!
        field.insertText("🧪中文",replacementRange:NSRange(location:0,length:field.string.utf16.count))
        precondition(NativeTableModel(view.markdown)?[1,1] == "🧪中文")
        field.setSelectedRange(NSRange(location:2,length:2))
        precondition(view.perform(command:"format.bold"))
        precondition(NativeTableModel(view.markdown)?[1,1] == "🧪**中文**")
        precondition(view.perform(command:"format.bold"))
        precondition(view.perform(command:"format.highlight.org"))
        precondition(NativeTableModel(view.markdown)?[1,1] == "🧪<mark data-hl=\"org\">中文</mark>")
        precondition(view.perform(command:"format.highlight.clear"))
        precondition(NativeTableModel(view.markdown)?[1,1] == "🧪中文")
        field.insertText(" ",replacementRange:NSRange(location:4,length:0))
        field.insertText("tomorrow",replacementRange:NSRange(location:5,length:0))
        precondition(view.markdown.contains("🧪中文 tomorrow"))
        view.focus(row:1,column:0)
        precondition(view.markdown == original.replacingOccurrences(of:"**42**",with:"🧪中文 tomorrow"))
        view.isEditable = false
        precondition(!view.perform(command:"table.deleteTable"))
        view.isEditable = true
        precondition(view.perform(command:"table.deleteTable") && changes.last == "")
        print("通过原生表格控件尺寸、编辑回调、更新、查找和只读保护")
    }
}
