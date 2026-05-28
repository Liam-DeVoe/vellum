import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {

    private var controllers: [EditorWindowController] = []
    private var untitledCount = 0

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMainMenu()
        newDocument(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return false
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

    func openFile(at url: URL) {
        do {
            let text = try String(contentsOf: url, encoding: .utf8)
            let wc = EditorWindowController(fileURL: url, text: text)
            present(wc)
        } catch { NSAlert(error: error).runModal() }
    }

    private func present(_ wc: EditorWindowController) {
        controllers.append(wc)
        wc.onClose = { [weak self, weak wc] in
            guard let self = self, let wc = wc else { return }
            self.controllers.removeAll { $0 === wc }
        }
        wc.showWindow(nil)
    }

    // MARK: - Menu

    private func installMainMenu() {
        let main = NSMenu()

        // App menu
        let appItem = NSMenuItem()
        main.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(
            withTitle: "About Editor",
            action: #selector(NSApp.orderFrontStandardAboutPanel(_:)),
            keyEquivalent: ""
        )
        appMenu.addItem(.separator())
        appMenu.addItem(
            withTitle: "Hide Editor",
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
            withTitle: "Quit Editor",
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

        NSApp.mainMenu = main
    }
}
