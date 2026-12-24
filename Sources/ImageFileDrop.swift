import AppKit
import UniformTypeIdentifiers

/// Finder provides a file URL and often a preview for each item. Dragging
/// only inspects URLs. Read and copy the originals once, on a valid drop.
@MainActor final class ImageFileDrop {
    private var guide: NSView?
    private(set) var active = false

    static func files(_ items: [NSPasteboardItem]) -> [URL]? {
        guard !items.isEmpty else { return nil }
        var result: [URL] = []
        for item in items {
            guard let value = item.string(forType:.fileURL), let url = URL(string:value), url.isFileURL,
                  url.pathExtension.lowercased() == "svg" || UTType(filenameExtension:url.pathExtension)?.conforms(to:.image) == true
            else { return nil }
            result.append(url)
        }
        return result
    }

    func begin(_ items: [NSPasteboardItem]) {
        end()
        active = Self.files(items) != nil
    }

    func update(in reader: NativeReaderView, at point: NSPoint) {
        guard active, let drop = reader.imageDrop(at:point, from:nil) else {
            guide?.isHidden = true
            return
        }
        if guide == nil {
            let line = NSView()
            line.wantsLayer = true
            line.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
            line.layer?.cornerRadius = 1.5
            reader.text.addSubview(line,positioned:.above,relativeTo:nil)
            guide = line
        }
        guide?.isHidden = false
        guide?.frame = drop.guide
    }

    func end() {
        guide?.removeFromSuperview()
        guide = nil
        active = false
    }
}

extension NativeReaderView {
    func dropImageFiles(_ urls: [URL], at drop: ImageDrop) -> Bool {
        guard editable, !composing, !urls.isEmpty else { return false }
        currentCaption?.finishEditing()
        guard let row = rowItems(for:drop.target), ensureDraft(), let draft, !draft.needsReview,
              draft.text == storage.string else { return false }
        var created: [URL] = []
        do {
            let images = try urls.map { file -> NativeMediaSource in
                let name = file.lastPathComponent.components(separatedBy:.newlines).joined(separator:" ")
                let path = try NotePaste.storeImageFile(Data(contentsOf:file),name:name,note:draft.url)
                created.append(draft.url.deletingLastPathComponent().appendingPathComponent(path))
                return NativeMediaSource(NotePaste.imageMarkdown(name,path))
            }
            let edit = ImageRowEdit.insert(in:source,row:row.items,target:row.index,
                                           placement:drop.placement,images:images)
            guard applyRowEdit(edit) else { throw Failure("图片位置已变化，请重新拖入。") }
            return true
        } catch {
            // Only roll back UUID-named copies made by this drag, never originals.
            for file in created { try? fm.removeItem(at:file) }
            model.error = error.localizedDescription
            return false
        }
    }
}
