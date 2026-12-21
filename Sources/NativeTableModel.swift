import Foundation

/// Positions in a table exclude its Markdown delimiter row.
struct NativeTableCell: Hashable {
    var row = 0
    var column = 0
}

struct NativeTableSelection {
    let rows: ClosedRange<Int>
    let columns: ClosedRange<Int>

    init(_ a: NativeTableCell, _ b: NativeTableCell) {
        rows = min(a.row,b.row)...max(a.row,b.row)
        columns = min(a.column,b.column)...max(a.column,b.column)
    }
    func contains(_ cell: NativeTableCell) -> Bool {
        rows.contains(cell.row) && columns.contains(cell.column)
    }
}

/// Preserve the source, including optional outer pipes and short rows. Ordinary
/// typing reparses just the affected line. Only structural edits rebuild the grid.
struct NativeTableModel {
    enum Alignment: String { case natural = "---", left = ":---", center = ":---:", right = "---:" }
    private struct Line {
        let source: String
        let ranges: [NSRange]
        let values: [String]
        init(_ source: String) {
            self.source = source
            let text = source as NSString
            var pipes = [Int](), i = 0
            while i < text.length {
                let ch = text.character(at: i)
                if ch == 124 { pipes.append(i) }
                i += ch == 92 ? 2 : 1
            }
            func space(_ k: Int) -> Bool {
                let unit = text.character(at: k)
                return unit == 32 || unit == 9
            }
            var left = 0, right = text.length
            while left < right && space(left) { left += 1 }
            while right > left && space(right - 1) { right -= 1 }
            let start = pipes.first == left ? left + 1 : 0
            let end = pipes.last == right - 1 ? right - 1 : text.length
            var result = [NSRange](), cursor = start
            func append(_ stop: Int) {
                var first = cursor, last = stop
                while first < last && space(first) { first += 1 }
                if first == last { first = (cursor + stop)/2; last = first }
                while last > first && space(last-1) { last -= 1 }
                if first <= last { result.append(NSRange(location:first, length:last-first)) }
                cursor = stop + 1
            }
            for pipe in pipes where pipe >= start && pipe < end { append(pipe) }
            if cursor <= end { append(end) }
            ranges = result
            values = result.map { text.substring(with: $0) }
        }
    }

    private var lines: [Line]
    private var separator: String
    private let indent: String
    private let newline: String
    private let trailing: Bool
    private(set) var alignments: [Alignment]
    private(set) var markdown: String
    var rowCount: Int { lines.count }
    var columnCount: Int { alignments.count }
    var last: NativeTableCell { .init(row: rowCount-1, column:columnCount-1) }
    var all: NativeTableSelection { .init(.init(),last) }

    init?(_ source: String) {
        guard let lineBreak = source.first(where: { $0.isNewline }) else { return nil }
        newline = String(lineBreak)
        trailing = source.last?.isNewline == true
        var parts = source.split(omittingEmptySubsequences: false, whereSeparator: { $0.isNewline }).map(String.init)
        if trailing { parts.removeLast() }
        guard parts.count >= 2, parts[0].contains("|") || parts[1].contains("|") else { return nil }
        indent = String(parts[0].prefix(while: { $0 == " " || $0 == "\t" }))
        separator = parts.remove(at: 1)
        let divider = Line(separator)
        lines = parts.map(Line.init)
        guard !divider.values.isEmpty, lines[0].values.count == divider.values.count else { return nil }
        var parsed = [Alignment]()
        for value in divider.values {
            let left = value.first == ":", right = value.last == ":"
            let dashes = value.dropFirst(left ? 1 : 0).dropLast(right ? 1 : 0)
            guard !dashes.isEmpty, dashes.allSatisfy({ $0 == "-" }) else { return nil }
            parsed.append(left ? (right ? .center : .left) : (right ? .right : .natural))
        }
        alignments = parsed
        markdown = source
    }

    static func create(rows: Int = 3, columns: Int = 3) -> String {
        let count = min(100, max(1, columns))
        let header = (1...count).map { "列 \($0)" }
        let body = Array(repeating: Array(repeating:"", count:count), count:min(1000,max(1,rows))-1)
        return ([header, Array(repeating:"---",count:count)] + body).map { "| " + $0.joined(separator:" | ") + " |" }.joined(separator:"\n")
    }

    subscript(_ row: Int, _ column: Int) -> String {
        lines[row].values.indices.contains(column) ? lines[row].values[column] : ""
    }
    func clamped(_ cell: NativeTableCell) -> NativeTableCell {
        .init(row:max(0,min(last.row,cell.row)), column:max(0,min(last.column,cell.column)))
    }

