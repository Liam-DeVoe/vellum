import AppKit
import VellumCore

final class AppDelegate: NSObject, NSApplicationDelegate {

    private var controllers: [EditorWindowController] = []
    private var untitledCount = 0

    /// True when the app was launched only to host the unit test bundle.
    ///
    /// The tests run inside the real app (`TEST_HOST` in the project settings),
    /// so without this a test run opens a document window and takes over the
    /// keyboard on whatever machine it's running on.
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
            guard let self = self else { return }
            if self.controllers.isEmpty { self.newDocument(nil) }
            // Debug hook: launching with `VELLUM_KEEP_PANEL` set shows the keep-draft
            // panel on the first window straight away.
            if ProcessInfo.processInfo.environment["VELLUM_KEEP_PANEL"] != nil {
                self.controllers.first?.debugPresentKeepPanel()
            }
        }
        NSApp.activate(ignoringOtherApps: true)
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
        discard.hasDestructiveAction = true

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

    /// Adds "New Document" to the Dock menu, like TextEdit. The Dock only asks
    /// for this while the app is running.
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(
            withTitle: "New Document", action: #selector(newDocumentFromDockMenu(_:)),
            keyEquivalent: ""
        ).target = self
        return menu
    }

    /// The Dock menu can be used while another app is frontmost, so bring
    /// vellum forward or the new window opens behind that app.
    @objc private func newDocumentFromDockMenu(_ sender: Any?) {
        NSApp.activate(ignoringOtherApps: true)
        newDocument(sender)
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
            let contents = try String(contentsOf: url, encoding: .utf8)
            let wc = EditorWindowController(fileURL: url, contents: contents)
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
        let appMenu = menu(
            "",
            item("About Vellum", #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
            .separator(),
            item("Hide Vellum", #selector(NSApplication.hide(_:)), "h"),
            item(
                "Hide Others",
                #selector(NSApplication.hideOtherApplications(_:)),
                "h",
                [.command, .option]
            ),
            item("Show All", #selector(NSApplication.unhideAllApplications(_:))),
            .separator(),
            item("Quit Vellum", #selector(NSApplication.terminate(_:)), "q")
        )

        let fileMenu = menu(
            "File",
            item("New", #selector(newDocument(_:)), "n"),
            item("Open…", #selector(openDocument(_:)), "o"),
            .separator(),
            item("Close", #selector(NSWindow.performClose(_:)), "w"),
            item("Save", #selector(EditorWindowController.saveDocument(_:)), "s"),
            item(
                "Save As…",
                #selector(EditorWindowController.saveDocumentAs(_:)),
                "S",
                [.command, .shift]
            )
        )

        let findMenu = menu(
            "Find",
            item("Find…", #selector(EditorPane.performFindAction(_:)), "f"),
            item(
                "Find and Replace…",
                #selector(EditorPane.performReplaceAction(_:)),
                "f",
                [.command, .option]
            ),
            item("Find Next", #selector(EditorPane.findNextAction(_:)), "g"),
            item(
                "Find Previous",
                #selector(EditorPane.findPreviousAction(_:)),
                "G",
                [.command, .shift]
            )
        )

        let editMenu = menu(
            "Edit",
            item("Undo", #selector(EditorView.undo(_:)), "z"),
            item("Redo", #selector(EditorView.redo(_:)), "Z", [.command, .shift]),
            .separator(),
            item("Cut", #selector(NSText.cut(_:)), "x"),
            item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"),
            item("Select All", #selector(NSText.selectAll(_:)), "a"),
            .separator(),
            submenuItem(findMenu)
        )

        let fontMenu = menu(
            "Font",
            item("Bigger", #selector(EditorView.makeTextBigger(_:)), "+"),
            item("Smaller", #selector(EditorView.makeTextSmaller(_:)), "-"),
            item("Reset", #selector(EditorView.resetFontSize(_:)), "0")
        )
        let formatMenu = menu("Format", submenuItem(fontMenu))

        let main = NSMenu()
        for submenu in [appMenu, fileMenu, editMenu, formatMenu] {
            let topLevel = NSMenuItem()
            topLevel.submenu = submenu
            main.addItem(topLevel)
        }
        NSApp.mainMenu = main
    }

    /// A menu item sent up the responder chain (no target).
    private func item(
        _ title: String,
        _ action: Selector,
        _ keyEquivalent: String = "",
        _ modifiers: NSEvent.ModifierFlags = .command
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: keyEquivalent)
        item.keyEquivalentModifierMask = modifiers
        return item
    }

    private func menu(_ title: String, _ items: NSMenuItem...) -> NSMenu {
        let menu = NSMenu(title: title)
        for item in items { menu.addItem(item) }
        return menu
    }

    /// An item that opens `submenu`, titled after it.
    private func submenuItem(_ submenu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: submenu.title, action: nil, keyEquivalent: "")
        item.submenu = submenu
        return item
    }
}
