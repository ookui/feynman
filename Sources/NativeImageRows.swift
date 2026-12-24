import AppKit

/// Half of each gutter belongs to the image on either side. This makes the
/// empty space draggable without inserting any extra text or floating views.
struct ImageColumn: Equatable {
    let left: CGFloat
    let right: CGFloat
    let pictureHeight: CGFloat
    static let gap: CGFloat = 14
    static let minimum: CGFloat = 86

    /// Keep the weight of this physical line constant when other columns wrap.
    /// A corner on the outside of a row shares space with its inside neighbor.
    struct Resize {
        let other: Int
        private let index: Int
        private let widths: [CGFloat]
        private let base: [Double]
        private let scale: Double

        @MainActor init?(_ images: [NativeMediaView], index: Int, left: Bool) {
            let line = images.indices.filter { images[$0].frame.minY == images[index].frame.minY }
            guard line.count > 1 else { return nil }
            self.index = index
            let preferred = index + (left ? -1 : 1)
            other = line.contains(preferred) ? preferred : index + (left ? 1 : -1)
            guard line.contains(other) else { return nil }
            let widths = images.map { $0.columnWidth }
            var weights = images.map { $0.source.metadata.weight }
            let scale = line.reduce(0.0) { $0 + weights[$1] } / Double(line.reduce(CGFloat.zero) { $0 + widths[$1] })
            guard scale.isFinite && scale > 0 else { return nil }
            for i in line { weights[i] = Double(widths[i]) * scale }
            self.widths = widths
            self.scale = scale
            base = weights
        }

        func width(changingBy delta:CGFloat) -> CGFloat {
            min(widths[index]+widths[other]-minimum, max(minimum,widths[index]+delta))
        }
        func weights(for width:CGFloat) -> [Double] {
            var result = base
            result[index] = Double(width) * scale
            result[other] = Double(widths[other]+widths[index]-width) * scale
            return result
        }
    }

    static func widths(_ weights: [Double], available: CGFloat) -> [CGFloat] {
        // Pin small columns at the minimum, then share the remaining width
        // proportionally. Never rewrite the saved ratios on window resize.
        var space = available - gap * CGFloat(weights.count - 1)
        var result = Array(repeating: CGFloat.zero, count: weights.count)
        var active = Array(weights.indices)
        while !active.isEmpty {
            let largest = active.map { weights[$0] }.max()!
            let total = active.reduce(0.0) { $0 + weights[$1] / largest }
            for i in active { result[i] = space * CGFloat((weights[i] / largest) / total) }
            let small = active.filter { result[$0] < minimum }
            if small.isEmpty || small.count == active.count { break }
            for i in small { result[i] = minimum; space -= minimum }
            active.removeAll { small.contains($0) }
        }
        return result
    }
}

extension NativeReaderView {
    func groupImageRows() {
        func rowID(_ i: Int) -> String? {
            guard let media = blocks[i].view as? NativeMediaView, !media.source.isVideo else { return nil }
            return media.source.metadata.row
        }
        var i = 0
        while i < blocks.count {
            guard let id = rowID(i) else { i += 1; continue }
            var end = i + 1
            while end < blocks.count, rowID(end) == id {
                let last = NSMaxRange(blocks[end-1].range)
                let gap = NSRange(location:last, length:blocks[end].range.location-last)
                guard (1...2).contains(gap.length), ["\n","\r\n","\r"].contains(source.substring(with:gap)) else { break }
                end += 1
            }
            if end > i + 1 {
                for j in i..<end { blocks[j].imageRow = i..<end }
            }
            i = end
        }
    }

    func ownsReferenceBar(_ block: NativeNoteBlock) -> Bool {
        guard let media = imageReferenceBar?.media else { return false }
        guard let row = block.imageRow else { return block.view === media }
        return blocks[row.lowerBound] === block && blocks[row].contains { $0.view === media }
    }

