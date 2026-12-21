import AppKit

@main struct NativeDiagramTests {
    @MainActor static func main() {
        let flow = """
        ```mermaid
        flowchart TD
          A[收入] --> B{增长？}
          B -->|是| C(利润) --> D((现金流))
          B -.->|否| E[成本]
          E --> A
        ```
        """
        let sequence = """
        sequenceDiagram
          autonumber
          actor A as 投资者
          participant B as 公司
          A->>B: 问询
          Note over A,B: 交流
          B-->>A: 回复
          B->>B: 审阅
        """
        guard let model = NativeDiagramModel(flow), let messages = NativeDiagramModel(sequence) else { fatalError("图表解析失败") }
        precondition(model.nodes.count == 5 && model.links.count == 5)
        precondition(model.nodes[1].shape == .decision && model.nodes[3].shape == .circle)
        precondition(model.links[1].text == "是" && model.links[3].dashed)
        precondition(model.ranks().flatMap { $0 }.sorted() == Array(0...4))
        precondition(messages.sequence && messages.nodes.count == 2 && messages.links.count == 4)
        precondition(messages.nodes[1].title == "公司" && messages.links[1].note && messages.links[2].dashed)
        precondition(NativeDiagramModel("pie\n\"A\": 42") == nil)
        let pie = "pie showData title 构成\n\"甲\":42\n\"乙\":58"
        let chart = NativeDiagramPie(pie)
        precondition(chart?.total == 100 && chart?.parts.count == 2)
        precondition(NativeDiagramPie("pie\n\"甲\":-1") == nil)
        guard let chain = NativeDiagramModel("graph LR; A & B --> C==>D; D --- E") else { fatalError("多节点连接失败") }
        precondition(chain.horizontal && chain.links.count == 4 && chain.links[2].bold && !chain.links[3].arrow)
        guard let named = NativeDiagramModel("graph BT\n A -- 收入增长 --> B") else { fatalError("边标签解析失败") }
        precondition(named.reverse && named.links.first?.text == "收入增长")
        let punctuation = NativeDiagramModel(#"flowchart LR; A["成本 (固定)"] --> B[资本 (投资)] --> C(终止)"#)
        precondition(punctuation?.nodes.map(\.title) == ["成本 (固定)", "资本 (投资)", "终止"])
        print("通过：流程图、条件分支、带标签连线、循环、时序图、图表源码回退")
        guard CommandLine.arguments.contains("--draw") else { return }
        _ = NSApplication.shared
        let math = #"$$\alpha^2 + \frac{x}{y} \leq \sqrt{n_1}$$"#
        let rendered = NativeMath.inline(math,font:NSFont.systemFont(ofSize:15))
        precondition(rendered.string == "α2 + x⁄y ≤ √(n1)")
        let ratio = NativeMath.inline(#"\frac{ROE-g}{r-g}"#, font:NSFont.systemFont(ofSize:15))
        precondition(ratio.string == "(ROE-g)⁄(r-g)")
        let shift = rendered.attribute(.baselineOffset,at:1,effectiveRange:nil) as? CGFloat
        precondition(shift ?? 0 > 0)
        for source in [flow, sequence, math, pie, "gantt\n\"A\": 42"] {
            let view = NativeDiagramView(raw:source)
            for width: CGFloat in [280,720,280] {
                let h = view.height(for:width)
                precondition(h > 18 && h.isFinite && h < 2000)
                view.frame = CGRect(x:0,y:0,width:width,height:h)
                view.layoutSubtreeIfNeeded()
                let plot = (view.subviews[0] as! NSScrollView).documentView!
                let bitmap = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:Int(width),pixelsHigh:Int(h),bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
                let ctx = NSGraphicsContext(bitmapImageRep:bitmap)!
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = ctx
                ctx.cgContext.translateBy(x:0,y:h)
                ctx.cgContext.scaleBy(x:1,y:-1)
                plot.draw(plot.bounds)
                NSGraphicsContext.restoreGraphicsState()
                precondition(bitmap.colorAt(x:5,y:5)!.alphaComponent > 0)
            }
        }
        print("通过：公式、上标、窄栏与宽栏离屏排版和绘制")
    }
}