    // Source offsets throughout the editor are UTF-16, including for emoji and CRLF.
    func locate(_ offset: Int) -> (cell: NativeTableCell, range: NSRange) {
        var start = 0, distance = Int.max
        var result = (NativeTableCell(), NSRange(location:0,length:0))
        for (r, line) in lines.enumerated() {
            for (c, local) in line.ranges.prefix(columnCount).enumerated() {
                let range = NSRange(location:start + local.location,length:local.length)
                let d = max(0, range.location - offset, offset - NSMaxRange(range))
                if d < distance {
                    distance = d
                    result = (NativeTableCell(row:r,column:c),range)
                    if d == 0 { return result }
                }
            }
            start += line.source.utf16.count + newline.utf16.count
            if r == 0 { start += separator.utf16.count + newline.utf16.count }
            if start > offset && distance < start - offset { break }
        }
        return result
    }

    func enumerateCells(in selection: NSRange, _ apply: (NativeTableCell, NSRange, NSRange) -> Void) {
        var start = 0
        for (r,line) in lines.enumerated() {
            if start >= NSMaxRange(selection) { break }
            if start + line.source.utf16.count > selection.location {
                for (c,local) in line.ranges.prefix(columnCount).enumerated() {
                    let range = NSRange(location:start+local.location,length:local.length)
                    let overlap = NSIntersectionRange(range,selection)
                    if overlap.length > 0 {
                        apply(.init(row:r,column:c),NSRange(location:overlap.location-range.location,length:overlap.length),overlap)
                    }
                }
            }
            start += line.source.utf16.count + newline.utf16.count
            if r == 0 { start += separator.utf16.count + newline.utf16.count }
        }
    }

    static func encode(_ value: String) -> String {
        var encoded = "", escaped = false
        for ch in value {
            if ch.isNewline { encoded += "<br>" }
            else {
                if ch == "|" && !escaped { encoded += "\\" }
                encoded.append(ch)
            }
            escaped = ch == "\\" && !escaped
        }
        return encoded
    }