    func measureImageRow(_ row: Range<Int>, width: CGFloat) -> CGFloat {
        let gap = ImageColumn.gap
        let preview = resizingImage.flatMap { $0.leader === blocks[row.lowerBound] ? $0.weights : nil }
        let count = max(1, Int((width + gap) / (110 + gap)))
        var top: CGFloat = 0
        for start in stride(from:row.lowerBound, to:row.upperBound, by:count) {
            let line = start..<min(start+count,row.upperBound)
            let media = blocks[line].map { $0.view as! NativeMediaView }
            let weights: [Double]
            if let preview, preview.count == row.count {
                weights = line.map { preview[$0-row.lowerBound] }
            } else { weights = media.map { $0.source.metadata.weight } }
            let widths = ImageColumn.widths(weights,available:width)
            var x: CGFloat = 0
            var height: CGFloat = 0
            var columns: [NSRect] = []
            for (i, image) in media.enumerated() {
                let w = (x + widths[i]).rounded() - x.rounded()
                columns.append(NSRect(x:x.rounded(), y:top, width:w, height:0))
                height = max(height, image.columnPictureHeight(for:w,solo:media.count == 1))
                x += widths[i] + gap
            }
            var bottom = top
            for (i, image) in media.enumerated() {
                let block = blocks[start+i]
                image.sourceRange = block.range
                let insets = ImageColumn(left:i == 0 ? 0 : gap/2, right:i == media.count-1 ? 0 : gap/2, pictureHeight:height)
                image.column = insets
                var frame = columns[i]
                frame.size.height = height + image.imageCaption.height
                frame.origin.x -= insets.left
                frame.size.width += insets.left + insets.right
                block.columnFrame = frame
                if start+i != row.lowerBound {
                    block.height = 0
                    block.referenceHeight = 0
                }
                bottom = max(bottom,frame.maxY)
            }
            top = bottom + gap
        }
        return top - gap
    }

    func rowItems(for image: NativeMediaView) -> (items: [ImageRowEdit.Item], index: Int)? {
        guard image.isEditable, image.path == path, image.superview === text, !image.source.isVideo,
              let index = blocks.firstIndex(where: { $0.view === image }) else { return nil }
        let range = blocks[index].imageRow ?? index..<(index+1)
        let items = blocks[range].map { ImageRowEdit.Item(range:$0.range, source:($0.view as! NativeMediaView).source) }
        return (items,index - range.lowerBound)
    }

    @discardableResult func applyRowEdit(_ edit: ImageRowEdit.Edit?) -> Bool {
        guard let edit, editable, !applying, !changingBlock, !composing, ensureDraft(), let draft,
              !draft.needsReview, draft.text == storage.string else { return false }
        changingBlock = true
        defer { changingBlock = false }
        dismissImageReference()
        setActiveLine(nil)
        replace(edit.range, with:edit.value)
        window?.makeFirstResponder(text)
        let updated = NSRange(location:edit.range.location,length:edit.value.utf16.count)
        return NSMaxRange(updated) <= storage.length && source.substring(with:updated) == edit.value
    }

    func moveImage(_ image: NativeMediaView, to other: NativeMediaView, placement: ImageRowEdit.Placement) {
        guard let from = rowItems(for:image), let to = rowItems(for:other) else { return }
        applyRowEdit(ImageRowEdit.move(in:source,from:from.items,index:from.index,to:to.items,
                                       target:to.index,placement:placement))
    }
    func removeImageColumn(_ image: NativeMediaView) {
        guard let row = rowItems(for:image) else { return }
        applyRowEdit(ImageRowEdit.remove(in:source,row:row.items,index:row.index))
    }
    func equalizeImageColumns(_ image: NativeMediaView) {
        guard let row = rowItems(for:image) else { return }
        applyRowEdit(ImageRowEdit.weights(in:source,row:row.items,values:Array(repeating:1,count:row.items.count)))
    }
}
