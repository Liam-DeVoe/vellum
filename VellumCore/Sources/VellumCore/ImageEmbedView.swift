import AppKit
import Quartz

/// An image shown in place of its line of text, for use as an `Embed`'s view.
///
/// The image is drawn at its own size, shrunk to fit the text width and
/// `maxImageHeight`, and never enlarged. With a `width` it's drawn that wide
/// instead. All three sizes are multiplied by `scale`, which is how the image
/// follows the editor's zoom. Give the embed `extraRows(...)` so the rows under it are tall enough.
///
/// Clicking the image, or arrowing into it (pass the view on from
/// `EditorView.onEnterEmbed` to `select()`), selects it. While it's selected:
/// - ↑ ← and ↓ → Return Escape leave it, through `onExit`.
/// - Delete removes it, through `onDelete`.
/// - Space opens it in Quick Look, as a double-click does, if it has a `fileURL`.
/// - ⌘C copies the image, and ⌘X copies then deletes.
/// - Dragging either handle on its right corners resizes it, keeping its shape.
///   The drag changes `width` and calls `onResize` as it goes, and `onResizeEnd`
///   when it ends.
///
/// The image can be dragged. Dropped on another app it's a copy of the image.
/// Dropped back on its editor it reaches `EditorView.dropInterceptor`, where the
/// host can tell it's this view's (`isSource(of:)`) and move the line instead.
public final class ImageEmbedView: NSView {
    /// The image file. Setting it loads `image` from it, and Quick Look shows
    /// this file.
    public var fileURL: URL? {
        didSet {
            guard fileURL != oldValue else { return }
            image = fileURL.flatMap { NSImage(contentsOf: $0) }
        }
    }
    /// What's drawn. Nil shows `missingText`. A host whose image isn't a file
    /// AppKit can read sets this itself and leaves `fileURL` nil, which also
    /// turns Quick Look off.
    public var image: NSImage? {
        didSet {
            needsDisplay = true
            window?.invalidateCursorRects(for: self)
        }
    }

    /// The editor's text insets, so the image lines up with the text.
    public var leftInset: CGFloat = 0
    public var rightInset: CGFloat = 0
    /// Taller images are scaled down to this, unless they have a `width`.
    public var maxImageHeight: CGFloat = 480
    /// The width to draw the image at, which can be more than its own. It's
    /// still shrunk to fit the text width. Nil draws the image at its own size.
    public var width: CGFloat? {
        didSet {
            guard width != oldValue else { return }
            needsDisplay = true
            window?.invalidateCursorRects(for: self)
        }
    }
    /// Multiplies the image's own size, `width`, and `maxImageHeight`. A host
    /// sets it to `EditorView.fontScale` so images zoom with the text. The image
    /// is still shrunk to fit the text width.
    public var scale: CGFloat = 1 {
        didSet {
            guard scale != oldValue else { return }
            needsDisplay = true
            window?.invalidateCursorRects(for: self)
        }
    }
    /// Whether Delete and Cut remove the image, and whether it can be resized.
    public var isEditable = true

    /// Shown in place of an image that can't be loaded.
    public var missingText = "Missing image" {
        didSet { needsDisplay = true }
    }
    public var missingTextFont = NSFont.systemFont(ofSize: NSFont.systemFontSize)
    public var missingTextColor = NSColor.secondaryLabelColor
    /// The outline around the image while it's selected.
    public var selectionColor = NSColor.keyboardFocusIndicatorColor

    /// The user left the image from the keyboard, towards this edge.
    public var onExit: ((EmbedEdge) -> Void)?
    public var onDelete: (() -> Void)?
    /// The image's size changed during a resize, so its `extraRows` may have.
    public var onResize: (() -> Void)?
    /// The user finished a resize that left the image at a new `width`.
    public var onResizeEnd: ((CGFloat) -> Void)?

    /// Space above and below the image.
    public static let verticalPadding: CGFloat = 6

    public override var isFlipped: Bool { true }
    public override var acceptsFirstResponder: Bool { true }

