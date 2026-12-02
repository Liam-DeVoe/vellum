import AppKit
import UniformTypeIdentifiers

/// The images a paste or drop carries, as file contents ready to be saved.
public enum PasteboardImage {
    public struct File: Equatable {
        public var data: Data
        /// Lowercase, without the dot.
        public var fileExtension: String

        public init(data: Data, fileExtension: String) {
            self.data = data
            self.fileExtension = fileExtension
        }
    }

    /// The images on `pasteboard`, or none if it should be handled as text.
    ///
    /// Image files (copied or dragged from Finder) come back as they are, but
    /// only if every file is an image, so a mixed drop still inserts paths.
    /// Otherwise it's the image data itself, as from a screenshot or a browser's
    /// Copy Image.
    ///
    /// Image data next to text is ignored unless the text is just a URL. Apps
    /// that copy text often add a picture of it, which the user doesn't want
    /// instead of the text. Browsers add the image's address, which they don't
    /// want instead of the image.
    public static func images(from pasteboard: NSPasteboard) -> [File] {
        let urls =
            pasteboard.readObjects(
                forClasses: [NSURL.self],
                options: [.urlReadingFileURLsOnly: true]
            ) as? [URL] ?? []
        if !urls.isEmpty {
            let files = urls.compactMap(file(at:))
            return files.count == urls.count ? files : []
        }
        if let text = pasteboard.string(forType: .string), !isLoneURL(text) { return [] }
        for (type, fileExtension) in passthroughTypes {
            if let data = pasteboard.data(forType: type), NSImage(data: data) != nil {
                return [File(data: data, fileExtension: fileExtension)]
            }
        }
        if let tiff = pasteboard.data(forType: .tiff), let png = pngData(fromTIFF: tiff) {
            return [File(data: png, fileExtension: "png")]
        }
        return []
    }

    // MARK: - Promised files

    /// Whether a drag promises image files it hasn't written yet, as a drag of
    /// the floating screenshot thumbnail or out of Photos does.
    public static func promisesImages(_ pasteboard: NSPasteboard) -> Bool {
        !imagePromises(on: pasteboard).isEmpty
    }

    /// Has the promised image files written, reads them, and calls `completion`
    /// on the main queue with those AppKit can show. The files go to a temporary
    /// folder that's removed afterwards.
    public static func receivePromisedImages(
        from pasteboard: NSPasteboard,
        completion: @escaping ([File]) -> Void
    ) {
        let receivers = imagePromises(on: pasteboard)
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("vellum-drop-" + UUID().uuidString)
        guard !receivers.isEmpty,
            (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true))
                != nil
        else {
            completion([])
            return
        }
        let group = DispatchGroup()
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        var urls: [URL] = []
        for receiver in receivers {
            for _ in receiver.fileTypes { group.enter() }
            // Called once per promised file, on `queue`, which runs one at a time.
            receiver.receivePromisedFiles(atDestination: folder, options: [:], operationQueue: queue) {
                url,
                error in
                if error == nil { urls.append(url) }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            let files = urls.compactMap(file(at:))
            try? FileManager.default.removeItem(at: folder)
            completion(files)
        }
    }

    /// The promises on `pasteboard` whose files are all images.
    private static func imagePromises(on pasteboard: NSPasteboard) -> [NSFilePromiseReceiver] {
        let receivers =
            pasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self], options: nil)
            as? [NSFilePromiseReceiver] ?? []
        return receivers.filter { receiver in
            !receiver.fileTypes.isEmpty
                && receiver.fileTypes.allSatisfy { UTType($0)?.conforms(to: .image) == true }
        }
    }

    /// Formats saved exactly as they arrive. Anything else is converted to PNG.
    private static let passthroughTypes: [(NSPasteboard.PasteboardType, String)] = [
        (.png, "png"),
        (NSPasteboard.PasteboardType(UTType.jpeg.identifier), "jpg"),
        (NSPasteboard.PasteboardType(UTType.gif.identifier), "gif"),
    ]

    /// The image file at `url`, or nil if it isn't one AppKit can show.
    private static func file(at url: URL) -> File? {
        let fileExtension = url.pathExtension.lowercased()
        guard let type = UTType(filenameExtension: fileExtension), type.conforms(to: .image),
            NSImage.imageTypes.contains(type.identifier),
            let data = try? Data(contentsOf: url)
        else { return nil }
        return File(data: data, fileExtension: fileExtension)
    }

    private static func isLoneURL(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.contains(where: \.isWhitespace), let url = URL(string: trimmed) else {
            return false
        }
        return url.scheme != nil
    }

    /// Keeps the image's size in points, so a Retina screenshot isn't shown at
    /// twice its size.
    private static func pngData(fromTIFF tiff: Data) -> Data? {
        NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
    }
}
