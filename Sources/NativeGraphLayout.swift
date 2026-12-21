import Foundation
import CoreGraphics

/// Ordered adjacency keeps the same starting positions when a project is reopened.
/// Directed edges determine the arrows, each pair contributes only one spring.
struct NativeGraphIndex: Sendable {
    let edges: [(Int, Int)]
    let neighbors: [[Int]]
    let radius: [CGFloat]
    let order: [Int]
    let components: [[Int]]
    let componentOf: [Int]

    init(count: Int, edges raw: [[Int]]) {
        var degree = [Int](repeating: 0, count: count)
        var adjacency = [[Int]](repeating: [], count: count)
        var seen = [Set<Int>](repeating: [], count: count)
        var edges = [(Int, Int)]()
        for pair in raw where pair.count == 2 {
            let a = pair[0], b = pair[1]
            guard a != b, degree.indices.contains(a), degree.indices.contains(b) else { continue }
            edges.append((a,b))
            degree[a] += 1
            degree[b] += 1
            if seen[a].insert(b).inserted {
                seen[b].insert(a)
                adjacency[a].append(b)
                adjacency[b].append(a)
            }
        }
        self.edges = edges
        neighbors = adjacency
        radius = degree.map { 5 * sqrt(1 + 5 * CGFloat($0) / CGFloat($0 + 6)) }
        order = degree.indices.sorted { degree[$0] == degree[$1] ? $0 < $1 : degree[$0] > degree[$1] }
        var components = [[Int]]()
        var group = [Int](repeating: -1, count: count)
        for root in order where group[root] == -1 {
            var ids = [Int](), stack = [root]
            group[root] = components.count
            while let i = stack.popLast() {
                ids.append(i)
                for j in adjacency[i] where group[j] == -1 {
                    group[j] = components.count
                    stack.append(j)
                }
            }
            components.append(ids)
        }
        self.components = components
        componentOf = group
    }
}

struct NativeGraphCamera {
    var center: CGPoint = .zero
    var scale: CGFloat = 1
    var fitScale: CGFloat = 1
    var fitting = true

    mutating func fit(_ points: [CGPoint], radii: [CGFloat], size: CGSize) {
        fitting = true
        guard !points.isEmpty, size.width > 0, size.height > 0 else { return }
        var rect = CGRect.null
        for (p, r) in zip(points,radii) {
            rect = rect.union(CGRect(x: p.x-r, y: p.y-r, width: 2*r, height: 2*r))
        }
        let w = max(size.width * 0.8, size.width - 100)
        let h = max(size.height * 0.8, size.height - 48)
        fitScale = min(2, w / (rect.width+20), h / (rect.height+20))
        scale = fitScale
        center = CGPoint(x: rect.midX, y: rect.midY)
    }

    mutating func zoom(factor: CGFloat, at p: CGPoint, size: CGSize) {
        let next = min(max(12, fitScale*6), max(min(0.05, fitScale/3), scale * factor))
        center.x += (p.x - size.width/2) * (1/scale - 1/next)
        center.y += (p.y - size.height/2) * (1/scale - 1/next)
        scale = next
        fitting = false
    }

    func project(_ p: CGPoint, size: CGSize) -> CGPoint {
        CGPoint(x: (p.x-center.x)*scale + size.width/2, y: (p.y-center.y)*scale + size.height/2)
    }
}

