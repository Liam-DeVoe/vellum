import AppKit

/// Shows the images in an editor's text: each line reading `![](name)`
/// (`ImageLine`) whose name the host has an image for is drawn by an
/// `ImageEmbedView`. A line with a width, like `![|300](name)`, shows its image
/// that wide, and resizing an image writes its new width into its line. Images
/// zoom with the text (`EditorView.fontScale`), and a line's width is the
/// unzoomed one.
///
/// It follows edits through `EditorView.onEdits`, and looks only at the lines an
/// edit touched, so its work per keystroke doesn't grow with the document.
///
/// It takes over the editor's `embeds`, `onEdits`, `onEnterEmbed`, and
/// `onFontChange`, so it's for a host with no other embeds. Call `rescan()`
/// after `loadText`, which clears embeds.
@MainActor
public final class ImageLines: NSObject {
    private let editor: EditorView
    /// The image for a name, or nil if the host has none by that name.
    private let image: (String) -> NSImage?

    /// The image lines, in the same order as `editor.embeds`.
    private var entries: [(name: String, view: ImageEmbedView)] = []
    private var layoutWidth: CGFloat = 0
    private var layoutRowHeight: CGFloat = 0
    private var layoutScale: CGFloat = 1

    /// Called for each new image view, for the host to style.
    public var configureView: ((ImageEmbedView) -> Void)?

