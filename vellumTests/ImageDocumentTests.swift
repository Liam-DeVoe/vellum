import AppKit
import Testing

@testable import VellumCore
@testable import vellum

/// Images stored inside a document's file, and shown as the text is edited.
@MainActor
struct ImageDocumentTests {

    private func png(width: CGFloat = 40, height: CGFloat = 40) throws -> Data {
        let image = NSImage(size: NSSize(width: width, height: height), flipped: false) { rect in
            NSColor.red.setFill()
            rect.fill()
            return true
        }
        let tiff = try #require(image.tiffRepresentation)
        return try #require(
            NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
        )
    }

    private func editor(of controller: EditorWindowController) -> EditorView {
        guard let pane = controller.window?.contentView as? EditorPane else {
            fatalError("window controller has no editor pane")
        }
        return pane.editor
    }

    private func pasteboard(_ configure: (NSPasteboard) -> Void) -> NSPasteboard {
        let pb = NSPasteboard(name: NSPasteboard.Name("vellum.test.\(UUID().uuidString)"))
        pb.clearContents()
        configure(pb)
        return pb
    }

    // MARK: - File format

    @Test func aDocumentWithoutImagesIsJustItsText() {
        #expect(ImageDocument.serialize(text: "abc\n", images: [:]) == "abc\n")
        let parsed = ImageDocument.parse("abc\n")
        #expect(parsed.text == "abc\n")
        #expect(parsed.images.isEmpty)
    }

    @Test func imagesGoInABlockAfterTheText() {
        let images = ["b.png": Data([1, 2, 3]), "a.jpg": Data([4])]
        let file = ImageDocument.serialize(text: "one\n![](a.jpg)", images: images)
        #expect(file == "one\n![](a.jpg)\n:::images\na.jpg BA==\nb.png AQID\n:::\n")
    }

    @Test(arguments: ["", "abc", "abc\n", "abc\n\n", "a\r\nb\r\n", "ends with a fence\n:::\n"])
    func textComesBackExactly(text: String) {
        let images = ["a.png": Data([1, 2, 3])]
        let parsed = ImageDocument.parse(ImageDocument.serialize(text: text, images: images))
        #expect(parsed.text == text)
        #expect(parsed.images == images)
    }

    @Test func aFileConvertedToCRLFStillOpens() {
        let file = "one\r\ntwo\r\n:::images\r\na.png AQID\r\n:::\r\n"
        let parsed = ImageDocument.parse(file)
        #expect(parsed.text == "one\r\ntwo")
        #expect(parsed.images == ["a.png": Data([1, 2, 3])])
    }

    @Test(arguments: [
        "text\n:::\n",
        "text\n:::images\nnot base64 !!\n:::\n",
        "text\n:::images\na.png AQID\n",
        "text\n:::images extra\na.png AQID\n:::\n",
        "text\n:::images\nbad/name.png AQID\n:::\n",
        ":::images\na.png AQID\n:::\n",
    ])
    func anythingButAWellFormedBlockIsText(file: String) {
        let parsed = ImageDocument.parse(file)
        #expect(parsed.text == file)
        #expect(parsed.images.isEmpty)
    }

    @Test func newNamesAvoidTheOnesTaken() {
        let name = ImageDocument.newName(fileExtension: "PNG", taken: ["abc234.png"])
        #expect(name.hasSuffix(".png"))
        #expect(name.count == 10)
        #expect(name != "abc234.png")
    }

    // MARK: - Following edits

    /// An editor over `text`, showing images for the names in `known`.
    private func tracked(_ text: String, known: Set<String> = ["a.png", "b.png"]) throws
        -> (LayoutFixture.Context, ImageLines)
    {
        let context = LayoutFixture.editorInWindow(text: text)
        let image = try #require(NSImage(data: try png()))
        let lines = ImageLines(editor: context.editor) { known.contains($0) ? image : nil }
        lines.rescan()
        return (context, lines)
    }

    @Test func scanningFindsTheImageLinesTheHostHasImagesFor() throws {
        let (context, lines) = try tracked("one\n![](a.png)\n![](nope.png)\ntwo\n![](b.png)")
        #expect(lines.names == ["a.png", "b.png"])
        #expect(context.editor.embeds.map(\.range) == [
            NSRange(location: 4, length: 11), NSRange(location: 33, length: 10),
        ])
        #expect(context.editor.embeds.allSatisfy { $0.extraRows > 0 })
    }

    @Test func typingElsewhereKeepsTheImagesAndTheirViews() throws {
        let (context, lines) = try tracked("one\n![](a.png)\ntwo")
        let view = context.editor.embeds[0].view
        context.editor.replaceCharacters(in: NSRange(location: 0, length: 0), with: "zero\n")
        context.editor.replaceCharacters(in: NSRange(location: 23, length: 0), with: "!")
        #expect(lines.names == ["a.png"])
        #expect(context.editor.embeds.map(\.range) == [NSRange(location: 9, length: 11)])
        #expect(context.editor.embeds[0].view === view)
    }

    @Test func anEditCanMakeOrBreakAnImageLine() throws {
        let (context, lines) = try tracked("one\nx![](a.png)\ntwo")
        #expect(lines.names.isEmpty)
        context.editor.replaceCharacters(in: NSRange(location: 4, length: 1), with: "")
        #expect(lines.names == ["a.png"])
        #expect(context.editor.embeds.map(\.range) == [NSRange(location: 4, length: 11)])

        // Joining the line before onto it.
        context.editor.replaceCharacters(in: NSRange(location: 3, length: 1), with: "")
        #expect(lines.names.isEmpty)
        #expect(context.editor.embeds.isEmpty)
        #expect(context.editor.visualRowCount == 2)
    }

    @Test func insertingPutsImagesOnTheirOwnLinesAndUndoTakesThemBack() throws {
        let (context, lines) = try tracked("one two")
        lines.insert(["a.png", "b.png"], replacing: NSRange(location: 3, length: 0))
        #expect(context.editor.text == "one\n![](a.png)\n![](b.png)\n two")
        #expect(lines.names == ["a.png", "b.png"])

        context.editor.undo(nil)
        #expect(context.editor.text == "one two")
        #expect(lines.names.isEmpty)
        #expect(context.editor.embeds.isEmpty)

        context.editor.redo(nil)
        #expect(lines.names == ["a.png", "b.png"])
    }

    @Test func pastedTextCanCarrySeveralImageLines() throws {
        let (context, lines) = try tracked("start\nend")
        context.editor.replaceCharacters(
            in: NSRange(location: 6, length: 0),
            with: "![](b.png)\ntext\n![](a.png)\n"
        )
        #expect(lines.names == ["b.png", "a.png"])
    }

    // MARK: - Drops

    @Test func droppedImagesGoBetweenLines() throws {
        let (context, lines) = try tracked("one\ntwo")
        let editor = context.editor
        // In the middle of a line: after that line.
        editor.dropImageLines(["a.png"], at: 1)
        #expect(editor.text == "one\n![](a.png)\ntwo")
        // At the start of a line: before it.
        editor.dropImageLines(["b.png"], at: 0)
        #expect(editor.text == "![](b.png)\none\n![](a.png)\ntwo")
        #expect(lines.names == ["b.png", "a.png"])
    }

    @Test func aDropAfterTheLastLineStartsANewOne() throws {
        let (context, lines) = try tracked("one")
        context.editor.dropImageLines(["a.png"], at: 3)
        #expect(context.editor.text == "one\n![](a.png)\n")
        #expect(lines.names == ["a.png"])
    }

    @Test func draggingAnImageWithinItsEditorMovesItsLine() throws {
        let (context, lines) = try tracked("one\n![](a.png)\ntwo\nthree")
        let editor = context.editor
        let view = try #require(editor.embeds.first?.view as? ImageEmbedView)
        let drag = pasteboard { $0.setString(view.dragID, forType: ImageEmbedView.dragType) }

        // Onto "three": after that line, which is the last.
        #expect(lines.moveImage(from: drag, to: 21))
        #expect(editor.text == "one\ntwo\nthree\n![](a.png)\n")
        #expect(lines.names == ["a.png"])
        #expect(editor.embeds.count == 1)

        // Back to the top.
        let again = try #require(editor.embeds.first?.view as? ImageEmbedView)
        let back = pasteboard { $0.setString(again.dragID, forType: ImageEmbedView.dragType) }
        #expect(lines.moveImage(from: back, to: 0))
        #expect(editor.text == "![](a.png)\none\ntwo\nthree\n")
    }

    @Test func droppingAnImageWhereItAlreadyIsChangesNothing() throws {
        let text = "one\n![](a.png)\ntwo"
        let (context, lines) = try tracked(text)
        let view = try #require(context.editor.embeds.first?.view as? ImageEmbedView)
        let drag = pasteboard { $0.setString(view.dragID, forType: ImageEmbedView.dragType) }
        // The start of "two" is right after the image, and "one" right before it.
        #expect(lines.moveImage(from: drag, to: 15))
        #expect(lines.moveImage(from: drag, to: 2))
        #expect(context.editor.text == text)

        let other = pasteboard { $0.setString("someone else", forType: ImageEmbedView.dragType) }
        #expect(!lines.moveImage(from: other, to: 0))
    }

    @Test func movingAnImageKeepsItsWidth() throws {
        let (context, lines) = try tracked("one\n![|90](a.png)\ntwo")
        let view = try #require(context.editor.embeds.first?.view as? ImageEmbedView)
        let drag = pasteboard { $0.setString(view.dragID, forType: ImageEmbedView.dragType) }
        #expect(lines.moveImage(from: drag, to: 0))
        #expect(context.editor.text == "![|90](a.png)\none\ntwo")
        #expect((context.editor.embeds.first?.view as? ImageEmbedView)?.width == 90)
    }

    @Test func selectAllFromASelectedImageSelectsTheTextNotTheImage() throws {
        let (context, lines) = try tracked("one\n![](a.png)\n![](b.png)\ntwo")
        let view = try #require(context.editor.embeds.first?.view as? ImageEmbedView)
        view.select()
        // As the menu sends them: to the first responder, then up the chain.
        func send(_ action: Selector) {
            _ = context.window.firstResponder?.tryToPerform(action, with: nil)
        }
        send(#selector(NSResponder.selectAll(_:)))
        #expect(context.window.firstResponder === context.editor)
        send(#selector(NSText.cut(_:)))
        #expect(context.editor.text == "")
        #expect(lines.names.isEmpty)
    }

    // MARK: - Resizing

    /// Drags the selected image's bottom right handle by `dx`. The test image
    /// is 40 points square.
    private func dragHandle(of view: ImageEmbedView, shownAt width: CGFloat = 40, by dx: CGFloat) {
        let corner = NSPoint(x: view.leftInset + width, y: (view.bounds.height + width) / 2)
        #expect(view.beginResize(at: corner))
        view.continueResize(to: NSPoint(x: corner.x + dx / 2, y: corner.y))
        view.continueResize(to: NSPoint(x: corner.x + dx, y: corner.y))
        view.endResize()
    }

    @Test func aLinesWidthIsTheWidthItsImageIsShownAt() throws {
        let (context, lines) = try tracked("![](a.png)\n![|160](a.png)\n")
        let views = context.editor.embeds.compactMap { $0.view as? ImageEmbedView }
        #expect(lines.names == ["a.png", "a.png"])
        #expect(views.map(\.width) == [nil, 160])
        #expect(context.editor.embeds[1].extraRows > context.editor.embeds[0].extraRows)
    }

    @Test func draggingAHandleResizesTheImageAsOneUndoStep() throws {
        let (context, lines) = try tracked("one\n![](a.png)\ntwo")
        let editor = context.editor
        let view = try #require(editor.embeds.first?.view as? ImageEmbedView)
        let rowsBefore = editor.embeds[0].extraRows
        // The handles are only there while the image is selected.
        #expect(!view.beginResize(at: NSPoint(x: view.leftInset + 40, y: view.bounds.midY + 20)))
        view.select()

        dragHandle(of: view, by: 80)
        #expect(editor.text == "one\n![|120](a.png)\ntwo")
        #expect(lines.names == ["a.png"])
        #expect(editor.embeds.first?.view === view)
        #expect(view.width == 120)
        #expect(editor.embeds[0].extraRows > rowsBefore)
        #expect(context.window.firstResponder === view)
        #expect(editor.undoManager?.undoActionName == "Resize Image")

        editor.undo(nil)
        #expect(editor.text == "one\n![](a.png)\ntwo")
        #expect(view.width == nil)
        #expect(editor.embeds[0].extraRows == rowsBefore)

        editor.redo(nil)
        #expect(editor.text == "one\n![|120](a.png)\ntwo")
        #expect(view.width == 120)
    }

    @Test func imagesZoomWithTheText() throws {
        let (context, lines) = try tracked("![](a.png)\n![|120](a.png)\n")
        let editor = context.editor
        let views = editor.embeds.compactMap { $0.view as? ImageEmbedView }
        let baseline = editor.font.pointSize

        editor.makeTextBigger(nil)
        editor.makeTextBigger(nil)
        let scale = (baseline + 4) / baseline
        #expect(editor.fontScale == scale)
        #expect(views.map(\.scale) == [scale, scale])
        // The line's width is still the unzoomed one.
        #expect(views.map(\.width) == [nil, 120])
        #expect(editor.text == "![](a.png)\n![|120](a.png)\n")
        let padding = 2 * ImageEmbedView.verticalPadding
        // a.png is square, so the second image is 120 * scale tall.
        #expect(
            editor.embeds[1].extraRows
                == Int(ceil(((120 * scale).rounded() + padding) / editor.rowHeight)) - 1
        )

        // A resize while zoomed records the unzoomed width.
        views[1].select()
        let shown = (120 * scale).rounded()
        dragHandle(of: views[1], shownAt: shown, by: -40)
        let width = ((shown - 40) / scale).rounded()
        #expect(views[1].width == width)
        #expect(editor.text == "![](a.png)\n![|\(Int(width))](a.png)\n")

        editor.resetFontSize(nil)
        #expect(views.map(\.scale) == [1, 1])
        #expect(lines.names == ["a.png", "a.png"])
    }

    @Test func aResizeStopsAtTheTextWidthAndAMinimum() throws {
        let (context, lines) = try tracked("![](a.png)\n")
        let editor = context.editor
        let view = try #require(editor.embeds.first?.view as? ImageEmbedView)
        view.select()
        let textWidth = view.bounds.width - view.leftInset - view.rightInset

        dragHandle(of: view, by: 5000)
        #expect(view.width == textWidth)
        #expect(lines.names == ["a.png"])
        dragHandle(of: view, shownAt: textWidth, by: -5000)
        #expect(view.width == ImageEmbedView.minWidth)
        #expect(editor.text == "![|\(Int(ImageEmbedView.minWidth))](a.png)\n")
    }

    @Test func aDragThatEndsWhereItStartedEditsNothing() throws {
        let (context, lines) = try tracked("![|120](a.png)\n")
        let view = try #require(context.editor.embeds.first?.view as? ImageEmbedView)
        view.select()
        let rows = context.editor.embeds[0].extraRows
        dragHandle(of: view, shownAt: 120, by: 0)
        #expect(context.editor.text == "![|120](a.png)\n")
        #expect(context.editor.undoManager?.canUndo == false)
        #expect(context.editor.embeds[0].extraRows == rows)
        #expect(lines.names == ["a.png"])
    }

    @Test func aReadOnlyImageHasNoHandles() throws {
        let (context, lines) = try tracked("![](a.png)\n")
        let view = try #require(context.editor.embeds.first?.view as? ImageEmbedView)
        view.isEditable = false
        view.select()
        #expect(lines.names == ["a.png"])
        #expect(!view.beginResize(at: NSPoint(x: view.leftInset + 40, y: view.bounds.midY + 20)))
    }

    @Test func imageDataCanOnlyBeDroppedWhereAHostTakesIt() throws {
        let data = try png()
        let context = LayoutFixture.editorInWindow(text: "one")
        let pb = pasteboard { $0.setData(data, forType: .png) }
        let info = StubDraggingInfo(pasteboard: pb, location: .zero)
        #expect(context.editor.draggingEntered(info) == [])
        #expect(!context.editor.performDragOperation(info))

        var drops = 0
        context.editor.dropInterceptor = { _, _ in
            drops += 1
            return true
        }
        #expect(context.editor.draggingEntered(info) == .copy)
        #expect(context.editor.performDragOperation(info))
        #expect(drops == 1)
        #expect(context.editor.text == "one")
    }

    // MARK: - Documents

    @Test func aDroppedImageIsSavedInTheFileAndShownWhenReopened() throws {
        let data = try png()
        let controller = EditorWindowController(untitledNumber: 1)
        let view = editor(of: controller)
        view.replaceCharacters(in: NSRange(location: 0, length: 0), with: "before\nafter")
        let pb = pasteboard { $0.setData(data, forType: .png) }
        #expect(view.dropInterceptor?(pb, 7) == true)
        #expect(view.embeds.count == 1)
        #expect(controller.isDirty)

        let saved = ImageDocument.parse(controller.fileContents)
        #expect(saved.images.count == 1)
        let name = try #require(saved.images.keys.first)
        #expect(saved.images[name] == data)
        #expect(saved.text == "before\n![](\(name))\nafter")
        #expect(saved.text == view.text)

        let url = URL(fileURLWithPath: "/tmp/vellum-image-document-test.txt")
        let reopened = EditorWindowController(fileURL: url, contents: controller.fileContents)
        #expect(editor(of: reopened).text == saved.text)
        #expect(editor(of: reopened).embeds.count == 1)
        #expect(!reopened.isDirty)
        #expect(reopened.fileContents == controller.fileContents)
    }

    @Test func aDeletedImageIsLeftOutOfTheFileButItsLineBringsItBack() throws {
        let data = try png()
        let controller = EditorWindowController(untitledNumber: 1)
        let view = editor(of: controller)
        let pb = pasteboard { $0.setData(data, forType: .png) }
        #expect(view.dropInterceptor?(pb, 0) == true)
        let withImage = controller.fileContents

        let line = view.text
        view.replaceCharacters(in: view.embeds[0].range, with: "")
        #expect(controller.fileContents == "")
        // What undo does. The window's own undo manager groups by event, which
        // a test never gets, so undo here would also take back the drop.
        view.replaceCharacters(in: NSRange(location: 0, length: 0), with: line)
        #expect(view.embeds.count == 1)
        #expect(controller.fileContents == withImage)
    }

    @Test func textOnAPasteboardIsLeftToTheEditor() {
        let controller = EditorWindowController(untitledNumber: 1)
        let view = editor(of: controller)
        let pb = pasteboard { $0.setString("hello", forType: .string) }
        #expect(view.pasteInterceptor?(pb) == false)
        #expect(view.text.isEmpty)
    }

    // MARK: - Copying

    private func fileURLs(on pasteboard: NSPasteboard) -> [URL] {
        pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
            as? [URL] ?? []
    }

    @Test func textWithoutImagesIsNotCopiedSpecially() throws {
        let pb = pasteboard { $0.setString("untouched", forType: .string) }
        let known = ["a.png": try png()]
        #expect(!CopiedText.write("one\n![](other.png)\nsee ![](a.png)", image: { known[$0] }, to: pb))
        #expect(pb.string(forType: .string) == "untouched")
    }

    @Test func copiedTextKeepsItsPlainTextAndCarriesEachImageAsAFile() throws {
        let a = try png()
        let b = try png(width: 20)
        let known = ["a.png": a, "b.png": b]
        let text = "one\n![](a.png)\ntwo\n![](b.png)\n![](a.png)"
        let pb = pasteboard { _ in }
        #expect(CopiedText.write(text, image: { known[$0] }, to: pb))

        #expect(pb.string(forType: .string) == text)
        let urls = fileURLs(on: pb)
        #expect(urls.map(\.lastPathComponent) == ["a.png", "b.png"])
        #expect(try urls.map { try Data(contentsOf: $0) } == [a, b])
        // The text is in the first item alone, where apps that want text look.
        #expect(pb.pasteboardItems?.first?.types.contains(.fileURL) == false)

        let read = try #require(CopiedText.read(from: pb))
        #expect(read.text == text)
        #expect(read.images == known)
    }

    @Test func richTextFormsHaveTheImagesInPlace() throws {
        let known = ["a.png": try png(width: 40, height: 20)]
        let text = "a < b\n![shot|300](a.png)\n  end"
        let pb = pasteboard { _ in }
        #expect(CopiedText.write(text, image: { known[$0] }, to: pb))

        let html = try #require(pb.string(forType: .html))
        let base64 = known["a.png"]!.base64EncodedString()
        #expect(
            html.contains(
                #"a &lt; b<br><img src="data:image/png;base64,\#(base64)" alt="shot" width="300"><br>  end"#
            )
        )

        let rtfd = try #require(pb.data(forType: .rtfd))
        let rich = try #require(NSAttributedString(rtfd: rtfd, documentAttributes: nil))
        #expect(rich.string == "a < b\n\u{FFFC}\n  end")
        let attachment = try #require(
            rich.attribute(.attachment, at: 6, effectiveRange: nil) as? NSTextAttachment
        )
        #expect(attachment.fileWrapper?.regularFileContents == known["a.png"])
        #expect(attachment.fileWrapper?.preferredFilename == "a.png")
    }

    @Test func aCopyFromOneDocumentPastesIntoAnotherWithItsImages() throws {
        let data = try png()
        let source = EditorWindowController(untitledNumber: 1)
        let from = editor(of: source)
        from.replaceCharacters(in: NSRange(location: 0, length: 0), with: "before\nafter")
        #expect(from.dropInterceptor?(pasteboard { $0.setData(data, forType: .png) }, 7) == true)

        let pb = pasteboard { _ in }
        from.selectAll(nil)
        from.copy(to: pb)
        #expect(pb.string(forType: .string) == from.text)
        #expect(fileURLs(on: pb).count == 1)

        let target = EditorWindowController(untitledNumber: 2)
        let into = editor(of: target)
        #expect(into.pasteInterceptor?(pb) == true)
        #expect(into.text == from.text)
        #expect(into.embeds.count == 1)
        #expect(ImageDocument.parse(target.fileContents).images.values.map { $0 } == [data])
    }

    @Test func aDocumentWithoutImagesCopiesPlainText() {
        let controller = EditorWindowController(untitledNumber: 1)
        let view = editor(of: controller)
        view.replaceCharacters(in: NSRange(location: 0, length: 0), with: "![](a.png)\n")
        let pb = pasteboard { _ in }
        view.selectAll(nil)
        view.copy(to: pb)
        #expect(pb.string(forType: .string) == "![](a.png)\n")
        #expect(pb.data(forType: CopiedText.type) == nil)
    }
}
