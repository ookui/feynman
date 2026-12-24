import Foundation

@main struct NativeImageRowEditTests {
    static func main() throws {
        typealias Row = ImageRowEdit
        func check(_ condition: Bool, _ reason: String) throws {
            if !condition { throw Failure(reason) }
        }
        func items(_ values: [String], in text: NSString) throws -> [Row.Item] {
            var start = 0
            return try values.map { raw in
                let range = text.range(of:raw,options:.literal,range:NSRange(location:start,length:text.length-start))
                guard range.location != NSNotFound else { throw Failure("测试图片不在正文中") }
                start = NSMaxRange(range)
                return Row.Item(range:range, source:NativeMediaSource(raw))
            }
        }
        func applied(_ edit: Row.Edit?, in text: NSString) throws -> String {
            guard let edit else { throw Failure("图片编辑未生成替换内容") }
            return text.replacingCharacters(in:edit.range,with:edit.value)
        }
        let a = "  ![图😀](assets/a%20b.jpg \"引用\"){width=270}{align=center}  "
        let b = "<img src='assets/b.png' alt='第二张'>"
        let c = "  <svg width='32' height='32'>\n<title>示意图</title>\n</svg>{align=right}"
        let annotation = ImageMetadata(title:"细胞 😀",caption:"变化 -- <ABC> | 乙\n第二行")
        let labeled = NativeMediaSource(a).withMetadata(annotation)
        for newline in ["\n","\r\n","\r"] {
            let gap = newline + newline
            let body = (labeled + gap + b) as NSString
            let first = try items([labeled],in:body), second = try items([b],in:body)
            let pair = try applied(Row.move(in:body,from:second,index:0,to:first,target:0,placement:.right),in:body)
            let raw = pair.components(separatedBy:newline)
            try check(raw.count == 2, "合并时多出空行")
            let joined = try items(raw,in:pair as NSString)
            let id = joined[0].source.metadata.row
            try check(id != nil && id == joined[1].source.metadata.row, "新图未共用行号")
            try check(joined[0].source.withMetadata(annotation) == labeled &&
                      joined[1].source.withMetadata(ImageMetadata()) == b, "原图引用、宽度、缩进或尾部空格丢失")
            let split = try applied(Row.move(in:pair as NSString,from:joined,index:0,to:joined,target:1,placement:.below),
                                    in:pair as NSString)
            try check(split == b + newline + labeled, "拆出单图后标注或换行不正确")
            let kept = try applied(Row.remove(in:pair as NSString,row:joined,index:1),in:pair as NSString)
            try check(kept == labeled, "删除一列后未恢复原图")
            try check(Row.move(in:body,from:first,index:0,to:second,target:0,placement:.above) == nil,
                      "同位置放下时误改间距")
            let swapped = try applied(Row.move(in:body,from:first,index:0,to:second,target:0,placement:.below),in:body)
            try check(swapped == b + gap + labeled, "上下交换未保留分隔")
        }

        let id = UUID().uuidString
        func grouped(_ raw: String, _ weight: Double, _ group: String = id) -> String {
            let source = NativeMediaSource(raw)
            var data = source.metadata
            data.row = group
            data.weight = weight
            return source.withMetadata(data)
        }
        let x = grouped(labeled,1), y = grouped(b,2), z = grouped(c,3)
        let prefix = "前文👩🏼‍💻\n\n"
        let suffix = "\n\n后文\n"
        let original = (prefix + [x,y,z].joined(separator:"\n") + suffix) as NSString
        let row = try items([x,y,z],in:original)
        let reordered = try applied(Row.move(in:original,from:row,index:0,to:row,target:2,placement:.right),in:original)
        try check(reordered == prefix + [y,z,x].joined(separator:"\n") + suffix, "重排丢失列宽、标注或 SVG")
        try check(Row.move(in:original,from:row,index:1,to:row,target:2,placement:.left) == nil,
                  "重复移动生成多余的撤销步骤")
        let split = try applied(Row.move(in:original,from:row,index:1,to:row,target:1,placement:.above),in:original)
        try check(split == prefix + [b,x,z].joined(separator:"\n") + suffix, "原地拖出未独立成行")
        let resized = try applied(Row.weights(in:original,row:row,values:[1.5,1.5,3]),in:original)
        try check(resized == prefix + [grouped(labeled,1.5),grouped(b,1.5),z].joined(separator:"\n") + suffix,
                  "调整列宽误改其他图片")
        try check(Row.weights(in:original,row:row,values:[1,0,2]) == nil &&
                  Row.weights(in:original,row:row,values:[1,.nan,2]) == nil &&
                  Row.weights(in:original,row:row,values:[1,2,3]) == nil, "接受无效宽度或未改变的宽度")
        try check(Row.remove(in:("X" + (original as String)) as NSString,row:row,index:0) == nil, "旧选区覆盖新版正文")

        let middle = "\n\n正文 e\u{301} 😀\n\n~~~\n![代码](a.png)\n~~~\n\n"
        let otherID = UUID().uuidString
        let u = grouped(b,1,otherID), v = grouped(c,3,otherID)
        let between = [prefix,x,"\n",y,middle,u,"\n",v,suffix].joined() as NSString
        let left = try items([x,y],in:between), right = try items([u,v],in:between)
        let moved = try applied(Row.move(in:between,from:left,index:0,to:right,target:1,placement:.left),in:between)
        let expected = prefix + b + middle + [u,grouped(labeled,2,otherID),v].joined(separator:"\n") + suffix
        try check(moved.utf8.elementsEqual(expected.utf8), "跨行移动损坏中间正文或目标列宽")
        let back = try applied(Row.move(in:between,from:right,index:1,to:left,target:0,placement:.below),in:between)
        try check(back == prefix + [x,y,c].joined(separator:"\n") + middle + b + suffix, "跨行拆分时替换位置错误")
        let repeated = [prefix,x,"\n",x,"\n",y,suffix].joined() as NSString
        let duplicates = try items([x,x,y],in:repeated)
        let distinct = try applied(Row.move(in:repeated,from:duplicates,index:1,to:duplicates,target:2,placement:.right),
                                   in:repeated)
        try check(distinct == prefix + [x,y,x].joined(separator:"\n") + suffix, "同一文件的多次引用未按位置区分")
        let last = [prefix,x,"\n",y,middle,c,"\n"].joined() as NSString
        let origin = try items([c],in:last), target = try items([x,y],in:last)
        let joined = try applied(Row.move(in:last,from:origin,index:0,to:target,target:1,placement:.right),in:last)
        try check(joined == prefix + [x,y,grouped(c,1.5)].joined(separator:"\n") + String(middle.dropLast()),
                  "从文末移入时多出空行或丢失可编辑末行")
        print("通过并排、调宽、拆分、删除、同图与跨行移动、SVG、Unicode、换行及旧选区保护测试")
    }
}
