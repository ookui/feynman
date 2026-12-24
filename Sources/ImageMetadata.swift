import Foundation

/// A trailing Markdown comment keeps each picture independently portable.
/// The four fields are the row ID, relative width, title and description.
struct ImageMetadata: Equatable {
    var row: String? = nil
    var weight: Double = 1
    var title: String = ""
    var caption: String = ""

    // Display older two-field annotations without rewriting the source.
    var singleLine: String {
        let first = Self.singleLine(title), second = Self.singleLine(caption)
        if first.isEmpty { return second }
        if second.isEmpty || first == second { return first }
        return first + " · " + second
    }

    static func singleLine(_ value: String) -> String {
        value.split(whereSeparator: { $0.isNewline || $0 == "\t" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    func replacingCaption(_ value: String) -> ImageMetadata {
        ImageMetadata(row: row, weight: weight, caption: Self.singleLine(value))
    }

    private static let prefix = "<!--fy-img:"
    private static let field = #"[^\x00-\x1f\x7f-\x9f\u2028\u2029<>;|\-]*+"#
    private static let uuid = #"[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}"#
    static let pattern = prefix + #"(?:\#(uuid))?;[0-9]+(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?;\#(field);\#(field)-->"#

    // Keep Chinese text readable. Escape Markdown, comment and field
    // delimiters, including line breaks that could expose a new paragraph.
    private static func escape(_ value: String) -> String {
        var result = ""
        for scalar in value.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) || " .,:".unicodeScalars.contains(scalar) ||
                (!scalar.isASCII && !CharacterSet.newlines.contains(scalar) && !CharacterSet.controlCharacters.contains(scalar)) {
                result.unicodeScalars.append(scalar)
            } else {
                for byte in scalar.utf8 { result += String(format: "%%%02X", byte) }
            }
        }
        return result
    }

    var suffix: String {
        guard self != ImageMetadata() else { return "" }
        let width = weight.isFinite && weight > 0 ? weight : 1
        return Self.prefix + "\(row ?? "");\(width);\(Self.escape(title));\(Self.escape(caption))-->"
    }

    static func decode(_ suffix: String) -> ImageMetadata {
        let fields = suffix.unicodeScalars.dropFirst(prefix.count).dropLast(3)
            .split(separator: ";", omittingEmptySubsequences: false).map(String.init)
        guard fields.count == 4, let weight = Double(fields[1]), weight.isFinite, weight > 0,
              let title = fields[2].removingPercentEncoding, let caption = fields[3].removingPercentEncoding
        else { return ImageMetadata() }
        return ImageMetadata(row: fields[0].isEmpty ? nil : fields[0], weight: weight, title: title, caption: caption)
    }
}
