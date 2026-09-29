import AppKit

final class EditorWindowController: NSWindowController, NSWindowDelegate, FindBarDelegate {

    private let editor = EditorView(frame: NSRect(x: 0, y: 0, width: 720, height: 540))
    private let scroll = NSScrollView()
    private let findBar = FindBar()
    private(set) var fileURL: URL?
    private(set) var displayName: String

    private(set) var isDirty: Bool = false { didSet { updateWindowTitle() } }

    private var findBarVisible: Bool = false { didSet { layoutContent() } }

    var onClose: (() -> Void)?

    // MARK: - Init

    convenience init(untitledNumber: Int) {
        self.init(fileURL: nil, text: "", displayName: "Untitled \(untitledNumber)")
    }

    convenience init(fileURL: URL, text: String) {
        self.init(fileURL: fileURL, text: text, displayName: fileURL.lastPathComponent)
    }

    private init(fileURL: URL?, text: String, displayName: String) {
        self.fileURL = fileURL
        self.displayName = displayName

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 540),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        // No minimum size, matching TextEdit. AppKit still stops the window
        // shrinking past its title bar controls.
        window.isReleasedWhenClosed = false
        window.center()
        window.tabbingMode = .disallowed

        super.init(window: window)
        window.delegate = self

        // Scroll view containing the editor.
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.documentView = editor

        editor.autoresizingMask = [.width]
        editor.setFrameSize(NSSize(width: scroll.contentSize.width, height: editor.frame.height))

        findBar.isHidden = true
        findBar.delegate = self

        window.contentView?.addSubview(findBar)
        window.contentView?.addSubview(scroll)
        layoutContent()

        editor.loadText(text)
        editor.onChange = { [weak self] in self?.isDirty = true }
        editor.onSearchUpdate = { [weak self] in self?.refreshFindCounts() }

        updateWindowTitle()
        window.makeFirstResponder(editor)
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: - Layout

    private func layoutContent() {
        guard let cv = window?.contentView else { return }
        let W = cv.bounds.width
        let H = cv.bounds.height
        let barH = min(findBarVisible ? findBar.intrinsicContentSize.height : 0, H)
        findBar.isHidden = !findBarVisible
        if findBarVisible { findBar.frame = NSRect(x: 0, y: H - barH, width: W, height: barH) }
        scroll.frame = NSRect(x: 0, y: 0, width: W, height: H - barH)
    }

    func windowDidResize(_ notification: Notification) { layoutContent() }

    // MARK: - Title

    private func updateWindowTitle() {
        guard let window = window else { return }
        window.title = displayName
        // Match TextEdit: surface unsaved changes as a gray "Edited" marker in the
        // title bar via the standard subtitle API (auto-colored, dark-mode aware),
        // and never light up the close-button dot. The dot is driven by
        // `isDocumentEdited`, which we keep false; our own `isDirty` flag drives the
        // close/quit confirmation prompts.
        window.subtitle = isDirty ? "Edited" : ""
        window.isDocumentEdited = false
        if let fileURL = fileURL { window.representedURL = fileURL }
    }

    // MARK: - File I/O

    @objc func saveDocument(_ sender: Any?) {
        if let url = fileURL { write(to: url) } else { saveDocumentAs(sender) }
    }

    @objc func saveDocumentAs(_ sender: Any?) {
        guard let window = window else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggestedFileName
        panel.allowedContentTypes = [.plainText]
        panel.canCreateDirectories = true
        panel.beginSheetModal(for: window) { [weak self] result in
            guard let self = self, result == .OK, let url = panel.url else { return }
            self.write(to: url)
        }
    }

    /// The name a save prompt starts with: the window's name, as a `.txt` file.
    private var suggestedFileName: String {
        displayName.hasSuffix(".txt") ? displayName : "\(displayName).txt"
    }

    /// Writes the document to `url` and makes it the document's file. On failure,
    /// shows the error and returns false, leaving the document as it was.
    @discardableResult
    private func write(to url: URL) -> Bool {
        do {
            try editor.text.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            NSAlert(error: error).runModal()
            return false
        }
        fileURL = url
        displayName = url.lastPathComponent
        isDirty = false
        updateWindowTitle()
        return true
    }

    // MARK: - Find / Replace actions (routed via responder chain)

    @objc func performFindAction(_ sender: Any?) { showFindBar(replace: false) }

    @objc func performReplaceAction(_ sender: Any?) { showFindBar(replace: true) }

    @objc func findNextAction(_ sender: Any?) { stepFind(forward: true) }

    @objc func findPreviousAction(_ sender: Any?) { stepFind(forward: false) }

