import Foundation

@main struct NativeGraphLayoutTests {
    static func settle(_ engine: NativeGraphLayout) async -> [CGPoint] {
        for _ in 0..<2000 {
            let frame = await engine.advance()
            if !frame.running { return frame.points }
        }
        fatalError("布局未收敛")
    }

    // Reference values from the original Swift solver, including its stable
    // quadtree order, coincident node handling and velocity after a drag.
    static func check(_ point: CGPoint, _ x: Double, _ y: Double) {
        precondition(hypot(point.x - x, point.y - y) < 0.01, "布局偏差 \(point)")
    }

    static func main() async {
        let isolated = NativeGraphLayout(NativeGraphIndex(count: 1, edges: []))
        let move = CGPoint(x: 110, y: -20)
        let frame = await isolated.advance(move: (0, move), pin: 0)
        precondition(frame.points == [move] && !frame.running)

        let mixed = NativeGraphIndex(count: 10, edges: [[0,1],[0,2],[3,4],[2,0],[4,1],[6,7],[4,2]])
        let engine = NativeGraphLayout(mixed)
        let initial = await settle(engine)
        let pinned = await engine.advance(move: (0, CGPoint(x: 130, y: 75)), pin: 0)
        check(pinned.points[1], 16.18981099, -81.34996597)
        let released = await settle(engine)
        check(released[0], 62.85914706, -0.62960322)
        precondition(initial[5...] == released[5...])

        let graph = NativeGraphIndex(count: 1024, edges: (1..<1024).map { [($0 - 1) / 3, $0] })
        let large = NativeGraphLayout(graph)
        let points = await settle(large)
        check(points[0], -614.23161823, -1041.24302044)
        check(points[419], 1205.60618988, -1538.49186697)
        check(points[1023], 1056.28035721, -238.04558846)
        let overlap = await large.advance(move: (100, points[0]), pin: 100)
        precondition(overlap.points[100] == points[0])
        check(overlap.points[0], -594.55233202, -1024.25109018)
        let moved = await settle(large)
        check(moved[100], 59.77580419, -79.90102998)
        check(moved[1023], 1327.35460029, -304.62149115)
        print("通过：关系图布局与原 Swift 坐标对照、重叠拖动、释放与独立组件")
    }
}
