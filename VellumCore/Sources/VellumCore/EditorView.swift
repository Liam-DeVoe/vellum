import AppKit
import CoreText

public final class EditorView: NSView, NSUserInterfaceValidations {

    // MARK: - State

    private let storage = TextStorage()

    /// Every cursor in the document, sorted and merged. `SelectionSet` owns
    /// those invariants; nothing here re-establishes them by hand.
    ///
    /// No caret sits inside an embedded embed, and no selection ends partway
    /// into one: whatever is assigned is moved out here, in the direction the
    /// primary cursor was going.
    private var selections = SelectionSet(.zero) {
        didSet {
            if !engine.embeds.isEmpty {
                let fixed = avoidingEmbeds(
                    selections,
                    forward: selections.primary.head >= oldValue.primary.head
                )
                if fixed != selections { selections = fixed }
            }
            onSelectionChange?()
        }
    }

    /// The cursor the single-cursor accessors, scrolling and Escape all refer to.
    private var primary: Selection { selections.primary }

    public var font: NSFont =
        NSFont(name: "Monaco", size: 14) ?? .monospacedSystemFont(ofSize: 14, weight: .regular)
    {
        didSet {
            guard font != oldValue else { return }
            engine.font = font
            layoutDidChange()
            onFontChange?()
        }
    }

    /// Called after `font` changes, including from the Bigger and Smaller
    /// commands. `rowHeight` has its new value by then.
    public var onFontChange: (() -> Void)?

    /// Visual width of a `\t`, measured in space-character advances. A tab
    /// renders to the next multiple of this width (elastic tab stops).
    public var tabWidthInSpaces: Int = 4 {
        didSet {
            guard tabWidthInSpaces != oldValue else { return }
            engine.tabWidthInSpaces = tabWidthInSpaces
            layoutDidChange()
        }
    }

    /// Map from key chords to editor commands. Mutable so callers can rebind.
    public var keyBindings = KeyBindings()

    /// Space between the view's edges and the text. Top and bottom are part of
    /// the scrollable document; left and right narrow the wrap width.
    public var textInsets = NSEdgeInsets(top: 0, left: 5, bottom: 0, right: 5) {
        didSet {
            engine.topInset = textInsets.top
            engine.bottomInset = textInsets.bottom
            engine.wrapWidth = wrapWidth
            layoutDidChange()
            updateCaret()
        }
    }

    /// The left inset. Tests treat it as the margin on both sides, which holds
    /// for the default insets.
    var horizontalPadding: CGFloat { textInsets.left }

    /// Colours for everything the editor paints. `.system` is vellum's look.
    public var theme = EditorTheme.system {
        didSet {
            engine.textColor = theme.text
            carets.color = theme.caret
            needsDisplay = true
        }
    }

    /// Styled spans of the text, such as links, by document range. Setting them
    /// redraws only the lines whose spans changed, so a host can set them all
    /// again after every edit, normally from `onChange`.
    ///
    /// Until then, an edit keeps them with their text: spans after it move, and
    /// spans it lands inside are dropped. `loadText` clears them. Where coloured
    /// spans overlap, the one starting later wins. Each edit costs time in
    /// proportion to the number of spans.
    public var decorations: [TextDecoration] {
        get { engine.decorations.spans }
        set { setDecorations(DecorationSet(newValue)) }
    }

    private func setDecorations(_ set: DecorationSet) {
        let hadClickable = engine.decorations.hasClickable
        engine.decorations = set
        if set.hasClickable != hadClickable { updateTrackingAreas() }
        needsDisplay = true
        if let hovered = hoveredDecorationRange,
            !set.spans(touching: hovered).contains(where: { $0.isClickable && $0.range == hovered })
        {
            hoveredDecorationRange = nil
            NSCursor.iBeam.set()
        }
    }

    /// Lines the host draws with views of its own, such as tables. Like
    /// `decorations`, set them again after every edit, normally from `onChange`.
    ///
    /// Ranges must be whole lines and mustn't overlap; ones that don't fit the
    /// text are dropped. Until they're set again, an edit keeps them with their
    /// text, and drops any it reaches into, though not their views: those stay
    /// in place, focus included, until `embeds` no longer lists them. `loadText`
    /// clears them. See `Embed` for what the editor does with them.
    public var embeds: [Embed] {
        get { engine.embeds.all }
        set { setEmbeds(EmbedSet(newValue, length: storage.length)) }
    }

    /// The height of one row of text. An embed's `extraRows` are this tall each.
    public var rowHeight: CGFloat { engine.lineHeight }

    /// Sees a copy or cut before the editor writes to the pasteboard: the text,
    /// and the pasteboard it's going to. Return true to take it, as a host does
    /// to copy the text in more forms than plain text, and the editor writes
    /// nothing.
    public var copyInterceptor: ((String, NSPasteboard) -> Bool)?

    /// Sees a paste before the editor reads the pasteboard. Return true to take
    /// it, as a host does to paste something that isn't text, and the editor
    /// inserts nothing. Only called while the editor is editable.
    public var pasteInterceptor: ((NSPasteboard) -> Bool)?

    /// Sees a drop before the editor inserts dropped files' paths: the
    /// pasteboard, and the offset the drop caret was at. Return true to take it.
    ///
    /// While this is set the editor also accepts drags of image data, promised
    /// files, and images from an `ImageEmbedView`. Without it only files can be
    /// dropped. A drop of those that the interceptor turns down does nothing.
    public var dropInterceptor: ((NSPasteboard, Int) -> Bool)?

    /// Puts image lines for `targets` into the text for a drop at `index`, as
    /// one undo step. The lines go between lines rather than splitting one: at
    /// `index` if it starts a line, and otherwise after the line it's in.
    public func dropImageLines(_ targets: [String], at index: Int) {
        let (offset, needsBreak) = dropPosition(at: index)
        replaceCharacters(
            in: [
                Edit(
                    range: NSRange(location: offset, length: 0),
                    replacement: ImageLine.insertion(of: targets, atLineStart: !needsBreak)
                )
            ],
            actionName: targets.count == 1 ? "Insert Image" : "Insert Images"
        )
    }

    /// Moves the image line at `range` for a drop at `index`, as one undo step.
    /// It lands where `dropImageLines` would put a new one, with its text as it
    /// was. Dropping it where it already is does nothing.
    public func moveImageLine(_ range: NSRange, toDropAt index: Int) {
        let (offset, needsBreak) = dropPosition(at: index)
        guard offset < range.location || offset > range.end else { return }
        var content = range
        while content.length > 0, isTerminator(storage.character(at: content.end - 1)) {
            content.length -= 1
        }
        let text = (needsBreak ? "\n" : "") + storage.substring(content) + "\n"
        replaceCharacters(
            in: [
                Edit(range: range, replacement: ""),
                Edit(range: NSRange(location: offset, length: 0), replacement: text),
            ],
            actionName: "Move Image"
        )
    }

    /// Where lines dropped at `index` go, and whether they need a line break
    /// put before them, which they do after a last line that has none.
    private func dropPosition(at index: Int) -> (offset: Int, needsBreak: Bool) {
        let line = lineRange(containing: index)
        let startsLine = index == line.location
        return (startsLine ? index : line.end, !startsLine && !endsInTerminator(line))
    }

    /// The caret moved into an embed from the keyboard: the embed's view, the edge
    /// it came from, and the caret's x in this view's coordinates for vertical
    /// moves (nil for horizontal ones). The caret itself stays where it was; the
    /// host should give the view focus.
    public var onEnterEmbed: ((NSView, EmbedEdge, CGFloat?) -> Void)?

    /// Hands focus back from an embed's view, placing the caret on the line on
    /// `edge`'s side of it, at `x` (this view's coordinates) if given. Inserts an
    /// empty line, as its own undo step, when there is none on that side.
    public func exitEmbed(_ view: NSView, toward edge: EmbedEdge, x: CGFloat? = nil) {
        window?.makeFirstResponder(self)
        guard let index = engine.embeds.index(of: view) else { return }
        var target = edge == .top ? offset(before: index) : offset(after: index)
        if target == nil && isEditable {
            let range = engine.embeds.all[index].range
            let at = edge == .top ? range.location : range.end
            replaceCharacters(in: NSRange(location: at, length: 0), with: "\n")
            // The host has probably set the embeds again from `onChange`.
            if let again = engine.embeds.index(of: view) {
                target = edge == .top ? offset(before: again) : offset(after: again)
            } else {
                target = edge == .top ? at : at + 1
            }
        }
        guard let target else { return }
        var caret = Selection.caret(at: target)
        if let x {
            let column = x - textInsets.left
            let (position, affinity) = position(
                atX: column,
                inRow: engine.visualIndex(forCharIndex: target)
            )
            caret = Selection(
                anchor: position,
                head: position,
                affinity: affinity,
                preferredX: column
            )
        }
        endTypingGroup()
        selections = SelectionSet(caret)
        afterSelectionChange()
    }

    /// The views installed for `embeds`. Kept apart from the embeds themselves
    /// because an edit can drop an embed whose view should stay put.
    private var embedViews: [NSView] = []

    private func setEmbeds(_ set: EmbedSet) {
        let viewsInPlace =
            embedViews.count == set.all.count
            && zip(embedViews, set.all).allSatisfy { $0 === $1.view }
        guard !viewsInPlace || !set.isIdentical(to: engine.embeds) else { return }
        let views = set.all.map(\.view)
        for view in embedViews where !views.contains(where: { $0 === view }) {
            view.removeFromSuperview()
        }
        for view in views where view.superview !== self { addSubview(view) }
        embedViews = views
        engine.embeds = set
        layoutDidChange()
        let fixed = avoidingEmbeds(selections, forward: true)
        if fixed != selections { selections = fixed }
    }

    /// Puts each embed's view over its lines, across the full width.
    private func layoutEmbedViews() {
        for (index, embed) in engine.embeds.all.enumerated() {
            let frame = embedFrame(index)
            if embed.view.frame != frame { embed.view.frame = frame }
        }
    }

