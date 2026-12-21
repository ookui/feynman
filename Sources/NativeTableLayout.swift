import AppKit

/// Size automatic columns from the visible labels rather than source URL lengths.
/// User-sized columns are fixed even when every column has been adjusted.
struct NativeTableGeometry {
    private(set) var x: [CGFloat] = [0]
    private(set) var y: [CGFloat] = [0]
    var width: CGFloat { x.last ?? 0 }
    var height: CGFloat { y.last ?? 0 }

    static let minimumWidth: CGFloat = 48
    static let edgeTolerance: CGFloat = 7

    struct Column {
        let longest: CGFloat
        let minimum: CGFloat
        let compact: CGFloat
        let preferred: CGFloat
        // Give up a few points of padding before wrapping an almost-fitting label.
        var snug: CGFloat { max(compact,preferred-6) }

        init(_ c: Int, measures: [[CGFloat]], keepTogether: Bool = false) {
            let heading = measures[0][c]
            var peak: CGFloat = 0, second: CGFloat = 0, total: CGFloat = 0
            for row in measures.dropFirst() {
                second = max(second,min(peak,row[c]))
                peak = max(peak,row[c])
                total += row[c]
            }
            let demand = max(heading,(peak + total / CGFloat(max(1,measures.count-1)))/2)
            longest = max(heading,peak)
            minimum = max(minimumWidth,ceil(max(min(48,longest),min(72,heading*0.56),min(216,demand*0.4))) + 14)
            // A single unusually long entry can use two lines while the
            // header and every other label still fit on one.
            let usual = max(heading,second)
            let wrapOne = !keepTogether && measures.count >= 4 && peak >= 120 && peak > 1.6 * usual
            let target = wrapOne ? max(usual,peak/2 + 6) : longest
            preferred = max(minimum,min(648,ceil(target)+22))
            compact = max(minimum,min(preferred,max(96,min(128,ceil(heading)+16))))
        }
    }

    static func widths(for available: CGFloat, columns: [Column], fixed: [CGFloat?]) -> [CGFloat] {
        var widths = columns.indices.map { fixed[$0] ?? columns[$0].minimum }
        var extra = available - widths.reduce(0,+)
        // Fit short labels and figures first. Surplus beyond actual content
        // stays outside the table, including after a manual resize.
        let automatic = columns.indices.filter { fixed[$0] == nil }
        for target in [\Column.compact,\Column.snug,\Column.preferred] where extra > 0 {
            let need = automatic.reduce(CGFloat.zero) { $0 + columns[$1][keyPath:target] - widths[$1] }
            guard need > 0 else { continue }
            let fraction = min(1,extra/need)
            for c in automatic { widths[c] += fraction * (columns[c][keyPath:target] - widths[c]) }
            extra -= need
        }
        return widths
    }

    func resizeColumn(at p: NSPoint) -> Int? {
        guard p.y >= 0, p.y < height else { return nil }
        return x.indices.dropFirst().first { abs(x[$0]-p.x) < Self.edgeTolerance }.map { $0-1 }
    }

    /// Moving a divider in a centered grid also moves the opposite edge.
    /// Beyond the viewport, only the dragged side moves. Work from the
    /// original width to keep the transition continuous in both directions.
    static func resizeDelta(width: CGFloat, viewport: CGFloat, movement: CGFloat) -> CGFloat {
        let excess = width - viewport
        let end = (excess > 0 ? excess : excess/2) + movement
        return ((end > 0 ? end : end*2) - excess).rounded()
    }

