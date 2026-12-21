import AppKit

@main struct NativeInlineMathTests {
    @MainActor static func main() {
        _ = NSApplication.shared
        let source = #"""
        😀 盈利 $E=mc^2$ 与 $\alpha_i + \beta^2$，估值 $\frac{ROE-g}{r-g}$。
        股价 $10 到 $20，市值 US$100M、$120M。$1.00-$2.00，公式 $x$。
        示例 `$a=b$`，[$q_1$](https://a.test/$value$)，\$5；真正公式 $\sqrt{x}$。
        $$x^2$$
        ```tex
        $y^2$
        ```
        $100$，$20至$30；$1.2bn与$3bn。末尾 $x_1$。
        $AAPL和$TSLA，美元报价 $30，利润率 $5\% \times 2$。
        > 贴现 $P_0=\frac{D_1}{r-g}$，无风险利率 $r_f$。增长差 $20 - 10$。
        `文本 $a=b$`，https://example.org/$x$，$30、$40、$50。
        """#
        let sourceNS = source as NSString
        let storage = NSTextStorage(string:source)
        let all = NSRange(location:0,length:storage.length)
        func render(_ range:NSRange,active:NSRange? = nil) {
            NativeMarkdown.style(storage,range:range,active:active,path:"report.md")
            NativeInlineMath.style(storage,range:range,active:active)
            precondition(storage.string == source && storage.length == sourceNS.length)
        }
        func formulas() -> [String] {
            var found = [String]()
            storage.enumerateAttribute(NativeInlineMath.formulaKey,in:all) { v,_,_ in
                if let rendered = v as? NSAttributedString { found.append(rendered.string) }
            }
            return found
        }
        let expected = ["E=mc2","αi + β2","(ROE-g)⁄(r-g)","x","√(x)","x1","5% × 2","P0=D1⁄(r-g)","rf","20 - 10"]
        render(all)
        precondition(formulas() == expected,"\(formulas())")
        let projection = NativeMarkdown.projection(storage)
        let following = sourceNS.range(of:"末尾")
        precondition(projection.sourceRange(projection.visibleRange(following)) == following)
        let first = sourceNS.range(of:"$E=mc^2$")
        let row = sourceNS.paragraphRange(for:first)
        render(row,active:row)
        precondition(formulas() == Array(expected.dropFirst(3)))
        precondition(storage.attribute(.kern,at:first.location,effectiveRange:nil) == nil)
        precondition((storage.attribute(.font,at:first.location+3,effectiveRange:nil) as! NSFont).pointSize > 10)
        render(all,active:NSRange(location:first.location+1,length:0))
        precondition(formulas() == Array(expected.dropFirst(3)))
        render(row)
        precondition(formulas() == expected)
        let finalLine = sourceNS.paragraphRange(for:sourceNS.range(of:"贴现"))
        render(finalLine,active:finalLine)
        precondition(formulas() == Array(expected.dropLast(3)))
        render(finalLine)
        precondition(formulas() == expected)
        print("通过：中英混排、UTF-16 映射、美元金额、链接、转义、代码、整行公式与编辑状态切换")

        let view = NSTextView(frame:CGRect(x:0,y:0,width:500,height:90))
        let body = "左 $E=mc^2$ 右"
        let content = view.textStorage!, manager = view.layoutManager!, container = view.textContainer!
        content.mutableString.setString(body)
        let scope = NSRange(location:0,length:content.length)
        NativeMarkdown.style(content,range:scope,active:nil,path:"")
        NativeInlineMath.style(content,range:scope,active:nil)
        manager.ensureLayout(for:container)
        let start = (body as NSString).range(of:"$E=mc^2$")
        let text = content.attribute(NativeInlineMath.formulaKey,at:start.location,effectiveRange:nil) as! NSAttributedString
        let anchor = manager.glyphIndexForCharacter(at:start.location)
        let next = manager.glyphIndexForCharacter(at:NSMaxRange(start))
        let x = manager.location(forGlyphAt:anchor).x, limit = manager.location(forGlyphAt:next).x
        print("公式宽度",text.size().width,"保留宽度",limit-x)
        precondition(limit-x >= text.size().width && limit-x <= text.size().width+8)
        let bitmap = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:500,pixelsHigh:90,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
        let ctx = NSGraphicsContext(bitmapImageRep:bitmap)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        ctx.cgContext.translateBy(x:0,y:90)
        ctx.cgContext.scaleBy(x:1,y:-1)
        NativeInlineMath.draw(in:view,dirtyRect:view.bounds)
        NSGraphicsContext.restoreGraphicsState()
        var opaque = 0
        for i in 0..<500 {
            for j in 0..<90 where bitmap.colorAt(x:i,y:j)!.alphaComponent > 0.05 {
                precondition(CGFloat(i) >= x-1 && CGFloat(i) < limit+1)
                opaque += 1
            }
        }
        precondition(opaque > 50)
        container.containerSize = CGSize(width:200,height:500)
        let wrapped = String(repeating:"甲",count:12)+"$E=mc^2$乙"
        content.mutableString.setString(wrapped)
        let allWrapped = NSRange(location:0,length:content.length)
        NativeMarkdown.style(content,range:allWrapped,active:nil,path:"")
        NativeInlineMath.style(content,range:allWrapped,active:nil)
        manager.ensureLayout(for:container)
        let span = (wrapped as NSString).range(of:"$E=mc^2$")
        let left = manager.glyphIndexForCharacter(at:span.location)
        let right = manager.glyphIndexForCharacter(at:NSMaxRange(span))
        let line = manager.lineFragmentRect(forGlyphAt:left,effectiveRange:nil)
        precondition(line.minY > 0 && line == manager.lineFragmentRect(forGlyphAt:right,effectiveRange:nil))
        precondition(manager.location(forGlyphAt:right).x-manager.location(forGlyphAt:left).x >= text.size().width)
        print("通过：TextKit 实测公式宽度、邻接文字位置、窄栏自动换行、离屏绘制")
    }
}