    /// The rows of embed `index`, across the full width.
    private func embedFrame(_ index: Int) -> NSRect {
        let rows = engine.rows(ofEmbed: index)
        return NSRect(
            x: 0,
            y: engine.visualLine(at: rows.lowerBound).topY,
            width: bounds.width,
            height: CGFloat(rows.count) * engine.lineHeight
        )
    }

    /// True while focus is in one of the embeds' views. That includes the view
    /// of an embed an edit has just dropped, which the host may be about to list
    /// again.
    private var embedHasFocus: Bool {
        guard !embedViews.isEmpty, let responder = window?.firstResponder as? NSView,
            responder !== self
        else { return false }
        return embedViews.contains { responder.isDescendant(of: $0) }
    }

    private var focusedEmbedIndex: Int? {
        guard !engine.embeds.isEmpty, let responder = window?.firstResponder as? NSView,
            responder !== self
        else { return nil }
        return engine.embeds.all.firstIndex { responder.isDescendant(of: $0.view) }
    }

    private func isTerminator(_ unit: UInt16) -> Bool { unit == 0x0A || unit == 0x0D }

    private func endsInTerminator(_ range: NSRange) -> Bool {
        range.length > 0 && isTerminator(storage.character(at: range.end - 1))
    }

    /// The embed a caret at `offset` would be drawn inside: one whose range
    /// holds it, or whose last line it ends when there's no terminator after.
    private func embedIndex(trapping offset: Int) -> Int? {
        let set = engine.embeds
        guard !set.isEmpty else { return nil }
        if let i = set.index(containing: offset) { return i }
        if offset > 0, let i = set.index(containing: offset - 1), set.all[i].range.end == offset,
            !endsInTerminator(set.all[i].range)
        {
            return i
        }
        return nil
    }

    /// Where a caret just above embed `index` goes: the end of the line before
    /// it, past any embeds in the way. Nil at the top of the document.
    private func offset(before index: Int) -> Int? {
        var i = index
        while true {
            let location = engine.embeds.all[i].range.location
            guard location > 0 else { return nil }
            let p = storage.contentRange(ofLine: storage.lineIndex(containing: location - 1)).end
            guard let j = embedIndex(trapping: p), j < i else { return p }
            i = j
        }
    }

    /// Where a caret just below embed `index` goes: the start of the line after
    /// it, past any embeds in the way. Nil when no line follows.
    private func offset(after index: Int) -> Int? {
        var i = index
        while true {
            let range = engine.embeds.all[i].range
            let p: Int
            if endsInTerminator(range) {
                p = range.end
            } else if range.end < storage.length, isTerminator(storage.character(at: range.end)) {
                p = storage.lineRange(storage.lineIndex(containing: range.end)).end
            } else {
                return nil
            }
            guard let j = embedIndex(trapping: p), j > i else { return p }
            i = j
        }
    }

    /// `offset`, or the nearest place beside the embed it's inside.
    private func legalCaretOffset(_ position: Int, forward: Bool = true) -> Int {
        guard let i = embedIndex(trapping: position) else { return position }
        let after = offset(after: i)
        let before = offset(before: i)
        return (forward ? after ?? before : before ?? after) ?? position
    }

    /// Every cursor moved out of the embeds: carets to beside them, and
    /// selections grown to take in the whole of any embed they reach into.
    /// `forward` is the direction the cursors were moving.
    private func avoidingEmbeds(_ set: SelectionSet, forward: Bool) -> SelectionSet {
        guard !engine.embeds.isEmpty else { return set }
        let fixed = set.all.map { avoidingEmbeds($0, forward: forward) }
        guard fixed != set.all else { return set }
        return SelectionSet(fixed, primary: set.primaryIndex)
    }

    private func avoidingEmbeds(_ cursor: Selection, forward: Bool) -> Selection {
        var out = cursor
        if !cursor.isCaret {
            let embeds = engine.embeds
            // The head moves with the user, in the direction they're going.
            if let i = embeds.index(containing: out.head), embeds.all[i].range.location < out.head {
                out.head = forward ? embeds.all[i].range.end : embeds.all[i].range.location
            }
            // A selection ending right before an embed would let typing join text
            // onto the embed's first line, so it takes in the embed or stops
            // short of the line break before it.
            if out.head > out.anchor, let i = embeds.index(containing: out.head),
                embeds.all[i].range.location == out.head, out.head > 0
            {
                if forward {
                    var j = i
                    while j + 1 < embeds.all.count,
                        embeds.all[j + 1].range.location == embeds.all[j].range.end
                    {
                        j += 1
                    }
                    out.head = embeds.all[j].range.end
                } else {
                    out.head = max(out.anchor, offset(before: i) ?? out.anchor)
                }
            }
            // The anchor only ever grows the selection.
            if let i = embeds.index(containing: out.anchor),
                embeds.all[i].range.location < out.anchor
            {
                out.anchor =
                    out.anchor < out.head ? embeds.all[i].range.location : embeds.all[i].range.end
            }
            if !out.isCaret { return out }
        }
        guard embedIndex(trapping: out.head) != nil else { return out }
        let target = legalCaretOffset(out.head, forward: forward)
        out.anchor = target
        out.head = target
        out.affinity = .downstream
        return out
    }

    /// The embeds `range` reaches into, counting the line break before each
    /// embed as part of it: deleting that would join a line onto the embed.
    private func embedsTouched(by range: NSRange) -> [NSRange] {
        let embeds = engine.embeds
        guard !embeds.isEmpty, range.length > 0 else { return [] }
        var i = max(0, embeds.firstIndex(startingAtOrAfter: range.location) - 1)
        var touched: [NSRange] = []
        while i < embeds.all.count {
            let embed = embeds.all[i].range
            let zoneStart = embed.location > 0 ? embed.location - 1 : embed.location
            if zoneStart >= range.end { break }
            if embed.end > range.location { touched.append(embed) }
            i += 1
        }
        return touched
    }

    /// `range` grown to cover every embed it reaches into.
    private func coveringEmbeds(_ range: NSRange) -> NSRange {
        var lo = range.location
        var hi = range.end
        for embed in embedsTouched(by: range) {
            lo = min(lo, embed.location)
            hi = max(hi, embed.end)
        }
        return NSRange(location: lo, length: hi - lo)
    }

    /// Extra space added to every row, split evenly above and below the text.
    /// Rows stay a uniform height, which the layout engine depends on.
    public var lineSpacing: CGFloat = 0 {
        didSet {
            guard lineSpacing != oldValue else { return }
            engine.extraLineSpacing = lineSpacing
            layoutDidChange()
            updateCaret()
        }
    }

    /// False makes the text read-only to the user. Typing, editing commands, cut,
    /// paste, undo, redo, drops, and replace do nothing, and no caret is drawn, as
    /// in a non-editable `NSTextView`. Selecting, copying, and find still work.
    /// `loadText` and `replaceCharacters` still change the text, for the host.
    public var isEditable = true {
        didSet {
            guard isEditable != oldValue else { return }
            endTypingGroup()
            updateCaret()
            onEditableChange?()
        }
    }

    /// Lets `EditorPane` hide the find bar's replace controls.
    var onEditableChange: (() -> Void)?

    /// Fires once after every change to the text.
    public var onChange: (() -> Void)?

    /// Called after an edit, just before `onChange`, with where each replacement
    /// now sits in the text, in order. A deletion leaves an empty range. For a
    /// host that keeps something in step with the text and can't afford to
    /// rescan all of it on every change. `loadText` doesn't call it.
    public var onEdits: (([NSRange]) -> Void)?

    /// Fires whenever the cursors change, including when an edit moves them and
    /// when `loadText` resets them.
    public var onSelectionChange: (() -> Void)?

    /// Sees every key-bound command before it runs. Return true to swallow it.
    /// Commands run through `execute(_:)` directly are not offered.
    public var commandInterceptor: ((EditorCommand) -> Bool)?

    /// Escape with a single cursor, which has nothing to collapse. Return true to
    /// consume the key; otherwise it goes up the responder chain as before.
    public var onEscape: (() -> Bool)?

    /// A ⌘-click on a clickable decoration, with its document range. The click
    /// doesn't move the caret. ⌘-clicks anywhere else place the caret as usual.
    public var onDecorationClick: ((NSRange) -> Void)?

    /// Called with `hoveredDecorationRange` each time it changes.
    public var onHoveredDecorationChange: ((NSRange?) -> Void)?

    /// The clickable decoration under the mouse while ⌘ is held, as a document
    /// range, or nil. It's drawn underlined. Moving the mouse, pressing or
    /// releasing ⌘, scrolling, editing, and the window losing key all update it.
    public private(set) var hoveredDecorationRange: NSRange? {
        didSet {
            guard hoveredDecorationRange != oldValue else { return }
            needsDisplay = true
            onHoveredDecorationChange?(hoveredDecorationRange)
        }
    }

    /// Tracks the mouse while a decoration is clickable, for the ⌘-hover pointing hand.
    private var hoverTrackingArea: NSTrackingArea?

    // MARK: - Layout

    private lazy var engine = TextLayoutEngine(
        storage: storage,
        font: font,
        wrapWidth: wrapWidth,
        tabWidthInSpaces: tabWidthInSpaces,
        topInset: textInsets.top,
        bottomInset: textInsets.bottom
    )

    private var wrapWidth: CGFloat { max(1, bounds.width - textInsets.left - textInsets.right) }

    private func layoutDidChange() {
        invalidateIntrinsicContentSize()
        syncFrameHeight()
        layoutEmbedViews()
        needsDisplay = true
    }

    private func syncFrameHeight() {
        let target = targetFrameHeight
        if abs(frame.height - target) > 0.5 {
            super.setFrameSize(NSSize(width: frame.width, height: target))
        }
    }

    private var targetFrameHeight: CGFloat {
        let needed = engine.totalHeight
        let minHeight = enclosingScrollView?.contentSize.height ?? 0
        return max(needed, minHeight)
    }

