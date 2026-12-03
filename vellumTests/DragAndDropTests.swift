import AppKit
import Testing

@testable import VellumCore
@testable import vellum

/// Enough of `NSDraggingInfo` to drive the destination methods without a real
/// drag session.
final class StubDraggingInfo: NSObject, NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    var draggingLocation: NSPoint
    var draggingSourceOperationMask: NSDragOperation = .copy
    var draggingDestinationWindow: NSWindow? { nil }
    var draggedImageLocation: NSPoint { draggingLocation }
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    var animatesToDestination: Bool = false
    var numberOfValidItemsForDrop: Int = 1
    var draggingFormation: NSDraggingFormation = .default
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }

    init(pasteboard: NSPasteboard, location: NSPoint) {
        self.draggingPasteboard = pasteboard
        self.draggingLocation = location
    }

    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(
        options: NSDraggingItemEnumerationOptions,
        for view: NSView?,
        classes classArray: [AnyClass],
        searchOptions: [NSPasteboard.ReadingOptionKey: Any],
        using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
    ) {}
}

struct DragAndDropTests {

    private func pasteboard(_ configure: (NSPasteboard) -> Void) -> NSPasteboard {
        // Tests run in parallel, so each needs its own board.
        let pb = NSPasteboard(name: NSPasteboard.Name("vellum.test.\(UUID().uuidString)"))
        pb.clearContents()
        configure(pb)
        return pb
    }

    /// A file drag pointed at the caret position for `index`, so tests can say
    /// where the drop lands in text terms rather than in points. Also returns
    /// that caret rect, which is where the drop caret should appear.
    @MainActor
    private func drag(
        _ paths: [String] = ["/tmp/f"],
        over view: EditorView,
        at index: Int
    ) -> (info: StubDraggingInfo, caret: CGRect) {
        let pb = pasteboard { $0.writeObjects(paths.map { URL(fileURLWithPath: $0) as NSURL }) }
        let caret = view.caretRect(atCharIndex: index)!
        let info = StubDraggingInfo(pasteboard: pb, location: pointer(over: caret, in: view))
        return (info, caret)
    }

    /// `NSDraggingInfo.draggingLocation` is in window coordinates.
    @MainActor
    private func pointer(over rect: CGRect, in view: EditorView) -> NSPoint {
        view.convert(CGPoint(x: rect.midX, y: rect.midY), to: nil)
    }

    @Test @MainActor func pathsJoinWithNewlinesAndAreNotEscaped() {
        let pb = pasteboard {
            $0.writeObjects(
                [URL(fileURLWithPath: "/tmp/a b.txt"), URL(fileURLWithPath: "/usr/bin/env")]
                    as [NSURL]
            )
        }
        #expect(EditorView.droppedPathText(from: pb) == "/tmp/a b.txt\n/usr/bin/env")
    }

    @Test @MainActor func nonFileDragsAreIgnored() {
        let text = pasteboard { $0.setString("hello", forType: .string) }
        #expect(EditorView.droppedPathText(from: text) == nil)

        let web = pasteboard { $0.writeObjects([URL(string: "https://example.com")! as NSURL]) }
        #expect(EditorView.droppedPathText(from: web) == nil)
    }

    @Test @MainActor func insertsAtIndexAndLeavesCaretAfterTheText() {
        let context = LayoutFixture.editorInWindow(text: "one two")
        let view = context.editor
        view.insertDroppedText("/tmp/x", at: 4)
        #expect(view.text == "one /tmp/xtwo")
        #expect(view.selectionRange == NSRange(location: 10, length: 0))
    }

    @Test @MainActor func dropUndoesInOneStep() {
        let context = LayoutFixture.editorInWindow(text: "abc")
        let view = context.editor
        view.insertDroppedText("/a\n/b\n/c", at: 3)
        #expect(view.text == "abc/a\n/b\n/c")

        view.undo(nil)
        #expect(view.text == "abc")
        #expect(!(view.undoManager?.canUndo ?? false))
    }

    @Test @MainActor func aDropInterceptorCanTakeTheDrop() {
        let context = LayoutFixture.editorInWindow(text: "one two three")
        let view = context.editor
        let (info, _) = drag(over: view, at: 4)
        var seen: [Int] = []
        view.dropInterceptor = { _, index in
            seen.append(index)
            return true
        }
        #expect(view.performDragOperation(info))
        #expect(seen == [4])
        #expect(view.text == "one two three")

        view.dropInterceptor = { _, _ in false }
        #expect(view.performDragOperation(info))
        #expect(view.text == "one /tmp/ftwo three")
    }

