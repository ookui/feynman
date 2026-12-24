import NoteCore

/// Collect integer pairs in one buffer. Directed arrows remain distinct on
/// the canvas. A page's related list includes both directions in project order.
struct KnowledgeLinks {
    private var pairs = [NCLink]()

    mutating func append(_ source: Int, _ target: Int) {
        pairs.append(NCLink(source:source, target:target))
    }

    private mutating func normalize(_ nodes: Int) -> ArraySlice<NCLink> {
        let count = pairs.withUnsafeMutableBufferPointer {
            nc_links_normalize($0.baseAddress, $0.count, nodes)
        }
        return pairs.prefix(count)
    }

    mutating func directed(_ nodes: Int) -> [[Int]] {
        normalize(nodes).map { [$0.source, $0.target] }
    }

    struct Neighbors {
        private var starts = [Int]()
        private var targets = [Int]()

        init() {}

        init(entries: [Entry], offsets: [String:Int]) {
            var links = KnowledgeLinks()
            for (index, entry) in entries.enumerated() {
                for key in entry.links {
                    guard let to = offsets[key], to != index else { continue }
                    links.append(index,to)
                    links.append(to,index)
                }
            }
            guard !links.pairs.isEmpty else { return }
            let normalized = links.normalize(entries.count)
            starts = Array(repeating:0, count:entries.count+1)
            targets.reserveCapacity(normalized.count)
            for pair in normalized {
                starts[pair.source+1] += 1
                targets.append(pair.target)
            }
            for i in entries.indices { starts[i+1] += starts[i] }
        }

        func entries(at index: Int, in items: [Entry]) -> [Entry] {
            guard !starts.isEmpty else { return [] }
            return targets[starts[index]..<starts[index+1]].map { items[$0] }
        }
    }
}
