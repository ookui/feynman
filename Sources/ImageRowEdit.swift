import Foundation

/// Plan one TextKit replacement per gesture. Keep the original image references
/// (including embedded SVG) and use source offsets to distinguish duplicates.
enum ImageRowEdit {
    enum Placement { case left, right, above, below }
    typealias Edit = (range: NSRange, value: String)

    struct Item {
        let range: NSRange
        let source: NativeMediaSource

        func encoded(row: String?, weight: Double) -> String {
            var metadata = source.metadata
            metadata.row = row
            metadata.weight = weight
            return source.withMetadata(metadata)
        }
    }

    private struct Row {
        let range: NSRange
        let id: String?
        let newline: String

        // A drag can outlive a document update. Never replace a range that
        // now contains other paragraphs or a different picture.
        init?(_ items: [Item], in text: NSString) {
            guard let first = items.first, let last = items.last else { return nil }
            let start = first.range.location
            id = first.source.metadata.row
            guard items.count == 1 || id != nil else { return nil }
            var next = start
            for item in items {
                let r = item.range
                guard r.location == next, r.location >= 0, r.location < text.length,
                      r.length > 0, r.length <= text.length - r.location,
                      !item.source.isVideo, item.source.metadata.row == id,
                      text.substring(with:r).utf8.elementsEqual(item.source.replacingSuffix(item.source.suffix).utf8)
                else { return nil }
                var end = 0
                text.getLineStart(nil, end:&next, contentsEnd:&end, for:NSRange(location:NSMaxRange(r)-1,length:1))
                guard end == NSMaxRange(r) else { return nil }
            }
            guard text.lineRange(for:NSRange(location:start,length:0)).location == start else { return nil }
            range = NSUnionRange(first.range, last.range)
            let end = NSMaxRange(first.range)
            if end < text.length {
                let nextLine = NSMaxRange(text.lineRange(for:NSRange(location:end-1,length:1)))
                newline = text.substring(with:NSRange(location:end,length:nextLine-end))
            } else if start > 0 {
                var prior = 0
                text.getLineStart(nil, end:nil, contentsEnd:&prior, for:NSRange(location:start-1,length:1))
                newline = text.substring(with:NSRange(location:prior,length:start-prior))
            } else { newline = "\n" }
        }

        func render(_ items: [Item], weights: [Double]? = nil) -> String {
            let group = items.count > 1 ? id ?? UUID().uuidString : nil
            return items.enumerated().map { i, item in
                let weight = weights?[i] ?? item.source.metadata.weight
                return item.encoded(row:group, weight:group == nil ? 1 : weight)
            }.joined(separator:newline)
        }

        // Each new column gets an equal share without resetting the user's
        // proportions between existing columns.
        func inserting(_ images: [Item], into row: [Item], at slot: Int) -> String? {
            var weights = row.map { $0.source.metadata.weight }
            let average = weights.reduce(0,+) / Double(weights.count)
            guard average.isFinite else { return nil }
            weights.insert(contentsOf:repeatElement(average,count:images.count), at:slot)
            var joined = row
            joined.insert(contentsOf:images,at:slot)
            return render(joined,weights:weights)
        }
    }

    static func insert(in text: NSString, row: [Item], target: Int, placement: Placement,
                       images: [NativeMediaSource]) -> Edit? {
        guard row.indices.contains(target), !images.isEmpty, let destination = Row(row,in:text) else { return nil }
        let incoming = images.map { Item(range:NSRange(location:NSNotFound,length:0),source:$0) }
        switch placement {
        case .left, .right:
            let slot = target + (placement == .right ? 1 : 0)
            guard let value = destination.inserting(incoming,into:row,at:slot) else { return nil }
            return (destination.range,value)
        case .above, .below:
            let group = incoming.count > 1 ? UUID().uuidString : nil
            let value = incoming.map { $0.encoded(row:group,weight:1) }.joined(separator:destination.newline)
            let above = placement == .above
            let offset = above ? destination.range.location : NSMaxRange(destination.range)
            return (NSRange(location:offset,length:0),above ? value + destination.newline : destination.newline + value)
        }
    }

