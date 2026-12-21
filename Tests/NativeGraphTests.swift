import AppKit

@main struct NativeGraphTests {
    static func settled(_ engine: NativeGraphLayout) async -> [CGPoint] {
        for _ in 0..<2000 {
            let frame = await engine.advance()
            if !frame.running { return frame.points }
        }
        fatalError("布局未收敛")
    }

    @MainActor static func main() async throws {
        // Reference positions from the previous solver after the final cooling step.
        let graph = NativeGraphIndex(count: 10, edges:[[0,1],[0,2],[3,4],[2,0],[4,1],[6,7],[4,2]])
        precondition(graph.components.count == 5 && graph.neighbors[0] == [1,2])
        let engine = NativeGraphLayout(graph)
        let points = await settled(engine)
        precondition(abs(points[0].x + 87.73416583) < 0.01 && abs(points[0].y + 87.97891068) < 0.01)
        let point = CGPoint(x:130,y:75)
        let frame = await engine.advance(move:(0,point),pin:0)
        precondition(frame.points[0] == point && frame.points[6] == points[6])
        let dense = NativeGraphIndex(count:40,edges:(0..<39).map { [$0/2,$0+1] })
        let tree = await settled(NativeGraphLayout(dense))
        precondition(abs(tree[0].x + 304.342476) < 0.01 && abs(tree[0].y + 208.493930) < 0.01)
        var camera = NativeGraphCamera()
        let size = CGSize(width:800,height:500)
        camera.fit(points,radii:graph.radius,size:size)
        let anchor = camera.project(point,size:size)
        camera.zoom(factor:1.35,at:anchor,size:size)
        let after = camera.project(point,size:size)
        precondition(hypot(anchor.x-after.x, anchor.y-after.y) < 0.001 && !camera.fitting)
        let large = NativeGraphIndex(count:1024,edges:(0..<1023).map { [$0/3,$0+1] })
        let packed = await settled(NativeGraphLayout(large))
        precondition(packed.allSatisfy { $0.x.isFinite && $0.y.isFinite })
        print("通过：关系图布局、定点缩放、拖动、独立组件、1024 节点收敛")
        guard CommandLine.arguments.contains("--draw") else { return }
        _ = NSApplication.shared
        let canvas = NativeGraphCanvas(frame:CGRect(origin:.zero,size:size))
        let a = ProjectGraphData.Node(path:"topic/a",title:"示例项目",color:"#FF0000",group:"Projects")
        let b = ProjectGraphData.Node(path:"stock/b",title:"示例公司",color:"#0000FF",group:"Stocks")
        func waitFor(_ count: Int) async throws {
            for _ in 0..<200 {
                if canvas.points.count == count { return }
                try await Task.sleep(for:.milliseconds(10))
            }
            fatalError("切换筛选后未绘制")
        }
        canvas.update(nodes:[a,b],edges:[[0,1]])
        try await waitFor(2)
        let bitmap = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:800,pixelsHigh:500,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
        let context = NSGraphicsContext(bitmapImageRep:bitmap)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.cgContext.translateBy(x:0,y:size.height)
        context.cgContext.scaleBy(x:1,y:-1)
        canvas.draw(canvas.bounds)
        NSGraphicsContext.restoreGraphicsState()
        let first = canvas.camera.project(canvas.points[0],size:size)
        precondition(canvas.hit(first) == 0)
        precondition(bitmap.colorAt(x:Int(first.x),y:Int(first.y))!.redComponent > 0.9)
        precondition(bitmap.colorAt(x:400,y:250)!.alphaComponent > 0)
        canvas.zoom(by:1.35)
        let previous = canvas.camera
        canvas.pause()
        canvas.update(nodes:[b],edges:[])
        canvas.resume()
        try await waitFor(1)
        precondition(previous.center == canvas.camera.center && previous.scale == canvas.camera.scale)
        canvas.update(nodes:[a,b],edges:[[0,1]])
        canvas.update(nodes:[],edges:[])
        try await Task.sleep(for:.milliseconds(50))
        precondition(canvas.points.isEmpty)
        print("通过：原生画布节点、连线、选取、切页与快速切换筛选")
    }
}