    mutating func resize(widths: [CGFloat], heights: [CGFloat]) {
        x = [0]; y = [0]
        var right: CGFloat = 0
        for w in widths { right += w; x.append(right.rounded()) }
        for h in heights { y.append(height+h) }
    }
    mutating func update(row: Int, height: CGFloat) {
        let delta = height - (y[row+1]-y[row])
        guard delta != 0 else { return }
        for i in (row+1)..<y.count { y[i] += delta }
    }
    func rect(_ cell: NativeTableCell) -> NSRect {
        NSRect(x:x[cell.column], y:y[cell.row], width:x[cell.column+1]-x[cell.column], height:y[cell.row+1]-y[cell.row])
    }
    func at(_ p: NSPoint) -> NativeTableCell? {
        guard p.x >= 0, p.y >= 0, p.x < width, p.y < height else { return nil }
        func index(_ a: [CGFloat], _ position: CGFloat) -> Int {
            var l = 0, r = a.count-1
            while r-l > 1 {
                let mid = (l+r)/2
                if a[mid] <= position { l = mid } else { r = mid }
            }
            return l
        }
        return .init(row:index(y,p.y), column:index(x,p.x))
    }
}

@MainActor enum NativeLinkHover {
    static let attributes: [NSAttributedString.Key:Any] = [
        .backgroundColor: NativeTableStyle.adaptive(0xd7e8fb,0x334e6a),
        .foregroundColor: NativeTableStyle.adaptive(0x153f70,0xe8f4ff),
        .underlineStyle: NSUnderlineStyle.single.rawValue
    ]
}

@MainActor enum NativeTableStyle {
    static let options: NSString.DrawingOptions = [.usesLineFragmentOrigin,.usesFontLeading]
    static let font = NSFont.monospacedDigitSystemFont(ofSize:12,weight:.regular)
    static let header = NSFont.monospacedDigitSystemFont(ofSize:12,weight:.semibold)

    fileprivate static func adaptive(_ light: Int, _ dark: Int) -> NSColor {
        NSColor(name:nil) { appearance in
            let value = appearance.bestMatch(from:[.aqua,.darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(value >> 16)/255, green:CGFloat((value >> 8)&255)/255,
                           blue:CGFloat(value&255)/255,alpha:1)
        }
    }
    static let headingFill = adaptive(0xeeeeee,0x393939)
    static let headingInk = adaptive(0x292929,0xf1f1f1)
    static let ink = adaptive(0x333333,0xe6e6e6)
    static let surface = adaptive(0xffffff,0x212121)
    static let stripe = adaptive(0xf9f9f9,0x282828)
    static let divider = adaptive(0xe0e0e0,0x484848)
    static let headingDivider = adaptive(0xcccccc,0x606060)
    static let edge = adaptive(0xd0d0d0,0x565656)
    static let selectionOverlay = adaptive(0x000000,0xffffff).withAlphaComponent(0.09)
    static let selectionEdge = adaptive(0x777777,0xbcbcbc)
    static let textSelection = adaptive(0xc7c7c7,0x636363)
    static let linkInk = adaptive(0x305b82,0xa1c9ee)
    static let markedInk = NSColor(srgbRed:0.18,green:0.18,blue:0.18,alpha:1)

    // Respect explicit Markdown alignment. Consecutive numbers (including
    // signed changes, currency and unit suffixes) line up even in plain GFM.
    private static let figure = try! NSRegularExpression(pattern:
        #"^(?:[+−–-]|[（(])?\s*(?:[￥¥$€£]|USD|CNY|HKD)?\s*\d[\d,，]*(?:\.\d+)?\s*(?:[%％‰倍]|x|bps?|pct|(?:万|亿|千|百)?(?:美元|港元|元|股|台|件|套|人|吨)?)[）)]?$"#,
        options:.caseInsensitive)
    static func displayAlignment(_ explicit: NativeTableModel.Alignment, labels: [[NSAttributedString]],
                                 column: Int) -> NativeTableModel.Alignment {
        guard explicit == .natural else { return explicit }
        var hasNumber = false
        for row in labels.dropFirst() {
            let value = row[column].string.trimmingCharacters(in:.whitespaces)
            if ["","-","–","—","--","N/A","n/a"].contains(value) { continue }
            guard value.utf16.count < 64,
                  figure.firstMatch(in:value,range:NSRange(location:0,length:value.utf16.count)) != nil else { return .natural }
            hasNumber = true
        }
        return hasNumber ? .right : .natural
    }

    /// Keep the original 7pt inset in dense grids. Use surplus width only
    /// when the longest label fits, so styling does not induce new line wraps.
    static func inset(width: CGFloat, longest: CGFloat) -> CGFloat {
        min(12,max(7,floor((width-longest-2)/2)))
    }
    static func paragraph(_ align: NativeTableModel.Alignment) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = 18
        style.alignment = align == .right ? .right : align == .center ? .center : .left
        style.lineBreakMode = .byWordWrapping
        return style
    }