    static func plain(_ value: String) -> String {
        let text = value.replacingOccurrences(of: "\\|",with:"|")
        return text.contains("<") ? text.replacingOccurrences(of: #"<br\s*/?\s*>"#,with:"\n",options:[.regularExpression,.caseInsensitive]) : text
    }

    private func padded(_ line: Line) -> [String] {
        line.values + Array(repeating: "", count:max(0,columnCount-line.values.count))
    }
    private func formatted(_ values: [String]) -> String {
        indent + "| " + values.joined(separator:" | ") + " |"
    }
    private mutating func sync() {
        var parts = lines.map(\.source)
        parts.insert(separator,at:1)
        markdown = parts.joined(separator:newline) + (trailing ? newline : "")
    }

    private mutating func replace(_ row: Int, _ column: Int, _ values: [String]) {
        let line = lines[row]
        if column + values.count <= line.values.count {
            let changed = NSMutableString(string:line.source)
            for i in values.indices.reversed() {
                let range = line.ranges[column+i]
                let text = values[i]
                let spacer = text.hasSuffix("\\") && NSMaxRange(range) < changed.length && changed.character(at:NSMaxRange(range)) == 124
                changed.replaceCharacters(in:range,with:text + (spacer ? " " : ""))
            }
            let next = Line(changed as String)
            if next.values.count == line.values.count && (row != 0 || changed.contains("|") || separator.contains("|")) {
                lines[row] = next
                return
            }
        }
        var cells = padded(line)
        cells.replaceSubrange(column..<(column+values.count),with:values)
        lines[row] = Line(formatted(cells))
    }

    func rowSource(_ row: Int) -> String { lines[row].source }

    mutating func set(_ value: String, at cell: NativeTableCell, original: String? = nil) {
        // A space typed at the end of the cell is part of that edit. Do not
        // reinterpret it as additional Markdown padding on the next keystroke.
        if let original { lines[cell.row] = Line(original) }
        replace(cell.row,cell.column,[Self.encode(value)])
        sync()
    }

    // Use the original Markdown for an entire-table copy. Multi-cell selections
    // use spreadsheet quoting, so pasted newlines, quotes and empty rows survive.
    func tsv(_ rect: NativeTableSelection) -> String {
        rect.rows.map { row in
            rect.columns.map { column in
                let value = Self.plain(self[row,column])
                if (rect.columns.count == 1 && rect.rows.count > 1 && value.isEmpty) || value.contains(where: { $0 == "\t" || $0.isNewline || $0 == "\"" }) {
                    return "\"" + value.replacingOccurrences(of:"\"",with:"\"\"") + "\""
                }
                return value
            }.joined(separator:"\t")
        }.joined(separator:"\n")
    }

    static func cells(_ input: String) -> [[String]] {
        if let table = NativeTableModel(input) {
            return table.lines.map { table.padded($0).prefix(table.columnCount).map(Self.plain) }
        }
        var rows = [[String]](), row = [String](), field = "", quoted = false
        var index = input.startIndex
        while index < input.endIndex {
            let ch = input[index]
            index = input.index(after:index)
            if ch == "\"" && (quoted || field.isEmpty) {
                if quoted && index < input.endIndex && input[index] == "\"" {
                    field.append(ch)
                    index = input.index(after:index)
                } else { quoted.toggle() }
            } else if !quoted && (ch == "\t" || ch.isNewline) {
                row.append(field)
                field = ""
                if ch.isNewline { rows.append(row); row = [] }
            } else { field.append(ch) }
        }
        if input.last?.isNewline != true || !field.isEmpty || !row.isEmpty || rows.isEmpty {
            row.append(field)
            rows.append(row)
        }
        return rows
    }

    mutating func paste(_ text: String, into rect: NativeTableSelection) {
        let data = Self.cells(text)
        let fill = data.count == 1 && data[0].count == 1
        let width = fill ? rect.columns.count : data.map(\.count).max() ?? 1
        let height = fill ? rect.rows.count : data.count
        let first = rect.columns.lowerBound, top = rect.rows.lowerBound
        if first + width > columnCount {
            alignments.append(contentsOf:repeatElement(.natural,count:first+width-columnCount))
            separator = formatted(alignments.map(\.rawValue))
            for r in lines.indices { lines[r] = Line(formatted(padded(lines[r]))) }
        }
        while rowCount < top+height { lines.append(Line(formatted(Array(repeating:"",count:columnCount)))) }
        for i in 0..<height {
            let row = fill ? Array(repeating:data[0][0],count:width) : data[i]
            let values = row.map(Self.encode) + Array(repeating:"",count:width-row.count)
            replace(top+i,first,values)
        }
        sync()
    }

    /// A nil result denotes an unknown command. Deleting all rows or columns
    /// leaves an empty source, which the enclosing document removes in one undo step.
    mutating func operate(_ command: String, at cell: NativeTableCell, selection: NativeTableSelection,
                          widths: inout [CGFloat?]) -> NativeTableCell? {
        var target = cell
        var rows = lines.map(padded)
        let r = cell.row, c = cell.column
        let blank = Array(repeating:"",count:columnCount)
        switch command {
        case "deleteTable": markdown = ""; return cell
        case "rowAbove", "rowBelow":
            let at = max(1, r + (command == "rowBelow" ? 1 : 0))
            rows.insert(blank,at:at)
            target.row = at
        case "deleteRow":
            rows.removeSubrange(selection.rows)
            target.row = selection.rows.lowerBound
        case "columnLeft", "columnRight":
            let at = c + (command == "columnRight" ? 1 : 0)
            for i in rows.indices { rows[i].insert("",at:at) }
            alignments.insert(.natural,at:at)
            widths.insert(nil,at:at)
            target.column = at
        case "deleteColumn":
            for i in rows.indices { rows[i].removeSubrange(selection.columns) }
            alignments.removeSubrange(selection.columns)
            widths.removeSubrange(selection.columns)
            target.column = selection.columns.lowerBound
        case "moveRowUp", "moveRowDown":
            let to = r + (command == "moveRowUp" ? -1 : 1)
            guard r > 0, to > 0, to < rowCount else { return cell }
            rows.swapAt(r,to)
            target.row = to
        case "moveColumnLeft", "moveColumnRight":
            let to = c + (command == "moveColumnLeft" ? -1 : 1)
            guard alignments.indices.contains(to) else { return cell }
            for i in rows.indices { rows[i].swapAt(c,to) }
            alignments.swapAt(c,to)
            widths.swapAt(c,to)
            target.column = to
        case "alignLeft", "alignCenter", "alignRight":
            for i in selection.columns { alignments[i] = command == "alignLeft" ? .left : command == "alignCenter" ? .center : .right }
        default: return nil
        }
        guard !rows.isEmpty && columnCount > 0 else { markdown = ""; return target }
        lines = rows.map { Line(formatted($0)) }
        separator = formatted(alignments.map(\.rawValue))
        sync()
        return clamped(target)
    }
}