    public override var intrinsicContentSize: NSSize {
        return NSSize(width: NSView.noIntrinsicMetric, height: targetFrameHeight)
    }

    // MARK: - Init

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        registerForDraggedTypes([.fileURL] + Self.interceptedDragTypes)
    }
    public required init?(coder: NSCoder) { fatalError() }

    deinit {
        typingGroupTimer?.invalidate()
        NotificationCenter.default.removeObserver(self)
    }

    public override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        for name in [NSView.frameDidChangeNotification, NSView.boundsDidChangeNotification] {
            NotificationCenter.default.removeObserver(self, name: name, object: nil)
        }
        if let clip = enclosingScrollView?.contentView {
            clip.postsFrameChangedNotifications = true
            clip.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(scrollClipFrameChanged(_:)),
                name: NSView.frameDidChangeNotification,
                object: clip
            )
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(scrolled(_:)),
                name: NSView.boundsDidChangeNotification,
                object: clip
            )
            syncFrameHeight()
        }
    }

    @objc private func scrollClipFrameChanged(_ note: Notification) { syncFrameHeight() }

    /// Scrolling moves the text under a still mouse.
    @objc private func scrolled(_ note: Notification) {
        guard let window, hoveredDecorationRange != nil || NSEvent.modifierFlags.contains(.command)
        else { return }
        updateHoverCursor(
            modifiers: NSEvent.modifierFlags,
            locationInWindow: window.mouseLocationOutsideOfEventStream
        )
    }

    public override var isFlipped: Bool { true }
    public override var acceptsFirstResponder: Bool { true }

    public override func resetCursorRects() { addCursorRect(bounds, cursor: .iBeam) }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area = hoverTrackingArea {
            removeTrackingArea(area)
            hoverTrackingArea = nil
        }
        guard engine.decorations.hasClickable else { return }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    public override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        updateHoverCursor(modifiers: event.modifierFlags, locationInWindow: event.locationInWindow)
    }

    public override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        hoveredDecorationRange = nil
    }

    public override func flagsChanged(with event: NSEvent) {
        super.flagsChanged(with: event)
        guard let window else { return }
        updateHoverCursor(
            modifiers: event.modifierFlags,
            locationInWindow: window.mouseLocationOutsideOfEventStream
        )
    }

    /// Sets `hoveredDecorationRange` and the cursor. Costs one row lookup and one
    /// search of the decorations, and only while ⌘ is held.
    private func updateHoverCursor(modifiers: NSEvent.ModifierFlags, locationInWindow: CGPoint) {
        guard engine.decorations.hasClickable else { return }
        let point = convert(locationInWindow, from: nil)
        guard visibleRect.contains(point) else {
            // Outside the text, whatever is under the mouse owns the cursor.
            hoveredDecorationRange = nil
            return
        }
        let wasHovering = hoveredDecorationRange != nil
        hoveredDecorationRange = clickableRange(at: point, modifiers: modifiers)
        if hoveredDecorationRange != nil {
            NSCursor.pointingHand.set()
        } else if wasHovering {
            NSCursor.iBeam.set()
        }
    }

    /// The cursor the editor shows at `point`, in its own coordinates, with
    /// `modifiers` held: the pointing hand over a clickable decoration while ⌘ is
    /// down, and the I-beam otherwise. For hosts that set the cursor themselves.
    public func cursor(at point: CGPoint, modifiers: NSEvent.ModifierFlags) -> NSCursor {
        clickableRange(at: point, modifiers: modifiers) == nil ? .iBeam : .pointingHand
    }

    /// The clickable decoration at `point` while `modifiers` include ⌘.
    private func clickableRange(at point: CGPoint, modifiers: NSEvent.ModifierFlags) -> NSRange? {
        guard engine.decorations.hasClickable, modifiers.contains(.command),
            let index = charIndexUnder(point)
        else { return nil }
        return clickableRange(at: index)
    }

    /// The offset of the character drawn under `point`, or nil when no character
    /// is: past the end of a row, below the last row, or in the insets. Unlike
    /// `charIndexAndAffinity`, nothing is clamped to the nearest caret position,
    /// which would put every point below the text on the document's last offset.
    private func charIndexUnder(_ point: CGPoint) -> Int? {
        guard engine.visualLineCount > 0 else { return nil }
        let row = engine.visualLine(at: engine.visualIndex(forY: point.y))
        guard point.y >= row.topY, point.y < row.topY + row.height,
            !engine.isEmbedLine(row.logicalLine)
        else { return nil }
        let x = point.x - textInsets.left
        guard x >= 0, x < engine.width(ofRow: row) else { return nil }
        // The nearest caret position is the character's start or end, whichever
        // `x` is closer to.
        let nearest = engine.charIndex(atX: x, inRow: row)
        let index = engine.xOffset(ofCharIndex: nearest, inRow: row) > x ? nearest - 1 : nearest
        guard index >= row.contentRange.location, index < row.contentEnd else { return nil }
        return index
    }

    /// Whether the character at document offset `index` is inside a clickable
    /// decoration.
    func isClickable(at index: Int) -> Bool { clickableRange(at: index) != nil }

    /// The document range of the clickable decoration containing the character
    /// at offset `index`.
    func clickableRange(at index: Int) -> NSRange? {
        engine.decorations.spans(touching: NSRange(location: index, length: 0))
            .first { $0.isClickable && NSLocationInRange(index, $0.range) }?.range
    }

    public override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = newSize.width != frame.width
        super.setFrameSize(newSize)
        if widthChanged {
            engine.wrapWidth = wrapWidth
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
        syncFrameHeight()
        if widthChanged { layoutEmbedViews() }
    }

    // MARK: - Public accessors

    public var text: String { storage.string }

    /// Part of the text. Unlike `text`, costs only what it returns.
    public func substring(with range: NSRange) -> String { storage.substring(range) }

    /// The whole line holding `offset`, terminator included.
    public func lineRange(containing offset: Int) -> NSRange {
        storage.lineRange(storage.lineIndex(containing: offset))
    }
    public var selectionRange: NSRange { primary.range }
    public var hasSelection: Bool { selections.hasRange }
    public var caret: Int { primary.head }
    public var caretAffinity: Affinity { primary.affinity }
    public var textLength: Int { storage.length }

    /// Every cursor's range, sorted.
    public var selectionRanges: [NSRange] { selections.ranges }
    public var cursorCount: Int { selections.count }

    /// The selected text. Cheaper than slicing `text`, which materialises the
    /// whole document. With several cursors this is what the clipboard gets:
    /// one line per cursor, in document order, which is what lets a copy from N
    /// cursors paste back into N cursors.
    public var selectedText: String {
        guard selections.isMultiple else { return storage.substring(primary.range) }
        return selections.all.map { storage.substring($0.range) }.joined(separator: "\n")
    }

    /// Rows the document occupies once soft wrapping is taken into account.
    public var visualRowCount: Int { engine.visualLineCount }

    /// True when the document is empty or holds only whitespace. Linear in the
    /// document — see `TextStorage.isWhitespaceOnly`.
    public var isWhitespaceOnly: Bool { storage.isWhitespaceOnly }

    // MARK: - Caret

    private lazy var carets = CaretLayers(view: self, color: theme.caret)

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        carets.appearanceDidChange()
    }

    /// Re-positions the caret layers and restarts their pulse, so every caret
    /// is fully visible immediately after motion, typing or a focus change.
    ///
    /// A cursor with a selection gets no caret, following TextEdit; with several
    /// cursors that rule applies to each one separately.
    private func updateCaret() {
        let active =
            isEditable && window?.isKeyWindow == true && window?.firstResponder === self
        carets.show(at: active ? visibleCaretRects() : [])
    }

    /// Caret rectangles for the cursors on screen, in document order.
    private func visibleCaretRects() -> [CGRect] {
        guard engine.visualLineCount > 0 else { return [] }
        // A view with no scroll view around it (or one that has not been laid
        // out yet) has an empty visible rect; its own bounds is the viewport.
        let viewport = visibleRect.isEmpty ? bounds : visibleRect
        let rows = engine.visualRange(intersecting: viewport)
        guard !rows.isEmpty else { return [] }
        var rects: [CGRect] = []
        for i in selections.indices(intersecting: charSpan(ofRows: rows)) {
            let cursor = selections.all[i]
            guard cursor.isCaret else { continue }
            guard let rect = caretRect(atCharIndex: cursor.head, affinity: cursor.affinity)
            else { continue }
            rects.append(rect)
        }
        return rects
    }

    // MARK: - Drawing

    public override func draw(_ dirtyRect: NSRect) {
        theme.background.setFill()
        dirtyRect.fill()

        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        // Paint every row of `dirtyRect`, including rows outside the viewport.
        // AppKit renders rows nobody is looking at yet — the region a scroll is
        // heading into, and whatever `cacheDisplay` asks for — then keeps the
        // result. Skipping them leaves blank bands that come back only when
        // something else invalidates the view.
        //
        // Still bounded by the viewport, not the document: the work below is
        // proportional to the rows in `dirtyRect`, and AppKit hands an onscreen
        // view a dirty rect no bigger than its backing store. Marking the whole
        // view dirty on a document 475,000pt tall asks for one viewport.
        let rows = engine.visualRange(intersecting: dirtyRect)
        guard !rows.isEmpty else { return }

        // Rows under an embed's view show the view instead of text. A selection
        // still shows through it, except while the embed has focus, when it's
        // the embed's own selection that matters.
        var embedRows: Set<Int> = []
        var focusedRows: Set<Int> = []
        if !engine.embeds.isEmpty {
            for v in rows where engine.isEmbedLine(engine.visualLine(at: v).logicalLine) {
                embedRows.insert(v)
            }
            if let focused = focusedEmbedIndex {
                let focusedRange = engine.rows(ofEmbed: focused)
                focusedRows = embedRows.filter { focusedRange.contains($0) }
            }
        }
        // An embed with extra rows has no text on them for a selection to
        // follow, so a selected one is filled whole rather than row by row.
        var tallRows: Set<Int> = []
        var tallFills: [CGRect] = []
        if !embedRows.isEmpty {
            let span = charSpan(ofRows: rows)
            let embeds = engine.embeds
            var i = max(0, embeds.firstIndex(startingAtOrAfter: span.location) - 1)
            while i < embeds.all.count, embeds.all[i].range.location <= span.end {
                defer { i += 1 }
                guard embeds.all[i].extraRows > 0 else { continue }
                let embedRowRange = engine.rows(ofEmbed: i)
                for v in embedRowRange.clamped(to: rows) { tallRows.insert(v) }
                let range = embeds.all[i].range
                let selected = selections.indices(intersecting: range).contains {
                    let r = selections.all[$0].range
                    return r.location <= range.location && r.end >= range.end
                }
                guard selected, !focusedRows.contains(embedRowRange.lowerBound) else { continue }
                var rect = embedFrame(i)
                rect.origin.x = textInsets.left
                rect.size.width = bounds.width - textInsets.left - textInsets.right
                tallFills.append(backingAlignedRect(rect, options: .alignAllEdgesNearest))
            }
        }

        if !search.matches.isEmpty {
            for i in search.indices(intersecting: charSpan(ofRows: rows)) {
                let color: NSColor =
                    (i == search.currentIndex) ? theme.currentFindMatch : theme.findMatch
                color.setFill()
                for rect in rowRects(for: search.matches[i], rows: rows, skipping: embedRows) {
                    rect.fill()
                }
            }
        }

        if selections.hasRange {
            let selColor: NSColor =
                (window?.isKeyWindow ?? false) ? theme.selection : theme.inactiveSelection
            selColor.setFill()
            // Only the cursors that reach these rows, found by binary search, so
            // the fill stays proportional to the rect being painted rather than
            // to the number of cursors in the document.
            for i in selections.indices(intersecting: charSpan(ofRows: rows)) {
                for rect in rowRects(
                    for: selections.all[i].range,
                    rows: rows,
                    skipping: focusedRows.union(tallRows)
                ) {
                    rect.fill()
                }
            }
            for rect in tallFills { rect.fill() }
        }

        ctx.saveGState()
        ctx.textMatrix = .identity
        for v in rows where !embedRows.contains(v) {
            let row = engine.visualLine(at: v)
            ctx.saveGState()
            ctx.translateBy(x: textInsets.left, y: row.baselineY)
            ctx.scaleBy(x: 1, y: -1)
            ctx.textPosition = .zero
            CTLineDraw(engine.ctLine(at: v), ctx)
            ctx.restoreGState()
        }
        ctx.restoreGState()

        drawHoverUnderline(rows: rows, skipping: embedRows)
        updateCaret()
    }

    /// Underlines `hoveredDecorationRange`, each stretch in the colour its text is
    /// drawn in, the way an underlined link looks in a browser.
    private func drawHoverUnderline(rows: Range<Int>, skipping hidden: Set<Int> = []) {
        guard let range = hoveredDecorationRange else { return }
        let colored = engine.decorations.spans(touching: range).filter { $0.color != nil }
        var cuts: Set<Int> = [range.location, range.end]
        for span in colored {
            for cut in [span.range.location, span.range.end]
            where cut > range.location && cut < range.end {
                cuts.insert(cut)
            }
        }
        let sorted = cuts.sorted()
        for (start, end) in zip(sorted, sorted.dropFirst()) {
            // Spans starting later paint over earlier ones, as in the text.
            let color = colored.last { $0.range.location <= start && start < $0.range.end }?.color
            (color ?? theme.text).setFill()
            let span = NSRange(location: start, length: end - start)
            for rect in underlineRects(for: span, rows: rows, skipping: hidden) {
                rect.fill()
            }
        }
    }

    /// One underline per row `range` covers, under the glyphs only.
    private func underlineRects(
        for range: NSRange,
        rows: Range<Int>,
        skipping hidden: Set<Int> = []
    ) -> [CGRect] {
        let thickness = max(1, font.underlineThickness)
        var rects: [CGRect] = []
        for v in rows where !hidden.contains(v) {
            let row = engine.visualLine(at: v)
            let start = max(range.location, row.range.location)
            let end = min(range.end, row.contentEnd)
            guard end > start else { continue }
            let x1 = engine.xOffset(ofCharIndex: start, inRow: row)
            let x2 = engine.xOffset(ofCharIndex: end, inRow: row)
            // `underlinePosition` is below the baseline, so negative.
            let rect = CGRect(
                x: textInsets.left + x1,
                y: row.baselineY - font.underlinePosition - thickness / 2,
                width: x2 - x1,
                height: thickness
            )
            rects.append(backingAlignedRect(rect, options: .alignAllEdgesNearest))
        }
        return rects
    }

    public var caretRect: CGRect? {
        caretRect(atCharIndex: primary.head, affinity: primary.affinity)
    }

    /// The document offsets `rows` covers.
    private func charSpan(ofRows rows: Range<Int>) -> NSRange {
        guard !rows.isEmpty else { return NSRange(location: 0, length: 0) }
        let first = engine.visualLine(at: rows.lowerBound)
        let last = engine.visualLine(at: rows.upperBound - 1)
        let lo = first.range.location
        let hi = last.range.end
        return NSRange(location: lo, length: hi - lo)
    }

    /// Where a caret at `index` is drawn, in this view's (flipped) coordinates.
    /// It spans the text's height, not the extra `lineSpacing` around it.
    public func caretRect(atCharIndex index: Int, affinity: Affinity = .downstream) -> CGRect? {
        guard engine.visualLineCount > 0 else { return nil }
        let v = engine.visualIndex(forCharIndex: index, affinity: affinity)
        let row = engine.visualLine(at: v)
        let x = engine.caretX(ofCharIndex: index, affinity: affinity, inRow: row)
        return CGRect(
            x: textInsets.left + x,
            y: row.topY + lineSpacing / 2,
            width: 2,
            height: row.height - lineSpacing
        )
    }

    /// Fill rectangles for `range`, restricted to the rows being painted and
    /// leaving out the rows in `hidden`.
    func rowRects(for range: NSRange, rows: Range<Int>, skipping hidden: Set<Int> = []) -> [CGRect]
    {
        guard range.length > 0 else { return [] }
        let start = range.location
        let end = range.end
        var rects: [CGRect] = []
        for v in rows where !hidden.contains(v) {
            let row = engine.visualLine(at: v)
            let rowStart = row.range.location
            let rowEnd = row.range.end
            let contentEnd = row.contentEnd
            if rowEnd <= start || rowStart > end { continue }
            if row.range.length == 0 && rowStart == end { continue }
            let x1 = engine.xOffset(ofCharIndex: max(start, rowStart), inRow: row)
            var x2 = engine.xOffset(ofCharIndex: min(end, rowEnd), inRow: row)
            if end > contentEnd {
                // The selection runs past the row's glyphs, so it takes in either a line
                // break or a soft wrap. Match TextEdit and fill to the right edge of the
                // text container rather than hugging the text. An empty line in the middle
                // of a selection has no glyphs at all, and this is the only thing that
                // draws it.
                x2 = max(x2, bounds.width - textInsets.left - textInsets.right)
            }
            if x2 <= x1 { continue }
            // Snap to the backing pixel grid so vertically adjacent rects share an exact
            // edge. Otherwise fractional line heights leave anti-aliased seams (faint white
            // strips) between lines of a multi-line selection.
            let rect = CGRect(
                x: textInsets.left + x1,
                y: row.topY,
                width: x2 - x1,
                height: row.height
            )
            rects.append(backingAlignedRect(rect, options: .alignAllEdgesNearest))
        }
        return rects
    }

    // MARK: - Editing (with coalesced undo)

    public func replaceCharacters(
        in range: NSRange,
        with replacement: String,
        coalescable: Bool = false
    ) {
        replaceCharacters(
            in: [Edit(range: range, replacement: replacement)],
            coalescable: coalescable
        )
    }

    /// The single entry point for changing the text.
    ///
    /// The whole batch is one undo step, named `actionName` if given and after
    /// what the edits do otherwise. It registers a single inverse operation
    /// covering every edit, hands the layout engine one line range per edit,
    /// keeps the search index in step, and fires `onChange` once at the end.
    /// Afterwards each cursor is a caret just past what its own edit inserted;
    /// see `EditBatch` for how overlapping edits combine.
    public func replaceCharacters(
        in edits: [Edit],
        primary: Int = 0,
        actionName: String? = nil,
        coalescable: Bool = false
    ) {
        let batch = EditBatch(edits, primary: primary, documentLength: storage.length)
        // Bailing keeps a keystroke that changes nothing from pushing an empty
        // step onto the undo stack.
        guard !batch.isNoOp else { return }

        if !coalescable { endTypingGroup() }

        if let undo = undoManager {
            // The editor owns undo grouping: multi-edit commands open their own
            // group, and any other edit gets one group per call here. Without
            // this, registration relies on the window undo manager's per-event
            // grouping — and throws under the tests' groupsByEvent = false
            // manager, where no group is ever opened implicitly. A named edit
            // always gets a group of its own, so the name covers exactly it.
            let opensGroup = undo.groupingLevel == 0 || actionName != nil
            if opensGroup { undo.beginUndoGrouping() }
            defer { if opensGroup { undo.endUndoGrouping() } }
            // Undo and redo select what they put back, which is where TextEdit
            // leaves the selection: the replaced text sits where it is now once
            // the inverse has run. Text that was only removed restores nothing,
            // so that cursor collapses to a caret at the removal point.
            let inverse = batch.inverse(in: storage)
            let restored = batch.edits.map(\.range)
            undo.registerUndo(withTarget: self) { target in
                target.replaceCharacters(in: inverse, primary: batch.primary)
                target.setSelections(restored, primary: batch.primary)
            }
            undo.setActionName(actionName ?? batch.defaultActionName)
        }

        let carets = batch.caretsAfter.map { Selection.caret(at: $0) }
        for edit in batch.edits.reversed() {
            let result = storage.replace(edit.range, with: edit.replacement)
            engine.applyEdit(result, replacing: edit.range)
            searchDidReplace(edit.range, withLength: edit.replacement.utf16.count)
        }

        // The edits may have dropped the last clickable span.
        if hoverTrackingArea != nil, !engine.decorations.hasClickable { updateTrackingAreas() }
        selections = SelectionSet(carets, primary: batch.primary)
        hoveredDecorationRange = nil
        layoutDidChange()
        updateCaret()
        scrollCaretIntoView()
        if let onEdits {
            onEdits(
                zip(batch.edits, batch.caretsAfter).map { edit, end in
                    let length = edit.replacement.utf16.count
                    return NSRange(location: end - length, length: length)
                }
            )
        }
        onChange?()
    }

    /// Runs one edit per cursor as a single undo step. Cursors with nothing to do
    /// return a no-op edit rather than dropping out, so they survive the batch.
    private func editEachCursor(coalescable: Bool = false, _ editFor: (Selection) -> Edit) {
        replaceCharacters(
            in: selections.all.map(editFor),
            primary: selections.primaryIndex,
            coalescable: coalescable
        )
    }

    private func insertText(_ str: String) {
        // Only a lone printable character typed at bare carets coalesces into
        // the running undo group, exactly as with one cursor.
        let isSingleChar =
            !selections.hasRange && str.utf16.count == 1
            && str.unicodeScalars.first.map { $0.value >= 0x20 && $0.value != 0x09 } == true
        if isSingleChar { extendTypingGroup() }
        editEachCursor(coalescable: isSingleChar) {
            Edit(range: $0.range, replacement: str)
        }
    }

    /// ⌘↩. TextEdit has no such command, so this follows VSCode: each cursor
    /// gets a newline at the end of the logical line its head is on and becomes
    /// a caret on the new empty line, dropping any selection.
    private func insertLineBelow() {
        editEachCursor { cursor in
            let line = storage.lineIndex(containing: cursor.head)
            let end = storage.contentRange(ofLine: line).end
            return Edit(range: NSRange(location: end, length: 0), replacement: "\n")
        }
    }

    /// Deletes at every cursor: its selection if it has one, else the range
    /// `rangeAtCaret` picks around its caret, or nothing when that is nil.
    private func deleteAtEachCursor(_ rangeAtCaret: (Selection) -> NSRange?) {
        // Ended here rather than left to `replaceCharacters`, which returns
        // early when no cursor has anything to delete.
        endTypingGroup()
        // A lone caret's first delete into an embed selects it, the way a pasted
        // image goes in Notes; the next one deletes it. Several cursors take the
        // whole embed at once.
        if !engine.embeds.isEmpty, !selections.isMultiple, primary.isCaret,
            let range = rangeAtCaret(primary), let embed = embedsTouched(by: range).first,
            !(range.location <= embed.location && range.end >= embed.end)
        {
            setSelection(embed)
            return
        }
        editEachCursor { cursor in
            guard cursor.isCaret else { return Edit(range: cursor.range, replacement: "") }
            guard let range = rangeAtCaret(cursor) else { return .noOp(at: cursor.head) }
            return Edit(range: coveringEmbeds(range), replacement: "")
        }
    }

    private func deleteBackward() {
        deleteAtEachCursor { cursor in
            guard cursor.head > 0 else { return nil }
            return NSRange(storage.index(before: cursor.head)..<cursor.head)
        }
    }

    private func deleteForward() {
        deleteAtEachCursor { cursor in
            guard cursor.head < storage.length else { return nil }
            return NSRange(cursor.head..<storage.index(after: cursor.head))
        }
    }

    private func deleteByWord(_ direction: Int) {
        deleteAtEachCursor { deleteWordRange(in: storage, from: $0.head, direction: direction) }
    }

    /// ⌘⌫. Clears the line back to its start, and on a line that is already
    /// empty joins it to the line above instead.
    ///
    /// `isRepeat` is the key's autorepeat flag, and it gates only the join.
    /// Holding the key on a line with text should empty that line and stop
    /// there; without the gate the same held press would go on to eat the
    /// lines above it.
    private func deleteToLineStart(isRepeat: Bool) {
        deleteAtEachCursor { cursor in
            let v = engine.visualIndex(forCharIndex: cursor.head, affinity: cursor.affinity)
            let rowStart = engine.visualLine(at: v).range.location
            if rowStart < cursor.head { return NSRange(rowStart..<cursor.head) }
            guard !isRepeat, cursor.head > 0, isOnAnEmptyLine(cursor.head) else { return nil }
            return NSRange(storage.index(before: cursor.head)..<cursor.head)
        }
    }

    /// True when the logical line holding `position` has nothing but a terminator.
    private func isOnAnEmptyLine(_ position: Int) -> Bool {
        storage.contentRange(ofLine: storage.lineIndex(containing: position)).length == 0
    }

    // MARK: - Typing coalescing

    private var typingGroupActive = false
    private var typingGroupTimer: Timer?
    private let typingGroupIdleTimeout: TimeInterval = 0.5

    /// Keeps the current run of typing inside one undo group, so a burst of
    /// keystrokes undoes as a unit. Each call restarts an idle timer; pausing
    /// longer than `typingGroupIdleTimeout` closes the group.
    private func extendTypingGroup() {
        if !typingGroupActive {
            undoManager?.beginUndoGrouping()
            typingGroupActive = true
        }
        typingGroupTimer?.invalidate()
        let t = Timer.scheduledTimer(withTimeInterval: typingGroupIdleTimeout, repeats: false) {
            [weak self] _ in self?.endTypingGroup()
        }
        RunLoop.current.add(t, forMode: .common)
        typingGroupTimer = t
    }

    /// Closes the open typing group, if any. Everything that isn't plain typing
    /// — delete, paste, caret moves, find/replace, indent — calls this first so
    /// it lands in its own undo step.
    private func endTypingGroup() {
        guard typingGroupActive else { return }
        typingGroupTimer?.invalidate()
        typingGroupTimer = nil
        undoManager?.endUndoGrouping()
        typingGroupActive = false
    }

    // MARK: - Caret movement

    /// Collapses to one cursor at `range`. Setting the selection outright — a
    /// click, Select All, a find hit — is how the editor gets back to a single
    /// cursor.
    public func setSelection(_ range: NSRange, affinity: Affinity = .downstream) {
        endTypingGroup()
        selections = SelectionSet(Selection(range, affinity: affinity).clamped(to: textLength))
        afterSelectionChange()
    }

    /// Replaces every cursor. Ranges may arrive in any order and may overlap;
    /// they come back sorted and merged.
    public func setSelections(_ ranges: [NSRange], primary: Int = 0) {
        endTypingGroup()
        selections = SelectionSet(ranges.map { Selection($0) }, primary: primary)
            .clamped(to: textLength)
        afterSelectionChange()
    }

    /// Collapses to one cursor. When `extending`, it keeps the primary cursor's
    /// anchor and drops the secondaries, the way a shift-click does.
    public func setCaret(
        _ position: Int,
        extending: Bool = false,
        affinity: Affinity = .downstream
    ) {
        endTypingGroup()
        selections = SelectionSet(
            placingCaret(primary, at: position, extending: extending, affinity: affinity)
        )
        afterSelectionChange()
    }

    /// Runs a motion on every cursor at once. Cursors that run into each other
    /// merge, which is what `SelectionSet` does on the way back in.
    private func moveCursors(_ transform: (Selection) -> Selection) {
        endTypingGroup()
        let moved = selections.mapped(transform)
        if enterEmbed(from: selections, to: moved) { return }
        selections = moved
        afterSelectionChange()
    }

    /// A lone caret moving into an embed hands it to the host instead of moving.
    /// Returns whether it did.
    private func enterEmbed(from old: SelectionSet, to new: SelectionSet) -> Bool {
        guard let onEnterEmbed, !old.isMultiple, !new.isMultiple, new.primary.isCaret,
            let i = embedIndex(trapping: new.primary.head)
        else { return false }
        let forward = new.primary.head >= old.primary.head
        let x = new.primary.preferredX.map { $0 + textInsets.left }
        onEnterEmbed(engine.embeds.all[i].view, forward ? .top : .bottom, x)
        return true
    }

    private func afterSelectionChange() {
        updateCaret()
        scrollCaretIntoView()
        needsDisplay = true
    }

    private func placingCaret(
        _ cursor: Selection,
        at position: Int,
        extending: Bool,
        affinity: Affinity = .downstream
    ) -> Selection {
        var out = cursor
        let p = max(0, min(textLength, position))
        if extending {
            out.head = p
        } else {
            out.anchor = p
            out.head = p
        }
        out.affinity = affinity
        out.preferredX = nil
        return out
    }

    /// An unshifted left or right on a selection collapses it to its edge in
    /// that direction instead of moving. Nil for anything else.
    private func collapsingSelection(
        _ cursor: Selection,
        toward delta: Int,
        extending: Bool
    ) -> Selection? {
        guard !cursor.isCaret && !extending else { return nil }
        return placingCaret(cursor, at: delta > 0 ? cursor.high : cursor.low, extending: false)
    }

    private func moveHorizontal(_ delta: Int, extending: Bool) {
        moveCursors { cursor in
            if let collapsed = collapsingSelection(cursor, toward: delta, extending: extending) {
                return collapsed
            }
            // A soft-wrap boundary is two visual caret positions at one offset:
            // the end of the wrapped line (upstream) and the start of the next
            // (downstream). Arrowing across the boundary visits both — the caret
            // flips between them before it crosses a character — so left/right
            // sequences are exact inverses. Shift-extension skips the flip: every
            // press should change the selection.
            if !extending && engine.isSoftWrapBoundary(cursor.head) {
                if delta < 0 && cursor.affinity == .downstream {
                    return placingCaret(
                        cursor,
                        at: cursor.head,
                        extending: false,
                        affinity: .upstream
                    )
                }
                if delta > 0 && cursor.affinity == .upstream {
                    return placingCaret(cursor, at: cursor.head, extending: false)
                }
            }
            var pos = cursor.head + delta
            if pos > 0 && pos < storage.length {
                let c = storage.character(at: pos)
                if (0xDC00...0xDFFF).contains(c) { pos += (delta > 0 ? 1 : -1) }
            }
            // Arriving at the boundary stops at the near visual position first:
            // moving right, the end of the wrapped line; moving left, the start
            // of the next (the downstream default).
            let affinity: Affinity =
                (delta > 0 && engine.isSoftWrapBoundary(pos)) ? .upstream : .downstream
            return placingCaret(cursor, at: pos, extending: extending, affinity: affinity)
        }
    }

    private func moveHorizontalByWord(_ delta: Int, extending: Bool) {
        moveCursors { cursor in
            if let collapsed = collapsingSelection(cursor, toward: delta, extending: extending) {
                return collapsed
            }
            let pos = wordBoundary(
                in: storage,
                from: cursor.head,
                direction: delta,
                multicursor: selections.count > 1
            )
            return placingCaret(cursor, at: pos, extending: extending)
        }
    }

    private func movePage(_ delta: Int, extending: Bool) {
        let visibleHeight = enclosingScrollView?.contentView.bounds.height ?? bounds.height
        let pageRows = max(1, Int(visibleHeight / max(1, engine.lineHeight)))
        moveToRow(offsetBy: delta * pageRows, extending: extending)
    }

    /// Moves every cursor `rowDelta` visual rows, keeping its column. Shared by
    /// the arrow keys and Page Up/Down, which differ only in how far they jump.
    private func moveToRow(offsetBy rowDelta: Int, extending: Bool) {
        let rowCount = engine.visualLineCount
        guard rowCount > 0 else { return }
        moveCursors { cursor in
            let v = engine.visualIndex(forCharIndex: cursor.head, affinity: cursor.affinity)
            let currentX = columnX(of: cursor, inRow: v)
            let targetIndex = v + rowDelta
            var newPos: Int
            var newAffinity: Affinity = .downstream
            if targetIndex < 0 {
                newPos = 0
            } else if targetIndex >= rowCount {
                newPos = textLength
            } else {
                (newPos, newAffinity) = position(atX: currentX, inRow: targetIndex)
            }
            var out = placingCaret(cursor, at: newPos, extending: extending, affinity: newAffinity)
            out.preferredX = currentX
            return out
        }
    }

    /// The column a cursor is in, in points: the one it has remembered across
    /// vertical motion if it has one, else where it actually sits.
    private func columnX(of cursor: Selection, inRow v: Int) -> CGFloat {
        if let px = cursor.preferredX { return px }
        return engine.caretX(
            ofCharIndex: cursor.head,
            affinity: cursor.affinity,
            inRow: engine.visualLine(at: v)
        )
    }

    /// Where column `x` lands on a row. A row too short to reach it clamps to
    /// its end; the caller keeps `x` as the remembered column regardless.
    private func position(atX x: CGFloat, inRow index: Int) -> (Int, Affinity) {
        let row = engine.visualLine(at: index)
        let pos = engine.charIndex(atX: x, inRow: row)
        return (pos, row.affinity(at: pos))
    }

    private func moveToVisualLineStart(extending: Bool) {
        guard engine.visualLineCount > 0 else { return }
        moveCursors { cursor in
            let v = engine.visualIndex(forCharIndex: cursor.head, affinity: cursor.affinity)
            return placingCaret(
                cursor,
                at: engine.visualLine(at: v).range.location,
                extending: extending
            )
        }
    }

    private func moveToVisualLineEnd(extending: Bool) {
        guard engine.visualLineCount > 0 else { return }
        moveCursors { cursor in
            let v = engine.visualIndex(forCharIndex: cursor.head, affinity: cursor.affinity)
            let row = engine.visualLine(at: v)
            return placingCaret(
                cursor,
                at: row.contentEnd,
                extending: extending,
                affinity: row.affinity(at: row.contentEnd)
            )
        }
    }

    private func moveToDocumentStart(extending: Bool) {
        moveCursors { placingCaret($0, at: 0, extending: extending) }
    }

    private func moveToDocumentEnd(extending: Bool) {
        moveCursors { placingCaret($0, at: textLength, extending: extending) }
    }

    private func scrollCaretIntoView() { scrollCursorIntoView(primary) }

    private func scrollCursorIntoView(_ cursor: Selection) {
        // Focus in an embed means the user is looking at the embed, not the caret.
        guard !embedHasFocus,
            let rect = caretRect(atCharIndex: cursor.head, affinity: cursor.affinity)
        else {
            return
        }
        let padded = CGRect(
            x: rect.minX - textInsets.left,
            y: rect.minY - textInsets.top,
            width: rect.width + textInsets.left + textInsets.right,
            height: rect.height + textInsets.top + textInsets.bottom
        )
        scrollToVisible(padded)
    }

    // MARK: - Multiple cursors

    /// ⌥⇧↑ / ⌥⇧↓. VSCode's Add Cursor Above/Below: every existing cursor spawns
    /// a copy on the adjacent row, and the copies that land where a cursor
    /// already is merge away. Holding the key therefore grows the block by one
    /// row a press from whichever end is moving.
    ///
    /// The copy inherits the source cursor's remembered column, so a run of rows
    /// too short to reach it does not drag the column left — the cursors past
    /// them line up again.
    private func addCursors(rowDelta: Int) {
        endTypingGroup()
        guard engine.visualLineCount > 0 else { return }
        let added = selections.all.compactMap { cursorOnAdjacentRow($0, rowDelta: rowDelta) }
        guard !added.isEmpty else { return }
        selections = selections.adding(added)
        updateCaret()
        // Follow the cursor that just appeared furthest out, not the primary:
        // the new one is what the user is watching for.
        if let outermost = rowDelta > 0 ? selections.all.last : selections.all.first {
            scrollCursorIntoView(outermost)
        }
        needsDisplay = true
    }

    /// A copy of `cursor` one row away, or nil when there is no such row. A
    /// cursor with a selection carries the whole selection across, VSCode-style.
    private func cursorOnAdjacentRow(_ cursor: Selection, rowDelta: Int) -> Selection? {
        let rowCount = engine.visualLineCount
        let sourceRow = engine.visualIndex(forCharIndex: cursor.head, affinity: cursor.affinity)
        let targetRow = sourceRow + rowDelta
        guard targetRow >= 0, targetRow < rowCount else { return nil }
        let x = columnX(of: cursor, inRow: sourceRow)
        let (headPos, headAffinity) = position(atX: x, inRow: targetRow)

        var out = cursor
        out.head = headPos
        out.affinity = headAffinity
        out.preferredX = x
        if cursor.isCaret {
            out.anchor = headPos
            return out
        }
        // The anchor has no remembered column of its own, so it re-measures from
        // where it sits. Only the head's column is carried across rows.
        let anchorSourceRow = engine.visualIndex(forCharIndex: cursor.anchor)
        let anchorTargetRow = anchorSourceRow + rowDelta
        guard anchorTargetRow >= 0, anchorTargetRow < rowCount else { return nil }
        let anchorX = engine.xOffset(
            ofCharIndex: cursor.anchor,
            inRow: engine.visualLine(at: anchorSourceRow)
        )
        out.anchor = position(atX: anchorX, inRow: anchorTargetRow).0
        return out
    }

    /// Escape. VSCode keeps the cursor the user started from.
    private func collapseCursors() {
        guard selections.isMultiple else { return }
        endTypingGroup()
        selections = selections.collapsedToPrimary()
        afterSelectionChange()
    }

    // MARK: - Line commands

    private var lineOperations: LineOperations {
        LineOperations(storage: storage, selections: selections)
    }

    private func indentSelection() { apply(lineOperations.indent(), actionName: "Indent") }
    private func outdentSelection() { apply(lineOperations.outdent(), actionName: "Outdent") }
    private func deleteLines() { apply(lineOperations.deleteLines(), actionName: "Delete Line") }

    /// Applies a line command's plan as one undo step. Nil means the command
    /// has nothing to do.
    private func apply(_ plan: LineEditPlan?, actionName: String) {
        guard let plan else { return }
        replaceCharacters(in: plan.edits, actionName: actionName)
        selections = plan.selections
        needsDisplay = true
    }

    // MARK: - Search

    private lazy var search = SearchIndex(storage: storage)

    public var searchQuery: String { search.query }
    public var searchMatches: [NSRange] { search.matches }
    public var currentMatchIndex: Int? { search.currentIndex }
    public var onSearchUpdate: (() -> Void)?

    public func setSearch(query: String) {
        search.setQuery(query)
        if let match = search.selectMatch(atOrAfter: caret) { setSelection(match) }
        onSearchUpdate?()
        needsDisplay = true
    }

    public func clearSearch() {
        search.clear()
        onSearchUpdate?()
        needsDisplay = true
    }

    public func findNext() { stepMatch(+1) }
    public func findPrevious() { stepMatch(-1) }

    private func stepMatch(_ delta: Int) {
        guard let match = search.step(by: delta) else { return }
        setSelection(match)
        onSearchUpdate?()
    }

    public func replaceCurrentMatch(with replacement: String) {
        guard isEditable, let current = search.currentMatch else { return }
        replaceCharacters(in: current, with: replacement)
        if let match = search.selectMatch(atOrAfter: caret) { setSelection(match) }
        onSearchUpdate?()
    }

    public func replaceAllMatches(with replacement: String) {
        let matches = search.matches
        guard isEditable, let first = matches.first, let last = matches.last else { return }

        // One replacement over the whole affected span. Replacing match by match
        // would re-run layout and the search index once per match.
        let span = NSRange(location: first.location, length: last.end - first.location)
        var rewritten = ""
        var cursor = span.location
        for match in matches {
            rewritten += storage.substring(
                NSRange(location: cursor, length: match.location - cursor)
            )
            rewritten += replacement
            cursor = match.end
        }
        replaceCharacters(
            in: [Edit(range: span, replacement: rewritten)],
            actionName: "Replace All"
        )

        // The edit already brought the index up to date; only the current
        // match moves, back to the first.
        search.selectMatch(atOrAfter: 0)
        onSearchUpdate?()
    }

    /// Keeps the search index in step with an edit `replaceCharacters` has just
    /// applied to `storage`.
    private func searchDidReplace(_ oldRange: NSRange, withLength newLength: Int) {
        guard !search.query.isEmpty else { return }
        search.didReplace(oldRange, withLength: newLength)
        onSearchUpdate?()
    }

    // MARK: - Command dispatch

    /// Runs `command`. `isRepeat` carries the originating key event's autorepeat
    /// flag, which a couple of commands need in order to stop rather than run on
    /// while the key is held.
    public func execute(_ command: EditorCommand, isRepeat: Bool = false) {
        if command.editsText && !isEditable { return }
        switch command {
        case .moveLeft(let ext): moveHorizontal(-1, extending: ext)
        case .moveRight(let ext): moveHorizontal(1, extending: ext)
        case .moveUp(let ext): moveToRow(offsetBy: -1, extending: ext)
        case .moveDown(let ext): moveToRow(offsetBy: 1, extending: ext)
        case .moveLeftByWord(let ext): moveHorizontalByWord(-1, extending: ext)
        case .moveRightByWord(let ext): moveHorizontalByWord(1, extending: ext)
        case .moveToLineStart(let ext): moveToVisualLineStart(extending: ext)
        case .moveToLineEnd(let ext): moveToVisualLineEnd(extending: ext)
        case .moveToDocumentStart(let ext): moveToDocumentStart(extending: ext)
        case .moveToDocumentEnd(let ext): moveToDocumentEnd(extending: ext)
        case .movePageUp(let ext): movePage(-1, extending: ext)
        case .movePageDown(let ext): movePage(1, extending: ext)
        case .insertNewline: insertText("\n")
        case .insertLineBelow: insertLineBelow()
        case .insertTab: insertText("\t")
        case .indentOrInsertTab: if hasSelection { indentSelection() } else { insertText("\t") }
        case .indent: indentSelection()
        case .outdent: outdentSelection()
        case .deleteBackward: deleteBackward()
        case .deleteForward: deleteForward()
        case .deleteBackwardByWord: deleteByWord(-1)
        case .deleteForwardByWord: deleteByWord(+1)
        case .deleteToLineStart: deleteToLineStart(isRepeat: isRepeat)
        case .deleteLine: deleteLines()
        case .findNext: findNext()
        case .findPrevious: findPrevious()
        case .addCursorAbove: addCursors(rowDelta: -1)
        case .addCursorBelow: addCursors(rowDelta: +1)
        case .collapseCursors: collapseCursors()
        }
    }

    // MARK: - Keyboard

    /// Deliberately skips `interpretKeyEvents` / `NSTextInputClient`: each event
    /// is looked up in the key-binding table and dispatched as an
    /// `EditorCommand`, and unbound events insert their raw scalars. The trade
    /// is that IME and dead-key composition are not implemented.
    public override func keyDown(with event: NSEvent) {
        if let cmd = keyBindings.command(for: event) {
            if commandInterceptor?(cmd) == true { return }
            // With one cursor there is nothing for Escape to collapse, and the
            // key belongs to whatever is up the responder chain instead.
            if cmd == .collapseCursors && !selections.isMultiple {
                if onEscape?() == true { return }
                super.keyDown(with: event)
                return
            }
            // Up the chain, which beeps, like typing into a non-editable NSTextView.
            if cmd.editsText && !isEditable {
                super.keyDown(with: event)
                return
            }
            execute(cmd, isRepeat: event.isARepeat)
            return
        }
        if tryInsertPrintable(event) { return }
        // Unhandled: forward up the chain (⌘S for menu, escape, etc.).
        super.keyDown(with: event)
    }

    private func tryInsertPrintable(_ event: NSEvent) -> Bool {
        guard isEditable, let chars = event.characters, let first = chars.unicodeScalars.first
        else {
            return false
        }
        let v = first.value
        let isAllowedControl = (v == 0x0A || v == 0x0D || v == 0x09)
        let isPrintable = v >= 0x20 && v != 0x7F
        if !(isAllowedControl || isPrintable) { return false }
        // AppKit reports arrow / function / page keys as code points in the
        // Apple private-use range. We never want to insert those literally.
        if (0xF700...0xF8FF).contains(v) { return false }
        let mods = event.modifierFlags.intersection([.command, .control])
        if !mods.isEmpty { return false }
        insertText(chars)
        return true
    }

    // MARK: - Mouse

    private enum DragGranularity { case character, word, line }
    private var dragGranularity: DragGranularity = .character
    private var dragAnchorRange = NSRange(location: 0, length: 0)

    public override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        endTypingGroup()
        let pt = convert(event.locationInWindow, from: nil)
        let (idx, aff) = charIndexAndAffinity(at: pt)

        if let onDecorationClick, let range = clickableRange(at: pt, modifiers: event.modifierFlags)
        {
            onDecorationClick(range)
            return
        }

        if event.modifierFlags.contains(.shift) {
            setCaret(idx, extending: true, affinity: aff)
            dragGranularity = .character
            return
        }

        switch event.clickCount {
        case 2:
            let r = wordRange(in: storage, at: idx)
            dragGranularity = .word
            dragAnchorRange = r
            setSelection(r)
        case 3:
            let r = logicalLineRange(at: idx)
            dragGranularity = .line
            dragAnchorRange = r
            setSelection(r)
        default:
            dragGranularity = .character
            dragAnchorRange = NSRange(location: idx, length: 0)
            setCaret(idx, affinity: aff)
        }
    }

    public override func mouseDragged(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let (idx, aff) = charIndexAndAffinity(at: pt)
        switch dragGranularity {
        case .character: setCaret(idx, extending: true, affinity: aff)
        case .word: extendSelectionToCover(unit: wordRange(in: storage, at: idx))
        case .line: extendSelectionToCover(unit: logicalLineRange(at: idx))
        }
    }

    private func extendSelectionToCover(unit: NSRange) {
        let aStart = dragAnchorRange.location
        let aEnd = dragAnchorRange.end
        let uStart = unit.location
        let uEnd = unit.end
        var extended = primary
        if uEnd < aStart {
            extended.anchor = aEnd
            extended.head = uStart
        } else if uStart > aEnd {
            extended.anchor = aStart
            extended.head = uEnd
        } else {
            extended.anchor = min(aStart, uStart)
            extended.head = max(aEnd, uEnd)
        }
        extended.affinity = .downstream
        extended.preferredX = nil
        selections = SelectionSet(extended)
        afterSelectionChange()
    }

    /// The full logical line (paragraph) containing `index`, bounded by `\n`/`\r`.
    /// Matches TextEdit's triple-click: the whole logical line is selected even
    /// when it soft-wraps across several visual lines. The trailing newline is
    /// included, consistent with a hard row's range.
    private func logicalLineRange(at index: Int) -> NSRange {
        storage.lineRange(storage.lineIndex(containing: index))
    }

    private func charIndexAndAffinity(at point: CGPoint) -> (Int, Affinity) {
        guard engine.visualLineCount > 0 else { return (0, .downstream) }
        let row = engine.visualLine(at: engine.visualIndex(forY: point.y))
        let position = engine.charIndex(atX: point.x - textInsets.left, inRow: row)
        return (position, row.affinity(at: position))
    }

    // MARK: - Drag and drop

    private static let fileURLReadingOptions: [NSPasteboard.ReadingOptionKey: Any] = [
        .urlReadingFileURLsOnly: true
    ]

    /// The text a drop of `pasteboard` inserts: absolute POSIX paths in
    /// pasteboard order, one per line, unquoted and unescaped. Nothing is
    /// escaped because the paths are text in a text file, not shell input.
    /// Returns nil if the pasteboard carries no file URLs, which is how a
    /// plain-string drag gets rejected — this view never accepts one.
    static func droppedPathText(from pasteboard: NSPasteboard) -> String? {
        let objects = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: fileURLReadingOptions
        )
        guard let urls = objects as? [URL], !urls.isEmpty else { return nil }
        return urls.map(\.path).joined(separator: "\n")
    }

    public override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        draggingUpdated(sender)
    }

    public override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard acceptsDrag(sender) else {
            carets.hideDropCaret()
            return []
        }
        let (index, affinity) = charIndexAndAffinity(at: dropPoint(sender))
        showDropCaret(at: legalCaretOffset(index), affinity: affinity)
        // An image dragged from this editor moves. Anything else is copied in.
        let source = sender.draggingSource as? NSView
        let isOwnImage =
            source?.isDescendant(of: self) == true
            && sender.draggingPasteboard.availableType(from: [ImageEmbedView.dragType]) != nil
        return isOwnImage ? .move : .copy
    }

    public override func draggingExited(_ sender: NSDraggingInfo?) { carets.hideDropCaret() }

    public override func draggingEnded(_ sender: NSDraggingInfo) { carets.hideDropCaret() }

    public override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        acceptsDrag(sender)
    }

    public override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        carets.hideDropCaret()
        guard isEditable else { return false }
        let index = legalCaretOffset(charIndexAndAffinity(at: dropPoint(sender)).0)
        if let dropInterceptor, dropInterceptor(sender.draggingPasteboard, index) {
            window?.makeFirstResponder(self)
            return true
        }
        guard let text = Self.droppedPathText(from: sender.draggingPasteboard) else { return false }
        window?.makeFirstResponder(self)
        insertDroppedText(text, at: index)
        return true
    }

    /// Insert `text` at `index` as a single undo step, leaving the caret after it.
    func insertDroppedText(_ text: String, at index: Int) {
        endTypingGroup()
        replaceCharacters(in: NSRange(location: index, length: 0), with: text)
    }

    /// Drags that aren't files, which only a `dropInterceptor` can take: image
    /// data, files promised rather than written yet, and an image being moved
    /// from an `ImageEmbedView`.
    private static let interceptedDragTypes: [NSPasteboard.PasteboardType] =
        [.png, .tiff, ImageEmbedView.dragType]
        + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }

    private func acceptsDrag(_ sender: NSDraggingInfo) -> Bool {
        guard isEditable else { return false }
        let pasteboard = sender.draggingPasteboard
        if pasteboard.canReadObject(forClasses: [NSURL.self], options: Self.fileURLReadingOptions) {
            return true
        }
        return dropInterceptor != nil
            && pasteboard.availableType(from: Self.interceptedDragTypes) != nil
    }

    private func dropPoint(_ sender: NSDraggingInfo) -> CGPoint {
        convert(sender.draggingLocation, from: nil)
    }

    private func showDropCaret(at index: Int, affinity: Affinity) {
        guard let rect = caretRect(atCharIndex: index, affinity: affinity) else {
            carets.hideDropCaret()
            return
        }
        carets.showDropCaret(at: rect)
    }

    /// Where the drop caret is currently drawn, or nil when no drag is hovering.
    var dropCaretRect: CGRect? { carets.dropCaretFrame }

    // MARK: - First responder

    public override func becomeFirstResponder() -> Bool {
        updateCaret()
        return super.becomeFirstResponder()
    }
    public override func resignFirstResponder() -> Bool {
        endTypingGroup()
        updateCaret()
        needsDisplay = true
        return super.resignFirstResponder()
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let observed: [(NSNotification.Name, Selector)] = [
            (NSWindow.didBecomeKeyNotification, #selector(windowKeyChanged(_:))),
            (NSWindow.didResignKeyNotification, #selector(windowKeyChanged(_:))),
            (NSWindow.didChangeOcclusionStateNotification, #selector(windowOcclusionChanged(_:))),
        ]
        for (name, selector) in observed {
            NotificationCenter.default.removeObserver(self, name: name, object: nil)
            if let window {
                NotificationCenter.default.addObserver(
                    self,
                    selector: selector,
                    name: name,
                    object: window
                )
            }
        }
        updateCaret()
    }

    @objc private func windowKeyChanged(_ note: Notification) {
        // Without key, ⌘ being released never arrives.
        if window?.isKeyWindow != true { hoveredDecorationRange = nil }
        updateCaret()
    }

    /// Repaints when the window becomes visible again, after being covered by
    /// another window, sent to another Space, or shown in Mission Control.
    ///
    /// Nothing is marked dirty on the way back, so anything the window server
    /// dropped while nobody could see the window would stay blank until an
    /// unrelated edit invalidated it. The caret comes back with its animation
    /// detached for the same reason. One viewport repaint covers both.
    @objc private func windowOcclusionChanged(_ note: Notification) {
        guard window?.occlusionState.contains(.visible) == true else { return }
        needsDisplay = true
        updateCaret()
    }

    // MARK: - Loading

    /// Replaces the whole document, leaving one caret at the start. Clears this
    /// editor's undo history and search matches.
    public func loadText(_ newText: String) {
        endTypingGroup()
        setDecorations(DecorationSet())
        for view in embedViews { view.removeFromSuperview() }
        embedViews = []
        engine.embeds = EmbedSet()
        storage.replaceAll(with: newText)
        engine.reloaded()
        selections = SelectionSet(.zero)
        hoveredDecorationRange = nil
        undoManager?.removeAllActions(withTarget: self)
        // Known gap: the query survives but its matches don't. Until the query
        // is set again, later edits patch matches back in only around
        // themselves, so the list is not what a full scan would give.
        search.removeAllMatches()
        layoutDidChange()
    }

    // MARK: - Standard edit actions

    @objc public func copy(_ sender: Any?) { copy(to: .general) }

    /// Copies the selection to `pasteboard`.
    func copy(to pasteboard: NSPasteboard) {
        guard hasSelection else { return }
        write(selectedText, to: pasteboard)
    }

    /// Puts copied or cut text on `pasteboard`, unless the host takes it.
    private func write(_ text: String, to pasteboard: NSPasteboard) {
        if let copyInterceptor, copyInterceptor(text, pasteboard) { return }
        pasteboard.declareTypes([.string], owner: nil)
        pasteboard.setString(text, forType: .string)
    }
    /// With nothing selected, cuts the line of each caret. TextEdit does
    /// nothing then; this follows VSCode.
    @objc public func cut(_ sender: Any?) {
        guard hasSelection else {
            cutLines(to: .general)
            return
        }
        copy(sender)
        guard isEditable else { return }
        editEachCursor { Edit(range: $0.range, replacement: "") }
    }

    /// Cuts every line a cursor touches to `pasteboard`, as one undo step.
    func cutLines(to pasteboard: NSPasteboard) {
        let operations = lineOperations
        guard isEditable, let plan = operations.deleteLines() else { return }
        write(operations.touchedLinesText(), to: pasteboard)
        apply(plan, actionName: "Cut")
    }
    @objc public func paste(_ sender: Any?) {
        guard isEditable else { return }
        if let pasteInterceptor, pasteInterceptor(.general) { return }
        guard let str = NSPasteboard.general.string(forType: .string) else { return }
        pasteText(str)
    }

    /// Inserts `str` at every cursor, as a paste of that text does. For a host
    /// whose `pasteInterceptor` takes a paste that is partly text.
    public func pasteText(_ str: String) {
        let pieces = Self.pasteDistribution(of: str, across: selections.count)
        if !pieces.isEmpty {
            endTypingGroup()
            replaceCharacters(
                in: zip(selections.all, pieces).map {
                    Edit(range: $0.range, replacement: $1)
                },
                primary: selections.primaryIndex
            )
            return
        }
        insertText(str)
    }

    /// Splits pasted text into one piece per cursor, or gives back nothing when
    /// it should go in whole at every cursor instead.
    ///
    /// VSCode distributes a clipboard of exactly as many lines as there are
    /// cursors, one line each — which is what makes copying from N cursors and
    /// pasting back into N cursors round-trip. Anything else is inserted
    /// entire at every cursor. Text copied as whole lines ends in a terminator,
    /// and the empty piece after it is not a line of its own.
    static func pasteDistribution(of text: String, across cursorCount: Int) -> [String] {
        guard cursorCount > 1 else { return [] }
        var pieces = text.split(
            omittingEmptySubsequences: false,
            whereSeparator: \.isNewline
        )
        .map(String.init)
        if pieces.count == cursorCount + 1 && pieces.last?.isEmpty == true {
            pieces.removeLast()
        }
        return pieces.count == cursorCount ? pieces : []
    }
    public override func selectAll(_ sender: Any?) {
        // From a focused embed, ⌘A reaches here up the responder chain. Take the
        // focus, or the next ⌘C or ⌘X would go to the embed and not the selection.
        if embedHasFocus { window?.makeFirstResponder(self) }
        setSelection(NSRange(location: 0, length: textLength))
    }
    @objc public func undo(_ sender: Any?) {
        guard isEditable else { return }
        endTypingGroup()
        undoManager?.undo()
    }
    @objc public func redo(_ sender: Any?) {
        guard isEditable else { return }
        endTypingGroup()
        undoManager?.redo()
    }

    // MARK: - Font size

    /// Bounds for the Bigger/Smaller commands (⌘+ / ⌘-), matching the range a
    /// monospaced editor stays legible in.
    private let minFontSize: CGFloat = 4
    private let maxFontSize: CGFloat = 288

    /// Point-size change per Bigger/Smaller press.
    private let fontSizeStep: CGFloat = 2

    /// Point size ⌘0 goes back to. Captured just before the first Bigger/Smaller
    /// rather than at construction, so a caller that installs its own font gets
    /// that font's size as the baseline instead of the built-in default.
    private var defaultFontSize: CGFloat?

    /// How far the Bigger and Smaller commands have zoomed the text: the font's
    /// size over the size ⌘0 goes back to. 1 until the first zoom.
    public var fontScale: CGFloat {
        guard let baseline = defaultFontSize, baseline > 0 else { return 1 }
        return font.pointSize / baseline
    }

    /// Resize the editor font by `delta` points, clamped to `[minFontSize,
    /// maxFontSize]`. Setting `font` re-measures the document via its `didSet`.
    private func adjustFontSize(by delta: CGFloat) {
        let newSize = min(max(font.pointSize + delta, minFontSize), maxFontSize)
        guard newSize != font.pointSize else { return }
        if defaultFontSize == nil { defaultFontSize = font.pointSize }
        font = NSFont(descriptor: font.fontDescriptor, size: newSize) ?? font
    }

    @objc public func makeTextBigger(_ sender: Any?) { adjustFontSize(by: fontSizeStep) }
    @objc public func makeTextSmaller(_ sender: Any?) { adjustFontSize(by: -fontSizeStep) }
    @objc public func resetFontSize(_ sender: Any?) {
        guard let baseline = defaultFontSize else { return }
        adjustFontSize(by: baseline - font.pointSize)
    }

    public func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(copy(_:)): return hasSelection
        // Without a selection it cuts the caret's line.
        case #selector(cut(_:)): return isEditable && (hasSelection || textLength > 0)
        case #selector(paste(_:)): return isEditable
        case #selector(undo(_:)): return isEditable && (undoManager?.canUndo ?? false)
        case #selector(redo(_:)): return isEditable && (undoManager?.canRedo ?? false)
        case #selector(makeTextBigger(_:)): return font.pointSize < maxFontSize
        case #selector(makeTextSmaller(_:)): return font.pointSize > minFontSize
        case #selector(resetFontSize(_:)):
            return font.pointSize != (defaultFontSize ?? font.pointSize)
        default: return true
        }
    }
}