    private static let marks = try! NSRegularExpression(pattern: #"<mark data-hl="([a-z]+)">(.*?)</mark>|==(.*?)=="#)
    private static let colors = ["person":0xedf0d7,"mom":0xfcecd3,"investlog":0xddf3ec,"org":0xe5eefe,
                                 "books":0xe8eef6,"event":0xefe7f7,"insight":0xf3ecf5,"project":0xf8eaf2]

    static func color(_ key: String) -> NSColor? {
        guard let rgb = colors[key] else { return nil }
        return NSColor(displayP3Red: CGFloat(rgb >> 16)/255, green:CGFloat((rgb >> 8)&255)/255, blue:CGFloat(rgb&255)/255,alpha:1)
    }
    static func label(_ raw: String, header isHeader: Bool, align: NativeTableModel.Alignment) -> NSAttributedString {
        let text = NativeTableModel.plain(raw)
        let base: [NSAttributedString.Key: Any] = [.font:isHeader ? header : font, .foregroundColor:isHeader ? headingInk : ink, .paragraphStyle:paragraph(align)]
        if !text.contains(where: { "*~_`[<&=".contains($0) }) { return NSAttributedString(string:text,attributes:base) }
        let result = NSMutableAttributedString()
        func append(_ segment: String, color: String? = nil) {
            let offset = result.length
            if let parsed = try? AttributedString(markdown:segment,options:.init(interpretedSyntax:.inlineOnlyPreservingWhitespace)) {
                for run in parsed.runs {
                    var attrs = base
                    let intent = run.inlinePresentationIntent ?? []
                    var face = isHeader || intent.contains(.stronglyEmphasized) ? header : font
                    if intent.contains(.emphasized) { face = NSFontManager.shared.convert(face,toHaveTrait:.italicFontMask) }
                    if intent.contains(.code) { face = NSFont.monospacedSystemFont(ofSize:12,weight:.regular) }
                    if intent.contains(.strikethrough) { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
                    attrs[.font] = face
                    if let link = run.link {
                        attrs[.link] = link.absoluteString
                        attrs[.foregroundColor] = linkInk
                        attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
                    }
                    result.append(NSAttributedString(string:String(parsed[run.range].characters),attributes:attrs))
                }
            } else { result.append(NSAttributedString(string:segment,attributes:base)) }
            if let color, let fill = Self.color(color) {
                result.addAttributes([.backgroundColor:fill, .foregroundColor:markedInk],
                                     range:NSRange(location:offset,length:result.length-offset))
            }
        }
        let source = text as NSString
        var cursor = 0
        for match in marks.matches(in:text,range:NSRange(location:0,length:source.length)) {
            if cursor < match.range.location { append(source.substring(with:NSRange(location:cursor,length:match.range.location-cursor))) }
            if match.range(at:1).location == NSNotFound { append(source.substring(with:match.range(at:3)),color:"person") }
            else { append(source.substring(with:match.range(at:2)),color:source.substring(with:match.range(at:1))) }
            cursor = NSMaxRange(match.range)
        }
        if cursor < source.length { append(source.substring(from:cursor)) }
        return result
    }

    static func height(_ label: NSAttributedString, width: CGFloat, inset: CGFloat = 7) -> CGFloat {
        let size = NSSize(width:max(1,width-2*inset),height:CGFloat.greatestFiniteMagnitude)
        return max(18,ceil(label.boundingRect(with:size,options:options).height)) + 12
    }
}
