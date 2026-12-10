import Foundation

/// Retain the original indices so links still reach the same entries after visual grouping.
struct RelationGroupLayout {
    struct Group {
        let type: String
        let indices: [Int]
        let bounds: CGRect
        let onLeft: Bool
        var headerY: CGFloat { bounds.minY + 12 }
    }

    let rowHeight: CGFloat
    let hubY: CGFloat
    let groups: [Group]
    let points: [CGPoint]
    let twoColumns: Bool
    let rootPort: CGPoint
    let height: CGFloat

    init(types: [String], width: CGFloat, parentSize: Int, parentWrapped: Int,
         childSize: Int, childWrapped: Int) {
        let members = Dictionary(grouping: types.indices, by: { types[$0] })
        var seen = Set<String>()
        let orderedTypes = types.filter { seen.insert($0).inserted }
        twoColumns = width >= 460 && orderedTypes.count > 1
        // Allow for two wrapped lines, including the industry tag above a child title.
        let childTextHeight = ceil(max(CGFloat(childSize) * 1.3, CGFloat(childWrapped) * 2.6))
        rowHeight = max(40, childTextHeight + 15)
        let parentTextHeight = ceil(max(CGFloat(parentSize) * 1.3, CGFloat(parentWrapped) * 2.6)) + 16
        let hubHeight = twoColumns ? 43 + parentTextHeight : max(40, parentTextHeight)
        hubY = max(twoColumns ? 48 : 35, hubHeight / 2 + 2)
        rootPort = CGPoint(x: twoColumns ? width / 2 : 20, y: hubY + (twoColumns ? hubHeight / 2 : 20))
        let gap: CGFloat = 17
        let groupWidth = twoColumns ? width / 2 - gap : width - rootPort.x - gap
        var nextY = Array(repeating: max(twoColumns ? 108 : 72, hubY + hubHeight / 2 + 10), count: twoColumns ? 2 : 1)
        var sections: [Group] = []
        var points = Array(repeating: CGPoint.zero, count: types.count)
        for type in orderedTypes {
            guard let indices = members[type] else { continue }
            let column = twoColumns && nextY[1] < nextY[0] ? 1 : 0
            let left = twoColumns && column == 0
            let bounds = CGRect(x: left ? 0 : rootPort.x + gap, y: nextY[column],
                                width: groupWidth, height: 24 + CGFloat(indices.count) * rowHeight + 4)
            sections.append(Group(type: type, indices: indices, bounds: bounds, onLeft: left))
            for (row, index) in indices.enumerated() {
                points[index] = CGPoint(x: left ? bounds.maxX - 20 : bounds.minX + 20,
                                        y: bounds.minY + 24 + (CGFloat(row) + 0.5) * rowHeight)
            }
            nextY[column] = bounds.maxY + 10
        }
        groups = sections
        self.points = points
        height = nextY.max() ?? 0
    }
}
