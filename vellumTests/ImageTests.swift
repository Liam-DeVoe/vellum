import AppKit
import Testing

@testable import VellumCore

/// Images in text: the line syntax, reading them off a pasteboard, and the view
/// that shows one.
@MainActor
struct ImageTests {

    private func pasteboard(_ configure: (NSPasteboard) -> Void) -> NSPasteboard {
        // Tests run in parallel, so each needs its own board.
        let pb = NSPasteboard(name: NSPasteboard.Name("vellum.test.\(UUID().uuidString)"))
        pb.clearContents()
        configure(pb)
        return pb
    }

    /// A solid image `width` by `height` points.
    private func image(width: CGFloat, height: CGFloat) -> NSImage {
        NSImage(size: NSSize(width: width, height: height), flipped: false) { rect in
            NSColor.red.setFill()
            rect.fill()
            return true
        }
    }

    private func png(width: CGFloat = 4, height: CGFloat = 4) throws -> Data {
        let tiff = try #require(image(width: width, height: height).tiffRepresentation)
        return try #require(
            NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
        )
    }

    // MARK: - Lines

    @Test func anImageIsALineHoldingOnlyTheImageSyntax() {
        let text = "title\n![](a.png)\n  ![alt text](b.jpg)\t\nlast" as NSString
        let matches = ImageLine.matches(in: text)
        #expect(matches.map(\.target) == ["a.png", "b.jpg"])
        #expect(matches.map(\.alt) == ["", "alt text"])
        #expect(matches.map(\.range) == [NSRange(location: 6, length: 11), NSRange(location: 17, length: 22)])
    }

    @Test func imageSyntaxInsideALineIsText() {
        let text = "see ![](a.png)\n![](a.png) here\n[](a.png)\n![](a b.png)" as NSString
        #expect(ImageLine.matches(in: text).isEmpty)
    }

    @Test func anImageOnTheLastLineNeedsNoLineBreak() {
        let text = "a\n![](a.png)" as NSString
        #expect(ImageLine.matches(in: text).map(\.range) == [NSRange(location: 2, length: 10)])
    }

    @Test func theAltTextCanEndWithAWidth() {
        let text = "![|300](a.png)\n![alt|25](b.png)\n![a|b](c.png)\n![|0](d.png)" as NSString
        let matches = ImageLine.matches(in: text)
        #expect(matches.map(\.target) == ["a.png", "b.png", "c.png", "d.png"])
        #expect(matches.map(\.width) == [300, 25, nil, nil])
        #expect(matches.map(\.alt) == ["", "alt", "a|b", ""])
        #expect(ImageLine.text(target: "a.png", alt: "alt", width: 300) == "![alt|300](a.png)")
    }

    @Test func settingAWidthEditsOnlyTheWidth() throws {
        func setting(_ width: Int?, in line: String) -> String? {
            guard let edit = ImageLine.edit(settingWidth: width, in: line as NSString) else {
                return nil
            }
            return (line as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
        }
        #expect(setting(300, in: "  ![alt](a.png)\n") == "  ![alt|300](a.png)\n")
        #expect(setting(120, in: "![|300](a.png)") == "![|120](a.png)")
        #expect(setting(nil, in: "![alt|300](a.png)") == "![alt](a.png)")
        // Nothing to change, and not an image line.
        #expect(setting(300, in: "![|300](a.png)") == nil)
        #expect(setting(300, in: "see ![](a.png)") == nil)
    }

    @Test func insertionPutsImagesOnTheirOwnLines() {
        let text = "ab\n\ncd" as NSString
        let atLineStart = ImageLine.insertion(
            of: ["x.png"],
            replacing: NSRange(location: 3, length: 0),
            in: text
        )
        #expect(atLineStart == "![](x.png)\n")
        let midLine = ImageLine.insertion(
            of: ["x.png", "y.png"],
            replacing: NSRange(location: 1, length: 0),
            in: text
        )
        #expect(midLine == "\n![](x.png)\n![](y.png)\n")
        #expect(ImageLine.insertion(of: ["x.png"], replacing: NSRange(location: 0, length: 0), in: "") == "![](x.png)\n")
    }

    // MARK: - Pasteboard

    @Test func imageDataOnThePasteboardIsAnImage() throws {
        let data = try png()
        let pb = pasteboard { $0.setData(data, forType: .png) }
        #expect(PasteboardImage.images(from: pb) == [.init(data: data, fileExtension: "png")])
    }

    @Test func tiffDataIsConvertedToPNG() throws {
        let tiff = try #require(image(width: 4, height: 4).tiffRepresentation)
        let pb = pasteboard { $0.setData(tiff, forType: .tiff) }
        let images = PasteboardImage.images(from: pb)
        #expect(images.map(\.fileExtension) == ["png"])
        #expect(images.first.flatMap { NSImage(data: $0.data) } != nil)
    }

    @Test func textWithAPictureOfItIsText() throws {
        let data = try png()
        let pb = pasteboard {
            $0.declareTypes([.string, .png], owner: nil)
            $0.setString("some cells", forType: .string)
            $0.setData(data, forType: .png)
        }
        #expect(PasteboardImage.images(from: pb).isEmpty)
    }

    @Test func anImageWithItsAddressIsAnImage() throws {
        let data = try png()
        let pb = pasteboard {
            $0.declareTypes([.string, .png], owner: nil)
            $0.setString("https://example.com/cat.png", forType: .string)
            $0.setData(data, forType: .png)
        }
        #expect(PasteboardImage.images(from: pb).count == 1)
    }

    @Test func plainTextIsNotAnImage() {
        let pb = pasteboard { $0.setString("hello", forType: .string) }
        #expect(PasteboardImage.images(from: pb).isEmpty)
    }

    @Test func imageFilesAreReadAsTheyAre() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vellum-image-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let data = try png()
        let picture = dir.appendingPathComponent("Cat.PNG")
        let notes = dir.appendingPathComponent("notes.txt")
        try data.write(to: picture)
        try Data("hi".utf8).write(to: notes)

        let onlyImages = pasteboard { $0.writeObjects([picture as NSURL]) }
        #expect(
            PasteboardImage.images(from: onlyImages) == [.init(data: data, fileExtension: "png")]
        )
        let mixed = pasteboard { $0.writeObjects([picture as NSURL, notes as NSURL]) }
        #expect(PasteboardImage.images(from: mixed).isEmpty)
    }

    // MARK: - View

    @Test func imagesShrinkToFitButNeverGrow() {
        let small = NSSize(width: 100, height: 50)
        #expect(ImageEmbedView.displaySize(of: small, maxWidth: 400, maxHeight: 400) == small)
        #expect(
            ImageEmbedView.displaySize(of: small, maxWidth: 50, maxHeight: 400)
                == NSSize(width: 50, height: 25)
        )
        #expect(
            ImageEmbedView.displaySize(of: small, maxWidth: 400, maxHeight: 10)
                == NSSize(width: 20, height: 10)
        )
    }

    @Test func anImageWithAWidthIsDrawnThatWideUpToTheTextWidth() {
        let view = ImageEmbedView()
        view.image = image(width: 100, height: 50)
        view.maxImageHeight = 60
        let padding = 2 * ImageEmbedView.verticalPadding
        // Wider than the image itself, and taller than `maxImageHeight`.
        view.width = 300
        #expect(view.extraRows(width: 500, rowHeight: 10) == Int(ceil((150 + padding) / 10)) - 1)
        #expect(view.extraRows(width: 200, rowHeight: 10) == Int(ceil((100 + padding) / 10)) - 1)
        view.width = nil
        #expect(view.extraRows(width: 500, rowHeight: 10) == Int(ceil((50 + padding) / 10)) - 1)
    }

    @Test func extraRowsCoverTheImageAndItsPadding() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vellum-image-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("a.png")
        try png(width: 200, height: 100).write(to: url)

        let view = ImageEmbedView()
        #expect(view.extraRows(width: 500, rowHeight: 20) == 0)
        view.fileURL = url
        let size = try #require(view.image?.size)
        let padding = 2 * ImageEmbedView.verticalPadding
        #expect(
            view.extraRows(width: 500, rowHeight: 20) == Int(ceil((size.height + padding) / 20)) - 1
        )
        // Half the width halves the height.
        view.leftInset = 10
        view.rightInset = 10
        #expect(
            view.extraRows(width: size.width / 2 + 20, rowHeight: 20)
                == Int(ceil((size.height / 2 + padding) / 20)) - 1
        )
        view.fileURL = dir.appendingPathComponent("gone.png")
        #expect(view.image == nil)
    }
}