    /// ⌘G / ⌘⇧G. With the find bar closed, this only opens it.
    private func stepFind(forward: Bool) {
        guard findBarVisible else {
            showFindBar(replace: false)
            return
        }
        if forward { editor.findNext() } else { editor.findPrevious() }
    }

    private func showFindBar(replace: Bool) {
        findBarVisible = true
        findBar.isReplaceVisible = replace
        layoutContent()
        let prefill = editor.hasSelection ? editor.selectedText : nil
        findBar.focusFindField(prefill: prefill)
    }

    private func hideFindBar() {
        editor.clearSearch()
        findBarVisible = false
        window?.makeFirstResponder(editor)
    }

    private func refreshFindCounts() {
        findBar.setCounts(current: editor.currentMatchIndex, total: editor.searchMatches.count)
    }

    // MARK: - FindBarDelegate

    func findBarQueryChanged(to query: String) { editor.setSearch(query: query) }
    func findBarNext() { editor.findNext() }
    func findBarPrevious() { editor.findPrevious() }
    func findBarReplaceCurrent(with replacement: String) {
        editor.replaceCurrentMatch(with: replacement)
    }
    func findBarReplaceAll(with replacement: String) { editor.replaceAllMatches(with: replacement) }
    func findBarDidDismiss() { hideFindBar() }
    func findBarDidToggleReplace() { layoutContent() }

    // MARK: - Window delegate

    /// Whether closing this window has to ask the user anything.
    ///
    /// A never-saved document holding only whitespace has nothing worth keeping,
    /// so it closes silently however dirty it is. The whitespace test walks the
    /// whole buffer, which is why it lives here and not in the `isDirty` flag.
    var needsSaveReview: Bool {
        guard isDirty else { return false }
        return fileURL != nil || !editor.isWhitespaceOnly
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard needsSaveReview else { return true }
        // The sheet resolves asynchronously and closes the window itself on
        // save/discard, so deny the synchronous close here.
        reviewUnsavedChanges { [weak self] proceed in if proceed { self?.window?.close() } }
        return false
    }

    /// Presents the appropriate unsaved-changes prompt and reports whether the
    /// caller may proceed (the document was saved or discarded) or must abort (the
    /// user cancelled). Resolves immediately with `true` when there's nothing to
    /// save. The window is left untouched — the caller decides whether to close it.
    func reviewUnsavedChanges(_ completion: @escaping (Bool) -> Void) {
        guard needsSaveReview else {
            completion(true)
            return
        }
        if fileURL == nil {
            presentKeepDraftSheet(completion)
        } else {
            presentSaveChangesSheet(completion)
        }
    }

    /// Shows the keep-draft panel regardless of document state. See the
    /// `VELLUM_KEEP_PANEL` hook in `AppDelegate`.
    func debugPresentKeepPanel() { presentKeepDraftSheet { _ in } }

    /// New, never-saved document — TextEdit's "keep this new document" panel, rebuilt
    /// in `KeepDraftPanel`. Save → write (with the chosen name and location) then proceed;
    /// Delete → discard then proceed; Cancel → keep editing.
    private func presentKeepDraftSheet(_ completion: @escaping (Bool) -> Void) {
        guard let window = window else {
            completion(true)
            return
        }
        KeepDraftPanel.present(
            for: window,
            documentName: displayName,
            suggestedFileName: suggestedFileName
        ) { [weak self] outcome in
            guard let self = self else {
                completion(false)
                return
            }
            switch outcome {
            case .save(let url): completion(self.write(to: url))
            case .delete: completion(true)
            case .cancel: completion(false)
            }
        }
    }

    /// Existing on-disk file with unsaved edits — the standard save prompt.
    private func presentSaveChangesSheet(_ completion: @escaping (Bool) -> Void) {
        guard let window = window, let url = fileURL else {
            completion(true)
            return
        }
        let alert = NSAlert()
        alert.messageText = "Do you want to save the changes to “\(displayName)”?"
        alert.informativeText = "Your changes will be lost if you don’t save them."
        alert.addButton(withTitle: "Save")  // rightmost, default
        alert.addButton(withTitle: "Cancel")  // middle
        let dontSave = alert.addButton(withTitle: "Don’t Save")  // far left
        dontSave.hasDestructiveAction = true
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self = self else {
                completion(false)
                return
            }
            switch response {
            case .alertFirstButtonReturn:  // Save
                completion(self.write(to: url))
            case .alertThirdButtonReturn:  // Don't Save
                completion(true)
            default: completion(false)  // Cancel
            }
        }
    }

    func windowWillClose(_ notification: Notification) { onClose?() }
}