    // MARK: - Size

    /// `size` shrunk to fit inside `maxWidth` by `maxHeight`, keeping its shape.
    public static func displaySize(of size: NSSize, maxWidth: CGFloat, maxHeight: CGFloat)
        -> NSSize
    {
        guard size.width > 0, size.height > 0 else { return .zero }
        let scale = min(1, max(0, maxWidth) / size.width, max(0, maxHeight) / size.height)
        return NSSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
    }

    /// `size` scaled to be `width` wide, keeping its shape.
    public static func displaySize(of size: NSSize, width: CGFloat) -> NSSize {
        guard size.width > 0, size.height > 0, width > 0 else { return .zero }
        return NSSize(width: width.rounded(), height: (size.height * width / size.width).rounded())
    }

    /// The size the image is drawn at where the text is `textWidth` wide.
    /// `maxHeight` only limits an image without a `width`, and isn't scaled
    /// here.
    private func displaySize(textWidth: CGFloat, maxHeight: CGFloat) -> NSSize {
        guard let image else { return .zero }
        if let width {
            return Self.displaySize(of: image.size, width: min(width * scale, textWidth))
        }
        let scaled = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        return Self.displaySize(of: scaled, maxWidth: textWidth, maxHeight: maxHeight)
    }

    /// The `Embed.extraRows` this image needs in an editor `width` wide whose
    /// rows are `rowHeight` tall. Zero without an image: the missing-image text
    /// fits on the line.
    public func extraRows(width: CGFloat, rowHeight: CGFloat) -> Int {
        guard image != nil, rowHeight > 0 else { return 0 }
        let size = displaySize(
            textWidth: width - leftInset - rightInset,
            maxHeight: maxImageHeight * scale
        )
        let top = resize?.top ?? Self.verticalPadding
        let rows = Int(ceil((top + size.height + Self.verticalPadding) / rowHeight))
        return max(0, rows - 1)
    }

    /// Where the image is drawn: at the left inset, centred vertically. During
    /// a resize its top stays where it was instead, so it doesn't shift up and
    /// down as its rows are added and removed.
    private var imageRect: NSRect {
        guard image != nil else { return .zero }
        let size = displaySize(
            textWidth: bounds.width - leftInset - rightInset,
            maxHeight: min(maxImageHeight * scale, bounds.height - 2 * Self.verticalPadding)
        )
        return NSRect(
            x: leftInset,
            y: resize?.top ?? ((bounds.height - size.height) / 2).rounded(),
            width: size.width,
            height: size.height
        )
    }

    // MARK: - Resizing

    private enum Corner: CaseIterable {
        case topRight
        case bottomRight
    }

    /// A resize in progress.
    private struct Resize {
        var corner: Corner
        /// The y of the image's top, which stays put.
        var top: CGFloat
        /// The image's size when the drag started.
        var startSize: NSSize
        /// From the pointer to the image's corner when the drag started.
        var grab: NSSize
        /// `width` when the drag started.
        var oldWidth: CGFloat?
    }
    private var resize: Resize?

    /// The narrowest an image can be dragged.
    static let minWidth: CGFloat = 16
    private static let handleSize: CGFloat = 8

    private var showsHandles: Bool { isSelected && isEditable && image != nil }

    private func handleRect(_ corner: Corner) -> NSRect {
        let rect = imageRect
        let half = Self.handleSize / 2
        return NSRect(
            x: rect.maxX - half,
            y: (corner == .topRight ? rect.minY : rect.maxY) - half,
            width: Self.handleSize,
            height: Self.handleSize
        )
    }

    /// Starts a resize if `point` is on a handle. The mouse handlers call these
    /// three with the pointer's position in this view.
    func beginResize(at point: NSPoint) -> Bool {
        guard showsHandles,
            let corner = Corner.allCases.first(where: {
                handleRect($0).insetBy(dx: -3, dy: -3).contains(point)
            })
        else { return false }
        let rect = imageRect
        resize = Resize(
            corner: corner,
            top: rect.minY,
            startSize: rect.size,
            grab: NSSize(
                width: rect.maxX - point.x,
                height: (corner == .topRight ? rect.minY : rect.maxY) - point.y
            ),
            oldWidth: width
        )
        return true
    }

