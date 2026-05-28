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
        window.minSize = NSSize(width: 320, height: 240)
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
        let barH = findBarVisible ? findBar.intrinsicContentSize.height : 0
        findBar.isHidden = !findBarVisible
        if findBarVisible { findBar.frame = NSRect(x: 0, y: H - barH, width: W, height: barH) }
        scroll.frame = NSRect(x: 0, y: 0, width: W, height: H - barH)
    }

    func windowDidResize(_ notification: Notification) { layoutContent() }

    // MARK: - Title

    private func updateWindowTitle() {
        guard let window = window else { return }
        window.title = displayName
        if #available(macOS 11.0, *) {
            window.subtitle = isDirty ? "Edited" : ""
        } else {
            window.title = isDirty ? "\(displayName) — Edited" : displayName
        }
        window.isDocumentEdited = isDirty
        if let fileURL = fileURL { window.representedURL = fileURL }
    }

    // MARK: - File I/O

    @objc func saveDocument(_ sender: Any?) {
        if let url = fileURL { write(to: url) } else { saveDocumentAs(sender) }
    }

    @objc func saveDocumentAs(_ sender: Any?) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue =
            displayName.hasSuffix(".txt") ? displayName : "\(displayName).txt"
        panel.allowedContentTypes = [.plainText]
        panel.canCreateDirectories = true
        panel.beginSheetModal(for: window!) { [weak self] result in
            guard result == .OK, let url = panel.url else { return }
            self?.write(to: url)
        }
    }

    private func write(to url: URL) {
        do {
            try editor.text.write(to: url, atomically: true, encoding: .utf8)
            fileURL = url
            displayName = url.lastPathComponent
            isDirty = false
            updateWindowTitle()
        } catch { NSAlert(error: error).runModal() }
    }

    // MARK: - Find / Replace actions (routed via responder chain)

    @objc func performFindAction(_ sender: Any?) { showFindBar(replace: false) }

    @objc func performReplaceAction(_ sender: Any?) { showFindBar(replace: true) }

    @objc func findNextAction(_ sender: Any?) {
        if !findBarVisible {
            showFindBar(replace: false)
            return
        }
        editor.findNext()
    }

    @objc func findPreviousAction(_ sender: Any?) {
        if !findBarVisible {
            showFindBar(replace: false)
            return
        }
        editor.findPrevious()
    }

    private func showFindBar(replace: Bool) {
        findBarVisible = true
        findBar.isReplaceVisible = replace
        layoutContent()
        let prefill =
            editor.hasSelection
            ? (editor.text as NSString).substring(with: editor.selectionRange) : nil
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

    // MARK: - Window delegate

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard isDirty else { return true }
        let alert = NSAlert()
        alert.messageText = "Do you want to save the changes to \"\(displayName)\"?"
        alert.informativeText = "Your changes will be lost if you don't save them."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Don't Save")
        alert.addButton(withTitle: "Cancel")
        let response = alert.runModal()
        switch response {
        case .alertFirstButtonReturn:
            saveDocument(nil)
            return !isDirty
        case .alertSecondButtonReturn: return true
        default: return false
        }
    }

    func windowWillClose(_ notification: Notification) { onClose?() }
}
