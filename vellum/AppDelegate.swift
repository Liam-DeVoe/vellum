import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {

    private var controllers: [EditorWindowController] = []
    private var untitledCount = 0

    /// True when the app was launched only to host the unit test bundle.
    ///
    /// The tests run inside the real app (`TEST_HOST` in the project settings),
    /// so without this a test run opens a document window and takes over the
    /// keyboard on whatever machine it's running on. UI tests drive the app for
    /// real and are deliberately excluded — they set their own launch
    /// environment rather than this variable.
    private var isHostingUnitTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMainMenu()
        guard !isHostingUnitTests else { return }
        // If launched by opening a file (Finder double-click, drag-to-dock, etc.),
        // `application(_:open:)` supplies the window(s). Only fall back to a blank
        // untitled document when nothing was opened. Deferred a runloop turn so any
        // pending open Apple Event is processed first, regardless of delivery order.
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.controllers.isEmpty else { return }
            self.newDocument(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
        if ProcessInfo.processInfo.environment["VELLUM_KEEP_PANEL"] != nil {
            DispatchQueue.main.async { [weak self] in
                self?.controllers.first?.debugPresentKeepPanel()
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Tests leave dirty windows behind in the test host; prompting for them
        // here would wait forever on a click and hang `xcodebuild test` at exit.
        guard !isHostingUnitTests else { return .terminateNow }
        let dirty = controllers.filter { $0.needsSaveReview }
        guard !dirty.isEmpty else { return .terminateNow }

        // A single unsaved document goes straight to its own save prompt.
        if dirty.count == 1 {
            reviewForTermination(dirty)
            return .terminateLater
        }

        // Multiple unsaved documents — TextEdit shows a summary prompt first.
        let alert = NSAlert()
        alert.messageText =
            "You have \(dirty.count) documents with unsaved changes. "
            + "Do you want to review these changes before quitting?"
        alert.informativeText = "If you don’t review your documents, all your changes will be lost."
        alert.addButton(withTitle: "Review Changes…")  // rightmost, default
        alert.addButton(withTitle: "Cancel")  // middle
        let discard = alert.addButton(withTitle: "Discard Changes")  // far left
        if #available(macOS 11.0, *) { discard.hasDestructiveAction = true }

        switch alert.runModal() {
        case .alertFirstButtonReturn:  // Review Changes…
            reviewForTermination(dirty)
            return .terminateLater
        case .alertThirdButtonReturn:  // Discard Changes
            return .terminateNow
        default:  // Cancel
            return .terminateCancel
        }
    }

    /// Walks the unsaved documents one at a time, bringing each to the front and
    /// presenting its save prompt. Replies to the deferred termination once the
    /// queue drains (`true`) or the user cancels any prompt (`false`).
    private func reviewForTermination(_ remaining: [EditorWindowController]) {
        guard let wc = remaining.first else {
            NSApp.reply(toApplicationShouldTerminate: true)
            return
        }
        wc.showWindow(nil)
        wc.reviewUnsavedChanges { proceed in
            guard proceed else {
                NSApp.reply(toApplicationShouldTerminate: false)
                return
            }
            wc.window?.close()
            self.reviewForTermination(Array(remaining.dropFirst()))
        }
    }

    /// Dock-click / reopen: if no windows are visible, make a new untitled one.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool)
        -> Bool
    {
        if !flag { newDocument(nil) }
        return true
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { return true }

    // MARK: - Document lifecycle

    @objc func newDocument(_ sender: Any?) {
        untitledCount += 1
        let wc = EditorWindowController(untitledNumber: untitledCount)
        present(wc)
    }

    @objc func openDocument(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.plainText, .text, .utf8PlainText, .sourceCode, .data]
        panel.begin { [weak self] result in
            guard result == .OK, let url = panel.url, let self = self else { return }
            self.openFile(at: url)
        }
    }

    /// Files opened from Finder (double-click, drag-to-dock, "Open With") arrive
    /// here via the open-documents Apple Event rather than through `openDocument`.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls { openFile(at: url) }
    }

    func openFile(at url: URL) {
        if let existing = controller(for: url) {
            existing.showWindow(nil)
            return
        }
        do {
            let text = try String(contentsOf: url, encoding: .utf8)
            let wc = EditorWindowController(fileURL: url, text: text)
            present(wc)
        } catch { NSAlert(error: error).runModal() }
    }

    private func controller(for url: URL) -> EditorWindowController? {
        let target = canonical(url)
        return controllers.first { $0.fileURL.map(canonical) == target }
    }

    private func canonical(_ url: URL) -> URL {
        return url.resolvingSymlinksInPath().standardizedFileURL
    }

    private func present(_ wc: EditorWindowController) {
        controllers.append(wc)
        wc.onClose = { [weak self, weak wc] in
            guard let self = self, let wc = wc else { return }
            self.controllers.removeAll { $0 === wc }
        }
        cascade(wc)
        wc.showWindow(nil)
    }

    /// Offsets a new window down-and-right from the current frontmost editor
    /// window, matching TextEdit (which cascades from the frontmost window, not
    /// merely the last one opened). The first window keeps the centered frame set
    /// in its initializer.
    private func cascade(_ wc: EditorWindowController) {
        guard let window = wc.window else { return }
        // Frontmost editor window other than the one being presented. `orderedWindows`
        // is front-to-back, so the first match is the topmost.
        let front = NSApp.orderedWindows.first { ordered in
            ordered !== window && controllers.contains { $0.window === ordered }
        }
        guard let front = front else { return }

        // `cascadeTopLeft(from:)` places the window's top-left at the given point and
        // returns the next point shifted by AppKit's standard cascade delta. Seed it
        // with the frontmost window's top-left to get that delta, then apply it — this
        // offsets the new window without moving `front`.
        let frontTopLeft = NSPoint(x: front.frame.minX, y: front.frame.maxY)
        let offset = window.cascadeTopLeft(from: frontTopLeft)
        _ = window.cascadeTopLeft(from: offset)
    }

    // MARK: - Menu

    private func installMainMenu() {
        let main = NSMenu()

        // App menu
        let appItem = NSMenuItem()
        main.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(
            withTitle: "About Vellum",
            action: #selector(NSApp.orderFrontStandardAboutPanel(_:)),
            keyEquivalent: ""
        )
        appMenu.addItem(.separator())
        appMenu.addItem(
            withTitle: "Hide Vellum",
            action: #selector(NSApp.hide(_:)),
            keyEquivalent: "h"
        )
        let hideOthers = NSMenuItem(
            title: "Hide Others",
            action: #selector(NSApp.hideOtherApplications(_:)),
            keyEquivalent: "h"
        )
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(hideOthers)
        appMenu.addItem(
            withTitle: "Show All",
            action: #selector(NSApp.unhideAllApplications(_:)),
            keyEquivalent: ""
        )
        appMenu.addItem(.separator())
        appMenu.addItem(
            withTitle: "Quit Vellum",
            action: #selector(NSApp.terminate(_:)),
            keyEquivalent: "q"
        )
        appItem.submenu = appMenu

        // File menu
        let fileItem = NSMenuItem()
        main.addItem(fileItem)
        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(withTitle: "New", action: #selector(newDocument(_:)), keyEquivalent: "n")
        fileMenu.addItem(
            withTitle: "Open…",
            action: #selector(openDocument(_:)),
            keyEquivalent: "o"
        )
        fileMenu.addItem(.separator())
        fileMenu.addItem(
            withTitle: "Close",
            action: #selector(NSWindow.performClose(_:)),
            keyEquivalent: "w"
        )
        fileMenu.addItem(
            withTitle: "Save",
            action: #selector(EditorWindowController.saveDocument(_:)),
            keyEquivalent: "s"
        )
        let saveAs = NSMenuItem(
            title: "Save As…",
            action: #selector(EditorWindowController.saveDocumentAs(_:)),
            keyEquivalent: "S"
        )
        saveAs.keyEquivalentModifierMask = [.command, .shift]
        fileMenu.addItem(saveAs)
        fileItem.submenu = fileMenu

        // Edit menu
        let editItem = NSMenuItem()
        main.addItem(editItem)
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(
            withTitle: "Undo",
            action: #selector(EditorView.undo(_:)),
            keyEquivalent: "z"
        )
        let redo = NSMenuItem(
            title: "Redo",
            action: #selector(EditorView.redo(_:)),
            keyEquivalent: "Z"
        )
        redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redo)
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(
            withTitle: "Paste",
            action: #selector(NSText.paste(_:)),
            keyEquivalent: "v"
        )
        editMenu.addItem(
            withTitle: "Select All",
            action: #selector(NSText.selectAll(_:)),
            keyEquivalent: "a"
        )

        editMenu.addItem(.separator())
        let findSubmenuItem = NSMenuItem(title: "Find", action: nil, keyEquivalent: "")
        let findSubmenu = NSMenu(title: "Find")
        findSubmenu.addItem(
            withTitle: "Find…",
            action: #selector(EditorWindowController.performFindAction(_:)),
            keyEquivalent: "f"
        )
        let replaceItem = NSMenuItem(
            title: "Find and Replace…",
            action: #selector(EditorWindowController.performReplaceAction(_:)),
            keyEquivalent: "f"
        )
        replaceItem.keyEquivalentModifierMask = [.command, .option]
        findSubmenu.addItem(replaceItem)
        findSubmenu.addItem(
            withTitle: "Find Next",
            action: #selector(EditorWindowController.findNextAction(_:)),
            keyEquivalent: "g"
        )
        let findPrev = NSMenuItem(
            title: "Find Previous",
            action: #selector(EditorWindowController.findPreviousAction(_:)),
            keyEquivalent: "G"
        )
        findPrev.keyEquivalentModifierMask = [.command, .shift]
        findSubmenu.addItem(findPrev)
        findSubmenuItem.submenu = findSubmenu
        editMenu.addItem(findSubmenuItem)

        editItem.submenu = editMenu

        // Format menu
        let formatItem = NSMenuItem()
        main.addItem(formatItem)
        let formatMenu = NSMenu(title: "Format")
        let fontSubmenuItem = NSMenuItem(title: "Font", action: nil, keyEquivalent: "")
        let fontSubmenu = NSMenu(title: "Font")
        fontSubmenu.addItem(
            withTitle: "Bigger",
            action: #selector(EditorView.makeTextBigger(_:)),
            keyEquivalent: "+"
        )
        fontSubmenu.addItem(
            withTitle: "Smaller",
            action: #selector(EditorView.makeTextSmaller(_:)),
            keyEquivalent: "-"
        )
        fontSubmenu.addItem(
            withTitle: "Reset",
            action: #selector(EditorView.resetFontSize(_:)),
            keyEquivalent: "0"
        )
        fontSubmenuItem.submenu = fontSubmenu
        formatMenu.addItem(fontSubmenuItem)
        formatItem.submenu = formatMenu

        NSApp.mainMenu = main
    }
}