    @Test @MainActor func aCopyInterceptorCanTakeTheCopy() {
        let view = LayoutFixture.editorInWindow(text: "abc def").editor
        view.setSelection(NSRange(location: 0, length: 3))
        let pb = pasteboard { _ in }
        view.copy(to: pb)
        #expect(pb.string(forType: .string) == "abc")

        var copied: [String] = []
        view.copyInterceptor = { text, _ in
            copied.append(text)
            return text == "abc"
        }
        pb.clearContents()
        view.copy(to: pb)
        #expect(copied == ["abc"])
        #expect(pb.string(forType: .string) == nil)

        // One it turns down is copied as usual.
        view.setSelection(NSRange(location: 4, length: 3))
        view.copy(to: pb)
        #expect(copied == ["abc", "def"])
        #expect(pb.string(forType: .string) == "def")
    }

    @Test @MainActor func aPasteInterceptorCanTakeThePaste() {
        let context = LayoutFixture.editorInWindow(text: "abc")
        let view = context.editor
        var pastes = 0
        view.pasteInterceptor = { _ in
            pastes += 1
            return true
        }
        view.paste(nil)
        #expect(pastes == 1)
        #expect(view.text == "abc")

        view.isEditable = false
        view.paste(nil)
        #expect(pastes == 1)
    }

    @Test @MainActor func dragOverEditorReportsCopyAndDropsAtThePointer() {
        let context = LayoutFixture.editorInWindow(text: "one two three")
        let view = context.editor
        let (info, _) = drag(over: view, at: 4)

        #expect(view.draggingEntered(info) == .copy)
        #expect(view.performDragOperation(info))
        #expect(view.text == "one /tmp/ftwo three")
    }

    @Test @MainActor func dropCaretMarksTheDropPointAndClearsOnExit() {
        let context = LayoutFixture.editorInWindow(text: "one two three")
        let view = context.editor
        let (info, target) = drag(over: view, at: 4)

        #expect(view.dropCaretRect == nil)
        #expect(view.draggingUpdated(info) == .copy)
        #expect(view.dropCaretRect == target)

        view.draggingExited(nil)
        #expect(view.dropCaretRect == nil)

        // A drag released outside the view's accepted operations ends without
        // ever exiting, so draggingEnded has to clear the caret too.
        #expect(view.draggingUpdated(info) == .copy)
        view.draggingEnded(info)
        #expect(view.dropCaretRect == nil)
    }

    @Test @MainActor func dropCaretFollowsThePointerAndClearsAfterTheDrop() {
        let context = LayoutFixture.editorInWindow(text: "one two three")
        let view = context.editor
        let (info, first) = drag(over: view, at: 4)
        let second = view.caretRect(atCharIndex: 8)!

        #expect(view.draggingUpdated(info) == .copy)
        #expect(view.dropCaretRect == first)

        info.draggingLocation = pointer(over: second, in: view)
        #expect(view.draggingUpdated(info) == .copy)
        #expect(view.dropCaretRect == second)

        #expect(view.performDragOperation(info))
        #expect(view.text == "one two /tmp/fthree")
        #expect(view.dropCaretRect == nil)
    }

    @Test @MainActor func dropCaretClearsWhenTheDragBecomesUnacceptable() {
        let context = LayoutFixture.editorInWindow(text: "one two three")
        let view = context.editor
        let (info, _) = drag(over: view, at: 4)

        #expect(view.draggingUpdated(info) == .copy)
        #expect(view.dropCaretRect != nil)

        let strings = StubDraggingInfo(
            pasteboard: pasteboard { $0.setString("/tmp/f", forType: .string) },
            location: info.draggingLocation
        )
        #expect(view.draggingUpdated(strings) == [])
        #expect(view.dropCaretRect == nil)
    }

    @Test @MainActor func dropInsertsAtThePointerRatherThanReplacingTheSelection() {
        let context = LayoutFixture.editorInWindow(text: "one two three")
        let view = context.editor
        view.setSelection(NSRange(location: 0, length: 3))  // "one"
        let (info, _) = drag(over: view, at: 8)

        #expect(view.draggingUpdated(info) == .copy)
        #expect(view.selectionRange == NSRange(location: 0, length: 3))

        #expect(view.performDragOperation(info))
        #expect(view.text == "one two /tmp/fthree")
        #expect(view.selectionRange == NSRange(location: 14, length: 0))
    }

    @Test @MainActor func stringDragIsRejected() {
        let context = LayoutFixture.editorInWindow(text: "abc")
        let view = context.editor
        let pb = pasteboard { $0.setString("/tmp/f", forType: .string) }
        let info = StubDraggingInfo(pasteboard: pb, location: .zero)

        #expect(view.draggingEntered(info) == [])
        #expect(!view.performDragOperation(info))
        #expect(view.text == "abc")
    }
}
