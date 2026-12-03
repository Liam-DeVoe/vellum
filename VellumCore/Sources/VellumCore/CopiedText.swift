import AppKit
import UniformTypeIdentifiers

/// Copied text whose lines show images, on a pasteboard in every form another
/// app might take:
///
/// - the plain text, image lines included, for plain text fields
/// - RTFD and HTML with the images in place, for rich text editors
/// - each image as a file, for apps that take images as attachments. The files
///   have the names the text's image lines use.
/// - the text with its images' contents, which only `read(from:)` understands,
///   so a paste into another vellum document brings the images along
///
/// The image files go in pasteboard items of their own, after the one with the
/// text. An app that asks for text gets the first item, and one that asks for
/// files gets them all.
@MainActor
public enum CopiedText {
    /// Writes `text` to `pasteboard` in every form, replacing what's there.
    /// `image` gives the contents of the image file a name stands for, or nil.
    ///
    /// Returns false, having written nothing, if no line of `text` shows an
    /// image, so the caller copies it as ordinary text. Reads all of `text`.
    public static func write(
        _ text: String,
        image: (String) -> Data?,
        to pasteboard: NSPasteboard
    ) -> Bool {
        var images: [String: Data] = [:]
        var names: [String] = []
        for match in ImageLine.matches(in: text as NSString) where images[match.target] == nil {
            guard let data = image(match.target) else { continue }
            images[match.target] = data
            names.append(match.target)
        }
        guard !names.isEmpty else { return false }

        let provider = Provider(text: text, images: images)
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        if let payload = try? PropertyListSerialization.data(
            fromPropertyList: ["text": text, "images": images],
            format: .binary,
            options: 0
        ) {
            item.setData(payload, forType: type)
        }
        item.setDataProvider(provider, forTypes: [.rtfd, .html])

        pasteboard.clearContents()
        pasteboard.writeObjects([item] + fileItems(names.map { ($0, images[$0]!) }))
        providers.append(provider)
        return true
    }

    /// The text and images a `write` put on `pasteboard`, or nil if what's on it
    /// came from somewhere else.
    public static func read(from pasteboard: NSPasteboard) -> (text: String, images: [String: Data])? {
        guard let payload = pasteboard.data(forType: type),
            let fields = try? PropertyListSerialization.propertyList(from: payload, format: nil)
                as? [String: Any],
            let text = fields["text"] as? String,
            let images = fields["images"] as? [String: Data]
        else { return nil }
        return (text, images)
    }

    static let type = NSPasteboard.PasteboardType("tybug.vellum.text-with-images")

    // MARK: - Rich text