    func continueResize(to point: NSPoint) {
        guard let resize, resize.startSize.height > 0 else { return }
        var target = point.x + resize.grab.width - leftInset
        // The image's top doesn't move, so only the bottom corner follows the
        // pointer down. It goes with whichever direction has moved it further.
        if resize.corner == .bottomRight {
            let height = point.y + resize.grab.height - resize.top
            let fromHeight = height * resize.startSize.width / resize.startSize.height
            if abs(fromHeight - resize.startSize.width) > abs(target - resize.startSize.width) {
                target = fromHeight
            }
        }
        let textWidth = bounds.width - leftInset - rightInset
        let newWidth = max(Self.minWidth, min(target.rounded(), textWidth))
        guard newWidth != imageRect.width, scale > 0 else { return }
        // `width` is the unzoomed width, which is what the line records.
        width = newWidth / scale
        onResize?()
    }

    func endResize() {
        guard let resize else { return }
        let old = resize.oldWidth
        self.resize = nil
        needsDisplay = true
        // The image is centred again, which can take fewer rows.
        onResize?()
        if let width, width != old { onResizeEnd?(width) }
    }

    // MARK: - Drawing

    public override func draw(_ dirtyRect: NSRect) {
        guard let image else {
            drawMissing()
            return
        }
        let rect = imageRect
        image.draw(
            in: rect,
            from: .zero,
            operation: .sourceOver,
            fraction: 1,
            respectFlipped: true,
            hints: [.interpolation: NSImageInterpolation.high]
        )
        guard isSelected else { return }
        selectionColor.setStroke()
        let ring = NSBezierPath(roundedRect: rect.insetBy(dx: -2, dy: -2), xRadius: 3, yRadius: 3)
        ring.lineWidth = 2
        ring.stroke()
        guard showsHandles else { return }
        for corner in Corner.allCases {
            let handle = NSBezierPath(ovalIn: handleRect(corner))
            NSColor.white.setFill()
            handle.fill()
            handle.lineWidth = 1.5
            handle.stroke()
        }
    }

    private func drawMissing() {
        let text = NSAttributedString(
            string: missingText,
            attributes: [
                .font: missingTextFont,
                .foregroundColor: isSelected ? selectionColor : missingTextColor,
            ]
        )
        let size = text.size()
        text.draw(at: NSPoint(x: leftInset, y: ((bounds.height - size.height) / 2).rounded()))
    }

    /// The arrow over the image, which is something to click and drag. The rest
    /// of its rows keep the editor's text cursor.
    public override func resetCursorRects() {
        addCursorRect(image == nil ? bounds : imageRect, cursor: .arrow)
        guard showsHandles else { return }
        addCursorRect(
            handleRect(.topRight),
            cursor: .frameResize(position: .topRight, directions: .all)
        )
        addCursorRect(
            handleRect(.bottomRight),
            cursor: .frameResize(position: .bottomRight, directions: .all)
        )
    }

