import AppKit
import VellumCore

/// One document window. The editing itself, find bar included, is an
/// `EditorPane` from VellumCore; this class owns the file and the save prompts.
final class EditorWindowController: NSWindowController, NSWindowDelegate {

    private let pane = EditorPane(frame: NSRect(x: 0, y: 0, width: 720, height: 540))
    private var editor: EditorView { pane.editor }
    private(set) var fileURL: URL?
    private(set) var displayName: String

    private(set) var isDirty: Bool = false { didSet { updateWindowTitle() } }

    /// The document's images, by the name its text shows them with
    /// (`ImageDocument`). An image whose line is deleted stays here, so undo can
    /// bring it back, but isn't saved.
    private var imageData: [String: Data] = [:]
    /// `imageData`, decoded as each is first shown.
    private var decodedImages: [String: NSImage] = [:]
    private lazy var imageLines = ImageLines(editor: editor) { [weak self] name in
        self?.image(named: name)
    }

    var onClose: (() -> Void)?

    // MARK: - Init

    convenience init(untitledNumber: Int) {
        self.init(fileURL: nil, text: "", displayName: "Untitled \(untitledNumber)")
    }

    /// `contents` is the file as read: the text, and any images after it.
    convenience init(fileURL: URL, contents: String) {
        let document = ImageDocument.parse(contents)
        self.init(fileURL: fileURL, text: document.text, displayName: fileURL.lastPathComponent)
        imageData = document.images
        // Without images no line can show one, and a large file isn't scanned.
        if !imageData.isEmpty { imageLines.rescan() }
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

        window.contentView = pane

        editor.loadText(text)
        editor.onChange = { [weak self] in self?.isDirty = true }
        editor.copyInterceptor = { [weak self] text, pasteboard in
            // Without images no line can show one, and a large copy isn't scanned.
            guard let self, !self.imageData.isEmpty else { return false }
            return CopiedText.write(text, image: { self.imageData[$0] }, to: pasteboard)
        }
        editor.pasteInterceptor = { [weak self] pasteboard in
            guard let self else { return false }
            if self.pasteCopiedText(from: pasteboard) { return true }
            return self.insertImages(from: pasteboard, replacing: self.editor.selectionRange)
        }
        editor.dropInterceptor = { [weak self] pasteboard, index in
            self?.dropImages(from: pasteboard, at: index) ?? false
        }

        updateWindowTitle()
        window.makeFirstResponder(editor)
    }

    required init?(coder: NSCoder) { fatalError() }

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

    // MARK: - Images

    private func image(named name: String) -> NSImage? {
        if let image = decodedImages[name] { return image }
        guard let image = imageData[name].flatMap({ NSImage(data: $0) }) else { return nil }
        decodedImages[name] = image
        return image
    }

    /// Pastes text copied from a vellum document along with the images it shows.
    /// Returns false, having done nothing, if that isn't what `pasteboard` holds.
    ///
    /// This comes before `insertImages`, which would see only the image files
    /// such a copy carries and drop the text.
    private func pasteCopiedText(from pasteboard: NSPasteboard) -> Bool {
        guard let copied = CopiedText.read(from: pasteboard) else { return false }
        // A name this document already has keeps its image. Names are random, so
        // the same name means the same image, copied from here or from a copy of
        // this file.
        imageData.merge(copied.images) { mine, _ in mine }
        // Made on first use, and it has to exist to see the paste.
        _ = imageLines
        editor.pasteText(copied.text)
        return true
    }

    /// Takes the images a paste carries into the document and shows them in
    /// place of `range`. Returns false, having done nothing, if there are none,
    /// so the editor handles it as text.
    private func insertImages(from pasteboard: NSPasteboard, replacing range: NSRange) -> Bool {
        let files = PasteboardImage.images(from: pasteboard)
        guard !files.isEmpty else { return false }
        imageLines.insert(store(files), replacing: range)
        return true
    }

    /// Handles a drop at `index`: one of this document's images being moved, or
    /// images from elsewhere, which go between lines. Returns false if the drop
    /// is neither.
    private func dropImages(from pasteboard: NSPasteboard, at index: Int) -> Bool {
        if imageLines.moveImage(from: pasteboard, to: index) { return true }
        let files = PasteboardImage.images(from: pasteboard)
        if !files.isEmpty {
            editor.dropImageLines(store(files), at: index)
            return true
        }
        guard PasteboardImage.promisesImages(pasteboard) else { return false }
        PasteboardImage.receivePromisedImages(from: pasteboard) { [weak self] files in
            guard let self, !files.isEmpty else { return }
            // The files arrive a moment later, and the text may have changed.
            self.editor.dropImageLines(self.store(files), at: min(index, self.editor.textLength))
        }
        return true
    }

    /// Adds `files` to the document's images and returns their new names.
    private func store(_ files: [PasteboardImage.File]) -> [String] {
        files.map { file in
            let name = ImageDocument.newName(
                fileExtension: file.fileExtension,
                taken: imageData.keys
            )
            imageData[name] = file.data
            return name
        }
    }

    /// What a save writes: the text, and the images it shows now.
    var fileContents: String {
        let shown = Set(imageLines.names)
        return ImageDocument.serialize(
            text: editor.text,
            images: imageData.filter { shown.contains($0.key) }
        )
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
            try fileContents.write(to: url, atomically: true, encoding: .utf8)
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
