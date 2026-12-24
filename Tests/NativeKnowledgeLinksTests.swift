import Foundation

@main struct NativeKnowledgeLinksTests {
    static func main() async throws {
        func expect(_ success: Bool, _ message: String) throws {
            if !success { throw Failure(message) }
        }
        var a = Entry(kind:.concepts,title:"甲",id:"a")
        var b = Entry(kind:.entities,title:"乙",id:"b")
        var c = Entry(kind:.questions,title:"丙",id:"c")
        var d = Entry(kind:.events,title:"已删除",id:"d")
        d.deleted = true
        b.aliases = ["old"]
        a.links = ["a","old","b","missing","d"]
        c.links = ["a"]
        var snapshot = Snapshot()
        snapshot.all = [a,b,c,d]
        try expect(snapshot.related(to:a).map(\.id) == ["b","c"],"自引用、重复引用、删除项或反向引用不正确")
        try expect(snapshot.related(to:b).map(\.id) == ["a"],"别名应保留反向链接")
        let display = ProjectGraphData(snapshot, hidden:[])
        try expect(display.edges == [[0,1],[2,0]],"图中的箭头必须有方向并按索引排序")
        var draft = a
        draft.links = []
        try expect(snapshot.related(to:draft).map(\.id) == ["c"],"未保存草稿读取了旧链接")
        c.aliases = ["old"]
        snapshot.all = [a,c,b]
        try expect(snapshot.related(to:a).map(\.id) == ["c","b"],"歧义别名、重排结果与旧版不一致")
        snapshot.all = [draft,b]
        try expect(snapshot.related(to:b).isEmpty,"已取消的反向链接残留")

        let data = Data("""
        <svg xmlns="http://www.w3.org/2000/svg" width="80" height="40">
          <script>removed()</script>
          <circle fill="#000000" r="1">
            <animate attributeName="r" keyTimes="0;0.5;1" values="1;5;7" dur="2s" repeatCount="indefinite"/>
            <animate attributeName="fill" values="#000000;#ffffff" dur="2s" repeatCount="indefinite"/>
          </circle>
        </svg>
        """.utf8)
        let prepared = try NativeMediaSVG.Presentation(data)
        let one = try NativeMediaSVG(prepared:prepared), two = try NativeMediaSVG(prepared:prepared)
        let first = String(decoding:await one.data(at:1.5) ?? Data(),as:UTF8.self)
        let second = String(decoding:await two.data(at:0.5) ?? Data(),as:UTF8.self)
        try expect(first.contains("r=\"6.0\"") && first.contains("#bfbfbf") && !first.contains("script"),"SVG 数值、颜色或清理错误")
        try expect(second.contains("r=\"3.0\"") && second.contains("#404040"),"并发显示同一图时动画进度互相干扰")
        let wrap = await one.data(at:2.5)
        try expect(wrap == Data(second.utf8),"SVG 循环未重新选择关键帧")
        print("通过关联索引、旧别名、重排、反向引用更新与多实例 SVG 预处理及插值")
    }
}