    public override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        window?.invalidateCursorRects(for: self)
    }

    // MARK: - Selection

    private var isSelected: Bool { window?.firstResponder === self }

    /// Selects the image, taking the keyboard.
    public func select() {
        window?.makeFirstResponder(self)
    }

    // The handles, and their cursors, come and go with the selection.
    public override func becomeFirstResponder() -> Bool {
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
        return true
    }

    public override func resignFirstResponder() -> Bool {
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
        return true
    }

    public override func mouseDown(with event: NSEvent) {
        if beginResize(at: convert(event.locationInWindow, from: nil)) { return }
        select()
        if event.clickCount == 2 { toggleQuickLook() }
        dragOrigin = imageRect.contains(convert(event.locationInWindow, from: nil)) ? event : nil
    }

    // MARK: - Dragging the image

    /// Marks a drag as an image from an `ImageEmbedView`. Its string says which.
    public static let dragType = NSPasteboard.PasteboardType("tybug.vellum.image-embed")

    let dragID = UUID().uuidString
    /// The mouse-down a drag could start from, if it was on the image.
    private var dragOrigin: NSEvent?

    /// Whether `pasteboard` holds a drag that started from this view.
    public func isSource(of pasteboard: NSPasteboard) -> Bool {
        pasteboard.string(forType: Self.dragType) == dragID
    }

    public override func mouseDragged(with event: NSEvent) {
        if resize != nil {
            continueResize(to: convert(event.locationInWindow, from: nil))
            return
        }
        guard let origin = dragOrigin, let image else { return }
        let start = origin.locationInWindow
        let now = event.locationInWindow
        // A few points of slack, so a shaky click isn't a drag.
        guard hypot(now.x - start.x, now.y - start.y) > 3 else { return }
        dragOrigin = nil

        let item = NSPasteboardItem()
        item.setString(dragID, forType: Self.dragType)
        if let tiff = image.tiffRepresentation { item.setData(tiff, forType: .tiff) }
        let dragging = NSDraggingItem(pasteboardWriter: item)
        dragging.setDraggingFrame(imageRect, contents: image)
        beginDraggingSession(with: [dragging], event: origin, source: self)
    }

    public override func mouseUp(with event: NSEvent) {
        endResize()
        dragOrigin = nil
    }

    public override func keyDown(with event: NSEvent) {
        // ⌘ shortcuts belong to the menus, which reach the editor through the
        // responder chain.
        guard !event.modifierFlags.contains(.command) else {
            super.keyDown(with: event)
            return
        }
        switch event.specialKey {
        case .upArrow?, .leftArrow?:
            onExit?(.top)
        case .downArrow?, .rightArrow?, .carriageReturn?, .enter?, .newline?:
            onExit?(.bottom)
        case .delete?, .backspace?, .deleteForward?:
            if isEditable { onDelete?() } else { NSSound.beep() }
        default:
            if event.keyCode == 53 {
                onExit?(.bottom)
            } else if event.charactersIgnoringModifiers == " " {
                toggleQuickLook()
            }
        // Other keys do nothing. Passing them up would type them at the
        // editor's caret, which isn't where the user is looking.
        }
    }

    // MARK: - Copy and cut

    @objc public func copy(_ sender: Any?) {
        guard let image else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects([image])
    }

    @objc public func cut(_ sender: Any?) {
        guard isEditable, image != nil else { return }
        copy(sender)
        onDelete?()
    }

    // MARK: - Quick Look

    private func toggleQuickLook() {
        guard fileURL != nil, image != nil, let panel = QLPreviewPanel.shared() else { return }
        if panel.isVisible {
            panel.orderOut(nil)
        } else {
            panel.makeKeyAndOrderFront(nil)
        }
    }

    public override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        fileURL != nil && image != nil
    }

    public override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = self
        panel.delegate = self
    }

    public override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
        panel.delegate = nil
    }
}

extension ImageEmbedView: NSDraggingSource {
    public func draggingSession(
        _ session: NSDraggingSession,
        sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        context == .withinApplication ? [.move, .copy] : .copy
    }
}

extension ImageEmbedView: NSMenuItemValidation {
    public func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(copy(_:)): return image != nil
        case #selector(cut(_:)): return isEditable && image != nil
        default: return true
        }
    }
}

extension ImageEmbedView: QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    public func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { 1 }

    public func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        fileURL as NSURL?
    }

    /// Where the panel zooms out of and back into.
    public func previewPanel(_ panel: QLPreviewPanel!, sourceFrameOnScreenFor item: QLPreviewItem!)
        -> NSRect
    {
        guard let window else { return .zero }
        return window.convertToScreen(convert(imageRect, to: nil))
    }
}
