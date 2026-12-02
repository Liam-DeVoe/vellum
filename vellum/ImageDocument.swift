import Foundation

/// How a document with images is stored in its file.
///
/// The file is the text, then a block holding the images:
///
///     the text, which shows an image with a line like
///     ![](k3x9m2.png)
///     :::images
///     k3x9m2.png <the image file, base64>
///     :::
///
/// Each line of the block is an image's name, a space, and its contents. The
/// line break before `:::images` belongs to the block, not the text, so text
/// with and without a final line break both come back as they were. A document
/// with no images is just its text.
///
/// Keeping the images out of the text keeps megabytes of base64 out of the
/// editor, and so out of find, copy, and undo.
enum ImageDocument {
    private static let open = ":::images"
    private static let close = ":::"

    /// Splits a file's contents into the text and the images. A file whose end
    /// isn't a well-formed block is all text.
    static func parse(_ file: String) -> (text: String, images: [String: Data]) {
        let ns = file as NSString
        // Nearly every file fails here, without being searched.
        guard file.hasSuffix(close + "\n") || file.hasSuffix(close + "\r\n")
            || file.hasSuffix(close)
        else { return (file, [:]) }
        let marker = ns.range(of: "\n" + open, options: [.backwards, .literal])
        guard marker.location != NSNotFound else { return (file, [:]) }

        let raw = ns.substring(from: NSMaxRange(marker)).components(separatedBy: "\n")
        // A file whose line endings were converted to CRLF after it was saved.
        let isCRLF = raw.first == "\r"
        var lines = raw.map { $0.hasSuffix("\r") ? String($0.dropLast()) : $0 }
        // What follows `:::images` on its line, which must be nothing.
        guard lines.removeFirst().isEmpty else { return (file, [:]) }
        if lines.last == "" { lines.removeLast() }
        guard lines.popLast() == close else { return (file, [:]) }

        var images: [String: Data] = [:]
        for line in lines {
            let parts = line.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, isValidName(String(parts[0])),
                let data = Data(base64Encoded: String(parts[1])), !data.isEmpty
            else { return (file, [:]) }
            images[String(parts[0])] = data
        }
        let text = ns.substring(to: marker.location)
        return (isCRLF && text.hasSuffix("\r") ? String(text.dropLast()) : text, images)
    }

    /// The contents of a file holding `text` and `images`, in name order.
    static func serialize(text: String, images: [String: Data]) -> String {
        let images = images.filter { isValidName($0.key) && !$0.value.isEmpty }
        guard !images.isEmpty else { return text }
        var file = text + "\n" + open + "\n"
        for name in images.keys.sorted() {
            file += name + " " + images[name]!.base64EncodedString() + "\n"
        }
        return file + close + "\n"
    }

    /// A name no image in `taken` has: six random characters and the extension.
    static func newName(fileExtension: String, taken: some Collection<String>) -> String {
        let alphabet = Array("23456789abcdefghjkmnpqrstuvwxyz")
        while true {
            let id = String((0..<6).map { _ in alphabet.randomElement()! })
            let name = id + "." + fileExtension.lowercased()
            if !taken.contains(name) { return name }
        }
    }

    /// Names are what `ImageLine` can point at and one word in the block.
    private static func isValidName(_ name: String) -> Bool {
        !name.isEmpty
            && name.unicodeScalars.allSatisfy {
                $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "._-".unicodeScalars.contains($0))
            }
    }
}
