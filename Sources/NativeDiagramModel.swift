import Foundation

/// Parse the portions that can be represented faithfully by native shapes. If a
/// statement is unknown, show the complete source instead of silently losing it.
struct NativeDiagramModel {
    enum Shape { case box, rounded, circle, decision, actor }
    struct Node {
        let id: String
        var title: String
        var shape: Shape
        var group: String?
    }
    struct Link {
        let from: Int
        let to: Int
        let text: String
        var dashed = false
        var bold = false
        var arrow = true
        var back = false
        var note = false
    }
    var nodes = [Node]()
    var links = [Link]()
    var horizontal = false
    var reverse = false
    var sequence = false
    var heading = ""
    private var ids = [String:Int]()
    private var group: String?
    private var numbering = false
    private var messages = 0

    private static let identifier = try! NSRegularExpression(pattern: #"^[\p{L}\p{N}_.]+(?:-[\p{L}\p{N}_.]+)*"#)
    private static let style = try! NSRegularExpression(pattern: #"^:::[\w-]+"#)
    private static let edge = try! NSRegularExpression(pattern: #"^(<?(?:--+|==+|-\.+-)(?:>|x|o)?)(?:\s*\|([^|]*)\|)?\s*"#)
    private static let labeled = try! NSRegularExpression(pattern: #"^(--|==|-\.)\s+(.+?)\s*(-->|==>|\.->)\s*"#)
    private static let message = try! NSRegularExpression(pattern: #"^([^\s:><-]+)\s*(--?>>?|--?[x)]|<<--?>>)\s*[-+]?([^\s:]+)\s*:\s*(.*)$"#)
    private static let note = try! NSRegularExpression(pattern: #"(?i)^note\s+(?:over|left of|right of)\s+([^,: ]+)(?:\s*,\s*([^: ]+))?\s*:\s*(.*)$"#)
    private static func parts(_ regex: NSRegularExpression, _ line: String) -> [String]? {
        let s = line as NSString
        guard let match = regex.firstMatch(in:line,range:NSRange(location:0,length:s.length)) else { return nil }
        return (0..<match.numberOfRanges).map { i in
            let r = match.range(at:i)
            return r.location == NSNotFound ? "" : s.substring(with:r)
        }
    }

    static func clean(_ source: String) -> String {
        source.trimmingCharacters(in:CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn:"\"\u{60}")))
            .replacingOccurrences(of:#"(?i)<br\s*/?>"#,with:"\n",options:.regularExpression)
            .replacingOccurrences(of:"&amp;",with:"&")
            .replacingOccurrences(of:"&lt;",with:"<")
            .replacingOccurrences(of:"&gt;",with:">")
    }

    private mutating func index(_ id: String, title: String? = nil, shape: Shape = .box) -> Int {
        if let i = ids[id] {
            if let title {
                nodes[i].title = Self.clean(title)
                nodes[i].shape = shape
                if let group { nodes[i].group = group }
            }
            return i
        }
        let i = nodes.count
        nodes.append(Node(id:id,title:Self.clean(title ?? id),shape:shape,group:group))
        ids[id] = i
        return i
    }

    private mutating func takeNode(_ line: inout String) -> Int? {
        guard let id = Self.parts(Self.identifier,line)?.first else { return nil }
        line = String(line.dropFirst(id.count)).trimmingCharacters(in:.whitespaces)
        var shape: Shape = .box
        var title: String?
        let pairs: [(String,String,Shape)] = [
            ("((","))",.circle),("([","])",.rounded),("[[","]]",.box),("[(",")]",.rounded),
            ("{{","}}",.rounded),("[","]",.box),("(",")",.rounded),("{","}",.decision)
        ]
        // Respect quoted punctuation and matching delimiters inside node captions.
        if let (opening,closing,type) = pairs.first(where:{ line.hasPrefix($0.0) }) {
            shape = type
            let text = line.dropFirst(opening.count)
            var quoted = false, depth = 0, cursor = text.startIndex
            while cursor < text.endIndex {
                if text[cursor] == "\"" { quoted.toggle() }
                if !quoted {
                    if text[cursor...].hasPrefix(closing) && depth == 0 {
                        title = String(text[..<cursor])
                        line = String(text[cursor...].dropFirst(closing.count)).trimmingCharacters(in:.whitespaces)
                        break
                    }
                    if text[cursor] == opening.last { depth += 1 }
                    if text[cursor] == closing.first { depth = max(0,depth-1) }
                }
                cursor = text.index(after:cursor)
            }
            guard title != nil else { return nil }
        }
        if let suffix = Self.parts(Self.style,line)?.first {
            line = String(line.dropFirst(suffix.count)).trimmingCharacters(in:.whitespaces)
        }
        return index(id,title:title,shape:shape)
    }

    private mutating func takeList(_ line: inout String) -> [Int]? {
        guard let one = takeNode(&line) else { return nil }
        var result = [one]
        while line.hasPrefix("&") {
            guard result.count < 500 else { return nil }
            line = String(line.dropFirst()).trimmingCharacters(in:.whitespaces)
            guard let next = takeNode(&line) else { return nil }
            result.append(next)
        }
        return result
    }

    private mutating func flow(_ text: String) -> Bool {
        if text.hasPrefix("subgraph ") {
            let title = String(text.dropFirst(9))
            if let first = title.firstIndex(of:"["), title.last == "]" { group = Self.clean(String(title[title.index(after:first)...].dropLast())) }
            else { group = Self.clean(title) }
            return true
        }
        if text == "end" { group = nil; return true }
        if ["classDef ","class ","style ","linkStyle ","direction "].contains(where:text.hasPrefix) { return true }
        var line = text
        guard var source = takeList(&line) else { return false }
        while !line.isEmpty {
            let token: String, label: String, length: Int
            if let m = Self.parts(Self.labeled,line) {
                token = m[3]; label = m[2]; length = m[0].count
            } else if let m = Self.parts(Self.edge,line) {
                token = m[1]; label = m[2]; length = m[0].count
            } else { return false }
            line = String(line.dropFirst(length)).trimmingCharacters(in:.whitespaces)
            guard let target = takeList(&line), source.count * target.count + links.count <= 2000 else { return false }
            for a in source {
                for b in target {
                    links.append(Link(from:a,to:b,text:Self.clean(label),dashed:token.contains("."),
                                      bold:token.contains("="),arrow:token.hasSuffix(">"),back:token.hasPrefix("<")))
                }
            }
            source = target
        }
        return true
    }

    private mutating func interaction(_ line: String) -> Bool {
        if line == "autonumber" { numbering = true; return true }
        if line.hasPrefix("participant ") || line.hasPrefix("actor ") {
            let raw = String(line.dropFirst(line.hasPrefix("actor ") ? 6 : 12))
            let fields = raw.components(separatedBy:" as ")
            _ = index(fields[0],title:fields.last,shape:line.hasPrefix("actor ") ? .actor : .rounded)
            return true
        }
        if line.hasPrefix("activate ") || line.hasPrefix("deactivate ") { return true }
        if let m = Self.parts(Self.note,line) {
            let a = index(m[1]), b = m[2].isEmpty ? a : index(m[2])
            links.append(Link(from:a,to:b,text:Self.clean(m[3]),note:true))
            return true
        }
        if ["loop ","opt ","alt ","else ","par ","and ","critical ","break ","rect "].contains(where:line.hasPrefix) || line == "end" {
            links.append(Link(from:0,to:-1,text:line,note:true))
            return true
        }
        guard let m = Self.parts(Self.message,line) else { return false }
        let a = index(m[1]), b = index(m[3])
        messages += 1
        let number = numbering ? String(messages)+". " : ""
        links.append(Link(from:a,to:b,text:number+Self.clean(m[4]),dashed:m[2].contains("--"),back:m[2].hasPrefix("<")))
        return true
    }

    init?(_ raw: String) {
        guard raw.utf8.count < 250_000 else { return nil }
        var lines = [String]()
        for part in raw.components(separatedBy:.newlines) {
            let trimmed = part.trimmingCharacters(in:.whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("%%") || trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") { continue }
            var line = "", quoted = false, depth = 0
            for c in trimmed {
                if c == "\"" { quoted.toggle() }
                if !quoted {
                    if "[({".contains(c) { depth += 1 }
                    if "])}".contains(c) { depth = max(depth-1,0) }
                    if c == ";" && depth == 0 {
                        if !line.isEmpty { lines.append(line.trimmingCharacters(in:.whitespaces)) }
                        line = ""
                        continue
                    }
                }
                line.append(c)
            }
            if !line.isEmpty { lines.append(line.trimmingCharacters(in:.whitespaces)) }
        }
        guard let first = lines.first else { return nil }
        let header = first.split(whereSeparator:\.isWhitespace)
        if first == "sequenceDiagram" { sequence = true }
        else if header.count == 2, ["flowchart","graph"].contains(String(header[0])) {
            let dir = header[1]
            guard ["TD","TB","LR","RL","BT"].contains(String(dir)) else { return nil }
            horizontal = dir == "LR" || dir == "RL"
            reverse = dir == "BT" || dir == "RL"
        } else { return nil }
        for line in lines.dropFirst() where !line.isEmpty {
            if line.hasPrefix("title ") { heading = String(line.dropFirst(6)); continue }
            let ok = sequence ? interaction(line) : flow(line)
            if !ok || nodes.count > 500 || links.count > 2000 { return nil }
        }
        if nodes.isEmpty { return nil }
    }

    /// Rank forward dependencies by longest path. Back edges in a cycle remain
    /// visible; they never increase the rank indefinitely.
    func ranks() -> [[Int]] {
        var adjacent = [[Int]](repeating:[],count:nodes.count)
        var pending = [Int](repeating:0,count:nodes.count)
        for link in links where !link.note && link.from != link.to {
            adjacent[link.from].append(link.to)
            pending[link.to] += 1
        }
        var result = [[Int]](), used = Set<Int>()
        while used.count < nodes.count {
            var next = nodes.indices.filter { !used.contains($0) && pending[$0] == 0 }
            if next.isEmpty, let first = nodes.indices.first(where:{ !used.contains($0) }) { next = [first] }
            for i in next {
                used.insert(i)
                for j in adjacent[i] { pending[j] -= 1 }
            }
            result.append(next)
        }
        return reverse ? result.reversed() : result
    }
}

struct NativeDiagramPie {
    let title: String
    let parts: [(label: String, value: Double)]
    let showData: Bool
    let total: Double

    init?(_ raw: String) {
        let lines = raw.components(separatedBy:.newlines).map { $0.trimmingCharacters(in:.whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("%%") && !$0.hasPrefix("\u{60}\u{60}\u{60}") && !$0.hasPrefix("~~~") }
        guard let header = lines.first, header == "pie" || header.hasPrefix("pie ") else { return nil }
        showData = header.hasPrefix("pie showData")
        var heading = header.range(of:" title ").map { String(header[$0.upperBound...]) } ?? ""
        var values = [(String,Double)](), sum: Double = 0
        for line in lines.dropFirst() {
            if line.hasPrefix("title ") { heading = String(line.dropFirst(6)); continue }
            guard let delimiter = line.lastIndex(of:":"),
                  let n = Double(line[line.index(after:delimiter)...].trimmingCharacters(in:.whitespaces)),
                  n.isFinite, n >= 0 else { return nil }
            values.append((NativeDiagramModel.clean(String(line[..<delimiter])), n))
            sum += n
        }
        guard values.count > 0 && values.count <= 500 && sum > 0 && sum.isFinite else { return nil }
        title = heading
        parts = values
        total = sum
    }
}