    static func remove(in text: NSString, row: [Item], index: Int) -> Edit? {
        guard row.indices.contains(index), let source = Row(row,in:text) else { return nil }
        if row.count == 1 { return (MarkdownSpacing.removal(of:source.range,in:text), "") }
        var remaining = row
        remaining.remove(at:index)
        return (source.range, source.render(remaining))
    }

    static func weights(in text: NSString, row: [Item], values: [Double],
                        resizing: (index:Int, size:NSSize)? = nil) -> Edit? {
        guard row.count > 1, values.count == row.count, values.allSatisfy({ $0.isFinite && $0 > 0 }),
              let source = Row(row,in:text) else { return nil }
        var items = row
        if let (index,size) = resizing {
            guard row.indices.contains(index) else { return nil }
            let item = row[index]
            let raw = item.source.withLayout(width:size.width,height:size.height,alignment:item.source.layoutAlignment)
            items[index] = Item(range:item.range,source:NativeMediaSource(raw))
        }
        let value = source.render(items, weights:values)
        return value.utf8.elementsEqual(text.substring(with:source.range).utf8) ? nil : (source.range,value)
    }

    static func move(in text: NSString, from: [Item], index: Int, to: [Item], target: Int,
                     placement: Placement) -> Edit? {
        guard from.indices.contains(index), to.indices.contains(target),
              let source = Row(from,in:text), let destination = Row(to,in:text) else { return nil }
        let same = source.range == destination.range
        guard same || NSIntersectionRange(source.range,destination.range).length == 0 else { return nil }
        var remaining = from
        let image = remaining.remove(at:index)
        let before = source.range.location < destination.range.location
        // Joining two adjacent standalone figures consumes their separator,
        // never the whitespace before the pair or after the final picture.
        let separator: String? = {
            guard !same, remaining.isEmpty else { return nil }
            let (a,b) = before ? (source.range,destination.range) : (destination.range,source.range)
            let gap = NSRange(location:NSMaxRange(a),length:b.location-NSMaxRange(a))
            guard gap.length <= 4 else { return nil }
            let raw = text.substring(with:gap)
            return raw.count <= 2 && raw.allSatisfy(\.isNewline) ? raw : nil
        }()
        let value: String
        switch placement {
        case .left, .right:
            var slot = target + (placement == .right ? 1 : 0)
            if same {
                if index < slot { slot -= 1 }
                guard index != slot else { return nil }
                remaining.insert(image,at:slot)
                value = source.render(remaining)
            } else {
                guard let joined = destination.inserting([image],into:to,at:slot) else { return nil }
                value = joined
            }
        case .above, .below:
            guard !same || !remaining.isEmpty else { return nil }
            if separator != nil, before == (placement == .above) { return nil }
            let standalone = image.encoded(row:nil,weight:1)
            let other = same ? source.render(remaining) : text.substring(with:destination.range)
            let parts = placement == .above ? [standalone,other] : [other,standalone]
            value = parts.joined(separator:separator ?? destination.newline)
        }
        if same || separator != nil {
            let range = NSUnionRange(source.range,destination.range)
            return value.utf8.elementsEqual(text.substring(with:range).utf8) ? nil : (range,value)
        }

        let removed = remaining.isEmpty ? MarkdownSpacing.removal(of:source.range,in:text) : source.range
        let (first,last) = before ? (removed,destination.range) : (destination.range,removed)
        guard NSMaxRange(first) <= last.location else { return nil }
        let middle = text.substring(with:NSRange(location:NSMaxRange(first),length:last.location-NSMaxRange(first)))
        let rest = source.render(remaining)
        let replacement = before ? rest + middle + value : value + middle + rest
        let range = NSUnionRange(first,last)
        return replacement.utf8.elementsEqual(text.substring(with:range).utf8) ? nil : (range,replacement)
    }
}