/// Layout is isolated from AppKit. Only positions cross to the view, at most once
/// per frame. A detached or filtered graph never publishes a stale result.
actor NativeGraphLayout {
    struct Frame: Sendable {
        let points: [CGPoint]
        let running: Bool
    }
    private struct Group {
        var members: [Int]
        var center: CGPoint = .zero
        var width: CGFloat = 0
        var height: CGFloat = 0
        var footprint: CGFloat = 0
        var heat: CGFloat = 0
    }
    private let graph: NativeGraphIndex
    private var groups: [Group]
    private var points: [CGPoint]
    private var velocity: [CGPoint]
    private var parent: [Int]
    private var offset: [CGPoint]
    private var queue = [Int]()
    private var cursor = 0
    private var prepared = false
    private let turn = 2 * CGFloat.pi
    private let goldenAngle = CGFloat.pi * (3 - sqrt(5.0))

    init(_ graph: NativeGraphIndex) {
        self.graph = graph
        groups = graph.components.map { Group(members: $0) }
        points = Array(repeating: .zero, count: graph.radius.count)
        velocity = points
        offset = points
        parent = Array(repeating: -1, count: graph.radius.count)
    }

    /// Group dense subgraphs by modularity, with stable tie-breaking.
    private func ordered(_ ids: [Int]) -> [Int] {
        guard ids.count >= 24 else { return ids }
        var cluster = Dictionary(uniqueKeysWithValues: ids.map { ($0,$0) })
        var volume = Dictionary(uniqueKeysWithValues: ids.map { ($0, graph.neighbors[$0].count) })
        let total = CGFloat(volume.values.reduce(0,+))
        for _ in 0..<6 {
            var changed = false
            for i in ids {
                let previous = cluster[i]!, degree = graph.neighbors[i].count
                volume[previous, default: 0] -= degree
                var counts = [Int:Int](), keys = [Int]()
                for j in graph.neighbors[i] {
                    let c = cluster[j]!
                    if counts[c] == nil { keys.append(c) }
                    counts[c, default: 0] += 1
                }
                func gain(_ c: Int) -> CGFloat {
                    CGFloat(counts[c, default: 0]) - CGFloat(degree) * CGFloat(volume[c]!) / total
                }
                var best = previous, score = gain(previous)
                for c in keys {
                    let candidate = gain(c)
                    if candidate > score + 1e-9 { best = c; score = candidate }
                }
                cluster[i] = best
                volume[best, default: 0] += degree
                if best != previous { changed = true }
            }
            if !changed { break }
        }
        var buckets = [Int:[Int]](), order = [Int]()
        for i in ids {
            let key = cluster[i]!
            if buckets[key] == nil { order.append(key) }
            buckets[key, default: []].append(i)
        }
        return order.flatMap { buckets[$0]! }
    }

    private func hilbert(_ index: Int, side: Int) -> CGPoint {
        var x = 0, y = 0, step = 1, index = index
        while step < side {
            let rx = (index >> 1) & 1, ry = (index ^ rx) & 1
            if ry == 0 {
                if rx == 1 { x = step - 1 - x; y = step - 1 - y }
                swap(&x,&y)
            }
            x += step*rx; y += step*ry
            index >>= 2; step *= 2
        }
        return CGPoint(x: 65*x, y: 65*y)
    }

    private func bounds(_ ids: [Int]) -> CGRect {
        var a = points[ids[0]], b = a
        for i in ids.dropFirst() {
            a.x = min(a.x, points[i].x); a.y = min(a.y, points[i].y)
            b.x = max(b.x, points[i].x); b.y = max(b.y, points[i].y)
        }
        return CGRect(x: a.x, y: a.y, width: b.x-a.x, height: b.y-a.y)
    }

    private func seed(_ k: Int) {
        let ids = ordered(groups[k].members)
        groups[k].members = ids
        let body = ids.count > 3 ? ids.filter { graph.neighbors[$0].count > 1 } : ids
        var side = 1, center = CGPoint.zero
        while side*side < body.count { side *= 2 }
        for (index,i) in body.enumerated() {
            points[i] = hilbert(index, side: side)
            center.x += points[i].x; center.y += points[i].y
        }
        center.x /= CGFloat(body.count); center.y /= CGFloat(body.count)
        if body.count != ids.count {
            for i in body {
                let leaves = graph.neighbors[i].filter { graph.neighbors[$0].count == 1 }
                let base = points[i]
                let bearing = base == center ? CGFloat(i)*goldenAngle : atan2(base.y-center.y, base.x-center.x)
                var start = 0, ring: CGFloat = 0
                while start < leaves.count {
                    let d = 85 + ring * 56, span = leaves.count <= 5 ? CGFloat.pi*0.9 : turn
                    let count = min(leaves.count - start, max(1, Int(d * span / 60)))
                    for j in 0..<count {
                        let leaf = leaves[start+j]
                        let angle = bearing + ring*goldenAngle + span*((CGFloat(j)+0.5)/CGFloat(count)-0.5)
                        offset[leaf] = CGPoint(x: d*cos(angle), y: d*sin(angle))
                        parent[leaf] = i
                        points[leaf] = CGPoint(x: base.x+offset[leaf].x, y: base.y+offset[leaf].y)
                    }
                    start += count; ring += 1
                }
            }
        }
        let box = bounds(ids)
        for i in ids { points[i].x -= box.midX; points[i].y -= box.midY }
        groups[k].width = box.width + 90
        groups[k].height = box.height + 90
        groups[k].footprint = ids.count == 1 ? 48 : hypot(box.width, box.height)/2 + 65
        if ids.count > 1 { groups[k].heat = 1; queue.append(k) }
    }

    private func place(_ k: Int, _ x: CGFloat, _ y: CGFloat, angle: CGFloat = 0) {
        groups[k].center = CGPoint(x:x, y:y)
        let c = cos(angle), s = sin(angle)
        for i in groups[k].members {
            let p = points[i]
            points[i] = CGPoint(x:x+p.x*c-p.y*s, y:y+p.x*s+p.y*c)
        }
    }

    private func pack() {
        let core = groups.indices.filter { groups[$0].members.count > 3 }.sorted { groups[$0].height > groups[$1].height }
        let outer = groups.indices.filter { groups[$0].members.count <= 3 }.sorted { groups[$0].footprint > groups[$1].footprint }
        let wrap = sqrt(core.reduce(CGFloat.zero) { $0+groups[$1].width*groups[$1].height } * 1.45)
        var x: CGFloat = 0, y: CGFloat = 0, width: CGFloat = 0, row: CGFloat = 0
        for k in core {
            let g = groups[k]
            if x > 0 && x + g.width > wrap { x = 0; y += row; row = 0 }
            groups[k].center = CGPoint(x: x + g.width/2, y: y + g.height/2)
            x += g.width
            width = max(width, x); row = max(row, g.height)
        }
        var rim: CGFloat = 0, start = 0, ring: CGFloat = 0
        for k in core {
            let center = groups[k].center
            place(k, center.x - width/2, center.y - (y+row)/2)
            for i in groups[k].members {
                rim = max(rim, 1.2*hypot(points[i].x, points[i].y) + graph.radius[i] + 45)
            }
        }
        if core.isEmpty, let first = outer.first {
            place(first,0,0); rim = groups[first].footprint; start = 1
        }
        while start < outer.count {
            let foot = groups[outer[start]].footprint, distance = rim+foot+12
            var used: CGFloat = 0, end = start
            while end < outer.count {
                let arc = 2*asin(groups[outer[end]].footprint/distance)
                if used + arc > turn { break }
                used += arc; end += 1
            }
            let spacing = (turn-used)/CGFloat(end-start)
            var angle = -CGFloat.pi/2 + ring*goldenAngle
            for i in start..<end {
                let k = outer[i], half = asin(groups[k].footprint/distance)
                angle += half
                place(k, distance*cos(angle), distance*sin(angle), angle: angle + .pi/2)
                angle += half + spacing
            }
            rim = distance+foot; start = end; ring += 1
        }
    }

    // Barnes–Hut approximation. Coincident points terminate in a bounded leaf.
    private struct Cell {
        let center: CGPoint
        let size: CGFloat
        let mass: CGFloat
        let ids: [Int]
        let children: [Cell]
    }

    private func tree(_ ids: [Int], x: CGFloat, y: CGFloat, size: CGFloat) -> Cell {
        var sum = CGPoint.zero
        let mass = CGFloat(ids.count)
        for i in ids { sum.x += points[i].x; sum.y += points[i].y }
        let center = CGPoint(x: sum.x/mass, y: sum.y/mass)
        if ids.count <= 4 || size < 0.1 {
            return Cell(center: center, size: size, mass: mass, ids: ids, children: [])
        }
        let half = size/2
        var buckets = [[Int]](repeating: [], count: 4)
        for i in ids {
            let b = (points[i].x >= x+half ? 1 : 0) + (points[i].y >= y+half ? 2 : 0)
            buckets[b].append(i)
        }
        var children = [Cell]()
        for k in 0..<4 where !buckets[k].isEmpty {
            children.append(tree(buckets[k], x: x + CGFloat(k%2)*half, y: y + CGFloat(k/2)*half, size: half))
        }
        return Cell(center: center, size: size, mass: mass, ids: [], children: children)
    }

    private func repel(_ i: Int, cell: Cell, force: inout CGPoint) {
        let p = points[i]
        let dx = p.x-cell.center.x, dy = p.y-cell.center.y, d2 = dx*dx+dy*dy
        if cell.size*cell.size < 0.65*d2 {
            let f = 275*cell.mass/(d2+36)
            force.x += dx*f; force.y += dy*f
        } else if !cell.ids.isEmpty {
            for j in cell.ids where i != j {
                let x = p.x == points[j].x ? (i > j ? 0.01 : -0.01) : p.x-points[j].x
                let y = p.y-points[j].y
                let d = hypot(x,y), overlap = graph.radius[i]+graph.radius[j]+13-d
                let f = 275/(d*d+36) + max(0,overlap)*0.17/d
                force.x += x*f; force.y += y*f
            }
        } else {
            for c in cell.children { repel(i, cell:c, force:&force) }
        }
    }

    private func tick(_ k: Int, pin: Int?) {
        let g = groups[k], box = bounds(g.members)
        let root = tree(g.members, x: box.minX, y: box.minY, size: max(1,box.width,box.height)*1.001)
        for i in g.members {
            if i == pin { velocity[i] = .zero; continue }
            let p = points[i], j = parent[i]
            var a = CGPoint(x:(g.center.x-p.x)*0.017, y:(g.center.y-p.y)*0.017)
            if j >= 0 {
                a.x += 0.12*(points[j].x+offset[i].x-p.x)
                a.y += 0.12*(points[j].y+offset[i].y-p.y)
            }
            repel(i, cell:root, force:&a)
            let strength = 0.16 / max(1,sqrt(CGFloat(graph.neighbors[i].count)))
            for neighbor in graph.neighbors[i] {
                let dx = points[neighbor].x-p.x, dy = points[neighbor].y-p.y
                let distance = hypot(dx,dy), rest = 57 + graph.radius[i] + graph.radius[neighbor]
                guard distance > 0 else { continue }
                let f = (distance-rest)*strength/distance
                a.x += dx*f; a.y += dy*f
            }
            velocity[i].x = (velocity[i].x+a.x*g.heat)*0.67
            velocity[i].y = (velocity[i].y+a.y*g.heat)*0.67
        }
        for i in g.members {
            let v = velocity[i]
            let factor = 26 / max(26,hypot(v.x,v.y))
            points[i].x += v.x*factor; points[i].y += v.y*factor
        }
        groups[k].heat *= 0.94
    }

    func advance(move: (Int, CGPoint)? = nil, pin: Int? = nil) -> Frame {
        if !prepared {
            for k in groups.indices { seed(k) }
            pack()
            prepared = true
        }
        if let (i,p) = move, points.indices.contains(i) {
            points[i] = p
            let k = graph.componentOf[i]
            if groups[k].members.count > 1 {
                if groups[k].heat == 0 { queue.append(k) }
                groups[k].heat = max(0.65,groups[k].heat)
            }
        }
        let deadline = ContinuousClock.now + .milliseconds(5)
        var budget = pin == nil ? Int.max : queue.count
        while !queue.isEmpty && budget > 0 && !Task.isCancelled {
            let k = queue[cursor]
            tick(k,pin:pin)
            if groups[k].heat < 0.018 {
                groups[k].heat = 0
                queue.swapAt(cursor,queue.count-1)
                queue.removeLast()
            } else { cursor += 1 }
            if cursor >= queue.count { cursor = 0 }
            budget -= 1
            if ContinuousClock.now >= deadline { break }
        }
        return Frame(points: points, running: !queue.isEmpty)
    }
}