    /// `text` with an attachment in place of each image line.
    static func attributedString(_ text: String, images: [String: Data]) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for piece in pieces(of: text, images: images) {
            switch piece {
            case .text(let text): result.append(NSAttributedString(string: text))
            case .image(let match, let data, let terminator):
                let file = FileWrapper(regularFileWithContents: data)
                file.preferredFilename = match.target
                let attachment = NSTextAttachment(fileWrapper: file)
                if let width = match.width, let size = NSImage(data: data)?.size, size.width > 0 {
                    attachment.bounds = NSRect(
                        x: 0,
                        y: 0,
                        width: CGFloat(width),
                        height: (CGFloat(width) * size.height / size.width).rounded()
                    )
                }
                result.append(NSAttributedString(attachment: attachment))
                result.append(NSAttributedString(string: terminator))
            }
        }
        return result
    }

    /// `text` as HTML, with each image inline as a data URL.
    static func html(_ text: String, images: [String: Data]) -> String {
        // Editors that keep the style show runs of spaces as they are. The line
        // breaks are elements so they survive in editors that drop it.
        var html = #"<meta charset="utf-8"><div style="white-space: pre-wrap">"#
        for piece in pieces(of: text, images: images) {
            switch piece {
            case .text(let text): html += escaped(text)
            case .image(let match, let data, let terminator):
                let mime =
                    UTType(filenameExtension: (match.target as NSString).pathExtension)?
                    .preferredMIMEType ?? "image/png"
                html += #"<img src="data:\#(mime);base64,\#(data.base64EncodedString())""#
                html += #" alt="\#(escaped(match.alt))""#
                if let width = match.width { html += #" width="\#(width)""# }
                html += ">" + escaped(terminator)
            }
        }
        return html + "</div>"
    }

    private static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "\r\n", with: "<br>")
            .replacingOccurrences(of: "\r", with: "<br>")
            .replacingOccurrences(of: "\n", with: "<br>")
    }

    private enum Piece {
        case text(String)
        /// An image line, its image, and the line's terminator, if it has one.
        case image(ImageLine.Match, Data, terminator: String)
    }

    /// `text` in order, split at the image lines that `images` has an image for.
    private static func pieces(of text: String, images: [String: Data]) -> [Piece] {
        let text = text as NSString
        var pieces: [Piece] = []
        var offset = 0
        for match in ImageLine.matches(in: text) {
            guard let data = images[match.target] else { continue }
            if match.range.location > offset {
                let before = NSRange(location: offset, length: match.range.location - offset)
                pieces.append(.text(text.substring(with: before)))
            }
            var contentsEnd = 0
            text.getLineStart(nil, end: nil, contentsEnd: &contentsEnd, for: match.range)
            let terminator = NSRange(location: contentsEnd, length: match.range.end - contentsEnd)
            pieces.append(.image(match, data, terminator: text.substring(with: terminator)))
            offset = match.range.end
        }
        if offset < text.length { pieces.append(.text(text.substring(from: offset))) }
        return pieces
    }

    /// Makes the rich text only when an app asks for it, so a copy doesn't
    /// encode every image twice more.
    private final class Provider: NSObject, NSPasteboardItemDataProvider {
        let text: String
        let images: [String: Data]

        init(text: String, images: [String: Data]) {
            self.text = text
            self.images = images
        }

        func pasteboard(
            _ pasteboard: NSPasteboard?,
            item: NSPasteboardItem,
            provideDataForType type: NSPasteboard.PasteboardType
        ) {
            MainActor.assumeIsolated {
                switch type {
                case .html: item.setString(CopiedText.html(text, images: images), forType: type)
                case .rtfd:
                    let rich = CopiedText.attributedString(text, images: images)
                    let all = NSRange(location: 0, length: rich.length)
                    if let data = rich.rtfd(from: all, documentAttributes: [:]) {
                        item.setData(data, forType: type)
                    }
                default: break
                }
            }
        }

        func pasteboardFinishedWithDataProvider(_ pasteboard: NSPasteboard) {
            MainActor.assumeIsolated { CopiedText.providers.removeAll { $0 === self } }
        }
    }

    /// The providers of copies still on a pasteboard, which doesn't keep them
    /// alive itself.
    private static var providers: [Provider] = []

    // MARK: - Files

    /// The folder holding the last copy's image files.
    private static var folder: URL?

    /// Writes each image to a temporary file under its name, and returns an item
    /// per file. The files of the copy before are removed.
    private static func fileItems(_ images: [(name: String, data: Data)]) -> [NSPasteboardItem] {
        let files = FileManager.default
        if let folder { try? files.removeItem(at: folder) }
        let new = files.temporaryDirectory.appendingPathComponent("vellum-copy-" + UUID().uuidString)
        guard (try? files.createDirectory(at: new, withIntermediateDirectories: true)) != nil else {
            folder = nil
            return []
        }
        folder = new
        return images.compactMap { image in
            // A name is one path component, but it comes from the text.
            let url = new.appendingPathComponent((image.name as NSString).lastPathComponent)
            guard (try? image.data.write(to: url)) != nil else { return nil }
            let item = NSPasteboardItem()
            item.setString(url.absoluteString, forType: .fileURL)
            return item
        }
    }
}