    public init(editor: EditorView, image: @escaping (String) -> NSImage?) {
        self.editor = editor
        self.image = image
        super.init()
        editor.onEdits = { [weak self] in self?.editsDidHappen($0) }
        editor.onFontChange = { [weak self] in self?.metricsDidChange() }
        editor.onEnterEmbed = { view, _, _ in (view as? ImageEmbedView)?.select() }
        editor.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(frameDidChange),
            name: NSView.frameDidChangeNotification,
            object: editor
        )
    }

    /// If `pasteboard` holds one of this editor's own images being dragged, moves
    /// its line for a drop at `index` and returns true. Call it first from
    /// `EditorView.dropInterceptor`.
    public func moveImage(from pasteboard: NSPasteboard, to index: Int) -> Bool {
        guard let i = entries.firstIndex(where: { $0.view.isSource(of: pasteboard) }) else {
            return false
        }
        let embeds = editor.embeds
        if let embed = embeds.first(where: { $0.view === entries[i].view }) {
            editor.moveImageLine(embed.range, toDropAt: index)
        }
        return true
    }

    /// The names of the images the text shows now, in order. Repeats if an image
    /// is shown twice.
    public var names: [String] { entries.map(\.name) }

    /// Finds every image line from scratch. Reads the whole text, so it's for
    /// after `loadText`, not for edits.
    public func rescan() {
        let found = ImageLine.matches(in: editor.text as NSString).compactMap { match in
            image(match.target).map { Found(range: match.range, match: match, image: $0) }
        }
        var spare = entries
        var embeds: [Embed] = []
        entries = found.map { found in
            let view = takeView(named: found.match.target, from: &spare)
            view.image = found.image
            view.width = found.match.width.map { CGFloat($0) }
            embeds.append(embed(found.range, view))
            return (found.match.target, view)
        }
        setEmbeds(embeds)
    }

    /// Puts image lines for `names` into the text in place of `range`, on lines
    /// of their own, as one undo step.
    public func insert(_ names: [String], replacing range: NSRange) {
        let atLineStart =
            range.location == 0
            || ["\n", "\r"].contains(
                editor.substring(with: NSRange(location: range.location - 1, length: 1))
            )
        editor.replaceCharacters(
            in: [
                Edit(
                    range: range,
                    replacement: ImageLine.insertion(of: names, atLineStart: atLineStart)
                )
            ],
            actionName: names.count == 1 ? "Insert Image" : "Insert Images"
        )
    }

    // MARK: - Following edits

    /// `ranges` is what `EditorView.onEdits` reports. By now the editor has moved
    /// the embeds along with their text and dropped the ones an edit reached
    /// into, so only the lines the edits touched can have gained or lost an
    /// image.
    private func editsDidHappen(_ ranges: [NSRange]) {
        let current = editor.embeds
        var spans: [NSRange] = []
        for range in ranges {
            let first = editor.lineRange(containing: range.location)
            let last = range.length == 0 ? first : editor.lineRange(containing: range.end)
            let span = NSRange(location: first.location, length: last.end - first.location)
            if let previous = spans.last, previous.end >= span.location {
                spans[spans.count - 1].length = max(previous.end, span.end) - previous.location
            } else {
                spans.append(span)
            }
        }
        let found = spans.flatMap(imageLines(in:))
        let untouched = current.filter { embed in !spans.contains { overlaps($0, embed.range) } }
        // The usual case, typing in ordinary text: nothing to add or remove.
        if found.isEmpty, untouched.count == current.count, current.count == entries.count {
            return
        }

        var spare = entries
        var merged: [(range: NSRange, name: String, view: ImageEmbedView)] = []
        for embed in untouched {
            guard let view = embed.view as? ImageEmbedView,
                let i = spare.firstIndex(where: { $0.view === view })
            else { continue }
            merged.append((embed.range, spare.remove(at: i).name, view))
        }
        for found in found {
            let view = takeView(named: found.match.target, from: &spare)
            if view.image == nil { view.image = found.image }
            view.width = found.match.width.map { CGFloat($0) }
            merged.append((found.range, found.match.target, view))
        }
        merged.sort { $0.range.location < $1.range.location }
        entries = merged.map { ($0.name, $0.view) }
        setEmbeds(merged.map { embed($0.range, $0.view) })
    }

    /// An image line the host has an image for.
    private struct Found {
        /// The whole line, in the editor's text.
        var range: NSRange
        var match: ImageLine.Match
        var image: NSImage
    }

    /// The image lines among the lines of `span`, which is whole lines.
    private func imageLines(in span: NSRange) -> [Found] {
        var found: [Found] = []
        var offset = span.location
        while offset < span.end || (offset == span.location && span.length == 0) {
            let line = editor.lineRange(containing: offset)
            if line.length > 0, line.length <= ImageLine.maxLength,
                let match = ImageLine.matches(in: editor.substring(with: line) as NSString).first,
                let image = image(match.target)
            {
                found.append(Found(range: line, match: match, image: image))
            }
            guard line.length > 0 else { break }
            offset = line.end
        }
        return found
    }

    private func overlaps(_ span: NSRange, _ range: NSRange) -> Bool {
        range.location < max(span.end, span.location + 1) && range.end > span.location
    }

    // MARK: - Views

    /// A view already showing `name`, so a selected image stays selected, or a
    /// new one.
    private func takeView(
        named name: String,
        from spare: inout [(name: String, view: ImageEmbedView)]
    ) -> ImageEmbedView {
        if let i = spare.firstIndex(where: { $0.name == name }) { return spare.remove(at: i).view }
        let view = ImageEmbedView(frame: .zero)
        view.leftInset = editor.textInsets.left
        view.rightInset = editor.textInsets.right
        view.isEditable = editor.isEditable
        view.scale = editor.fontScale
        view.onExit = { [weak self, weak view] edge in
            guard let self, let view else { return }
            self.editor.exitEmbed(view, toward: edge)
        }
        view.onDelete = { [weak self, weak view] in
            guard let self, let view else { return }
            self.delete(view)
        }
        view.onResize = { [weak self] in self?.layoutImages() }
        view.onResizeEnd = { [weak self, weak view] width in
            guard let self, let view else { return }
            self.setWidth(width, of: view)
        }
        configureView?(view)
        return view
    }

    /// Writes the image's new width into its line, as one undo step. The view
    /// stays selected: it's found again by `editsDidHappen`.
    private func setWidth(_ width: CGFloat, of view: ImageEmbedView) {
        guard editor.isEditable,
            let line = editor.embeds.first(where: { $0.view === view })?.range,
            let edit = ImageLine.edit(
                settingWidth: Int(width.rounded()),
                in: editor.substring(with: line) as NSString
            )
        else { return }
        let range = NSRange(location: line.location + edit.range.location, length: edit.range.length)
        editor.replaceCharacters(
            in: [Edit(range: range, replacement: edit.replacement)],
            actionName: "Resize Image"
        )
    }

    /// Removes the image's line, as one undo step.
    private func delete(_ view: ImageEmbedView) {
        guard editor.isEditable, let range = editor.embeds.first(where: { $0.view === view })?.range
        else { return }
        // Before the edit, which takes the view out of the window.
        view.window?.makeFirstResponder(editor)
        editor.replaceCharacters(
            in: [Edit(range: range, replacement: "")],
            actionName: "Delete Image"
        )
    }

    // MARK: - Layout

    private func embed(_ range: NSRange, _ view: ImageEmbedView) -> Embed {
        Embed(
            range: range,
            view: view,
            extraRows: view.extraRows(width: editor.bounds.width, rowHeight: editor.rowHeight)
        )
    }

    private func setEmbeds(_ embeds: [Embed]) {
        layoutWidth = editor.bounds.width
        layoutRowHeight = editor.rowHeight
        layoutScale = editor.fontScale
        editor.embeds = embeds
    }

    @objc private func frameDidChange() { metricsDidChange() }

    /// An image's rows depend on the editor's width, row height, and zoom.
    private func metricsDidChange() {
        let scale = editor.fontScale
        guard !entries.isEmpty,
            editor.bounds.width != layoutWidth || editor.rowHeight != layoutRowHeight
                || scale != layoutScale
        else { return }
        for entry in entries { entry.view.scale = scale }
        layoutImages()
    }

    /// Works out every image's rows again.
    private func layoutImages() {
        let current = editor.embeds
        guard current.count == entries.count else { return }
        setEmbeds(zip(current, entries).map { embed($0.range, $1.view) })
    }
}
