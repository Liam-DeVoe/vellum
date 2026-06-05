import AppKit

/// A faithful re-creation of TextEdit's "keep this new document" panel — the prompt
/// shown when closing a never-saved document. AppKit exposes no way to reproduce
/// `NSDocument`'s built-in version (app icon + title + Save-As form + a bottom-left
/// Delete), so the whole sheet is hand-built here. The app is no longer sandboxed,
/// so we resolve a destination URL ourselves and write to it directly.
final class KeepDraftPanel: NSObject {

    enum Outcome {
        case save(URL)
        case delete
        case cancel
    }

    /// Presents the panel as a sheet on `parent`. `completion` fires exactly once with
    /// the user's choice. The instance keeps itself alive until then.
    static func present(
        for parent: NSWindow,
        suggestedName: String,
        completion: @escaping (Outcome) -> Void
    ) { KeepDraftPanel(suggestedName: suggestedName).run(on: parent, completion: completion) }

    // MARK: - State

    private let displayName: String
    private var selectedDirectory: URL

    private let nameField = NSTextField()
    private let wherePopUp = NSPopUpButton()

    private weak var parent: NSWindow?
    private var sheet: NSWindow?
    private var completion: ((Outcome) -> Void)?
    private var outcome: Outcome = .cancel
    private var selfRetain: KeepDraftPanel?

    private let contentWidth: CGFloat = 500
    private let margin: CGFloat = 20
    private let fieldLeading: CGFloat = 176

    private init(suggestedName: String) {
        displayName = suggestedName
        selectedDirectory =
            FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
        super.init()
    }

    // MARK: - Presentation

    private func run(on parent: NSWindow, completion: @escaping (Outcome) -> Void) {
        self.parent = parent
        self.completion = completion
        selfRetain = self

        let content = makeContentView()
        let sheet = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: contentWidth, height: 100),
            styleMask: [.titled],
            backing: .buffered,
            defer: true
        )
        sheet.contentView = content
        sheet.setContentSize(content.fittingSize)
        self.sheet = sheet

        parent.beginSheet(sheet) { [weak self] _ in
            guard let self = self else { return }
            self.completion?(self.outcome)
            self.completion = nil
            self.selfRetain = nil
        }

        // Focus the name field with the base name (sans extension) selected, like a
        // save panel does.
        sheet.makeFirstResponder(nameField)
        let base = (nameField.stringValue as NSString).deletingPathExtension
        nameField.currentEditor()?.selectedRange = NSRange(
            location: 0,
            length: (base as NSString).length
        )
    }

    private func finish(_ outcome: Outcome) {
        self.outcome = outcome
        if let parent = parent, let sheet = sheet { parent.endSheet(sheet) }
    }

    // MARK: - Content

    private func makeContentView() -> NSView {
        let content = NSView()

        let icon = NSImageView()
        icon.image = NSApp.applicationIconImage
        icon.imageScaling = .scaleProportionallyUpOrDown

        let title = wrappingLabel(
            "Do you want to keep this new document “\(displayName)”?",
            font: .systemFont(ofSize: 13, weight: .bold)
        )
        title.alignment = .center

        let subtitle = wrappingLabel(
            "You can choose to save your changes, or delete this document immediately. "
                + "You can’t undo this action.",
            font: .systemFont(ofSize: 11)
        )
        subtitle.alignment = .center
        subtitle.textColor = .labelColor

        let saveAsLabel = formLabel("Save As:")
        configureNameField()
        let whereLabel = formLabel("Where:")
        configureWherePopUp()
        let whereBrowse = makeBrowseButton()

        let separator = makeSeparator()

        let deleteButton = makeButton("Delete", action: #selector(deleteClicked))
        if #available(macOS 11.0, *) { deleteButton.hasDestructiveAction = true }
        let cancelButton = makeButton("Cancel", action: #selector(cancelClicked))
        cancelButton.keyEquivalent = "\u{1b}"
        let saveButton = makeButton("Save", action: #selector(saveClicked))
        saveButton.keyEquivalent = "\r"

        let views = [
            icon, title, subtitle, saveAsLabel, nameField, whereLabel, wherePopUp, whereBrowse,
            separator, deleteButton, cancelButton, saveButton,
        ]
        for view in views {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }

        NSLayoutConstraint.activate([
            content.widthAnchor.constraint(equalToConstant: contentWidth),

            icon.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
            icon.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            icon.widthAnchor.constraint(equalToConstant: 64),
            icon.heightAnchor.constraint(equalToConstant: 64),

            title.topAnchor.constraint(equalTo: icon.bottomAnchor, constant: 14),
            title.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            title.widthAnchor.constraint(lessThanOrEqualToConstant: contentWidth - 40),

            subtitle.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 6),
            subtitle.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            subtitle.widthAnchor.constraint(equalToConstant: 410),

            nameField.topAnchor.constraint(equalTo: subtitle.bottomAnchor, constant: 18),
            nameField.leadingAnchor.constraint(
                equalTo: content.leadingAnchor,
                constant: fieldLeading
            ),
            nameField.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -margin),
            labelTrailing(saveAsLabel, content),
            saveAsLabel.centerYAnchor.constraint(equalTo: nameField.centerYAnchor),

            wherePopUp.topAnchor.constraint(equalTo: nameField.bottomAnchor, constant: 8),
            wherePopUp.leadingAnchor.constraint(equalTo: nameField.leadingAnchor),
            labelTrailing(whereLabel, content),
            whereLabel.centerYAnchor.constraint(equalTo: wherePopUp.centerYAnchor),
            whereBrowse.leadingAnchor.constraint(equalTo: wherePopUp.trailingAnchor, constant: 6),
            whereBrowse.trailingAnchor.constraint(
                equalTo: content.trailingAnchor,
                constant: -margin
            ), whereBrowse.centerYAnchor.constraint(equalTo: wherePopUp.centerYAnchor),
            whereBrowse.widthAnchor.constraint(equalToConstant: 22),

            separator.topAnchor.constraint(equalTo: wherePopUp.bottomAnchor, constant: 16),
            separator.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: margin),
            separator.trailingAnchor.constraint(
                equalTo: content.trailingAnchor,
                constant: -margin
            ),

            deleteButton.topAnchor.constraint(equalTo: separator.bottomAnchor, constant: 14),
            deleteButton.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: margin),
            deleteButton.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),

            saveButton.trailingAnchor.constraint(
                equalTo: content.trailingAnchor,
                constant: -margin
            ), saveButton.centerYAnchor.constraint(equalTo: deleteButton.centerYAnchor),
            cancelButton.trailingAnchor.constraint(
                equalTo: saveButton.leadingAnchor,
                constant: -12
            ), cancelButton.centerYAnchor.constraint(equalTo: deleteButton.centerYAnchor),
        ])

        return content
    }

    // MARK: - Control configuration

    private func configureNameField() {
        nameField.stringValue = displayName.hasSuffix(".txt") ? displayName : "\(displayName).txt"
        nameField.isEditable = true
        nameField.isBordered = true
        nameField.bezelStyle = .roundedBezel
        nameField.font = .systemFont(ofSize: 13)
    }

    private func configureWherePopUp() {
        rebuildWherePopUp(selecting: selectedDirectory)
        wherePopUp.target = self
        wherePopUp.action = #selector(whereChanged)
    }

    /// Standard destinations plus the current selection (if non-standard) and an
    /// "Other…" item that opens a directory browser.
    private func rebuildWherePopUp(selecting selected: URL) {
        let menu = NSMenu()
        let fm = FileManager.default
        var seen = Set<String>()

        func addFolder(_ url: URL) {
            guard seen.insert(url.standardizedFileURL.path).inserted else { return }
            let item = NSMenuItem()
            item.title = displayNameForFolder(url)
            item.representedObject = url
            let image = NSWorkspace.shared.icon(forFile: url.path)
            image.size = NSSize(width: 16, height: 16)
            item.image = image
            menu.addItem(item)
        }

        addFolder(selected)
        for dir in [.desktopDirectory, .documentDirectory, .downloadsDirectory]
            as [FileManager.SearchPathDirectory]
        { if let url = fm.urls(for: dir, in: .userDomainMask).first { addFolder(url) } }
        addFolder(fm.homeDirectoryForCurrentUser)

        menu.addItem(.separator())
        let other = NSMenuItem()
        other.title = "Other…"
        menu.addItem(other)

        wherePopUp.menu = menu
        wherePopUp.selectItem(at: 0)
    }

    private func displayNameForFolder(_ url: URL) -> String {
        let name = FileManager.default.displayName(atPath: url.path)
        return name.isEmpty ? url.lastPathComponent : name
    }

    private func makeBrowseButton() -> NSButton {
        let button = NSButton()
        button.bezelStyle = .rounded
        button.image = NSImage(named: NSImage.touchBarGoDownTemplateName)
        button.imagePosition = .imageOnly
        button.target = self
        button.action = #selector(browseClicked)
        return button
    }

    // MARK: - Layout helpers

    private func formLabel(_ string: String) -> NSTextField {
        let label = NSTextField(labelWithString: string)
        label.font = .systemFont(ofSize: 13)
        label.alignment = .right
        label.textColor = .labelColor
        return label
    }

    private func wrappingLabel(_ string: String, font: NSFont) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: string)
        label.font = font
        label.isSelectable = false
        label.isEditable = false
        label.drawsBackground = false
        label.isBordered = false
        return label
    }

    private func makeSeparator() -> NSBox {
        let box = NSBox()
        box.boxType = .separator
        return box
    }

    private func makeButton(_ title: String, action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.bezelStyle = .rounded
        return button
    }

    /// Right-aligns a form label so its trailing edge sits 8pt left of the field column.
    private func labelTrailing(_ label: NSTextField, _ content: NSView) -> NSLayoutConstraint {
        label.trailingAnchor.constraint(equalTo: content.leadingAnchor, constant: fieldLeading - 8)
    }

    // MARK: - Actions

    @objc private func whereChanged() {
        if let url = wherePopUp.selectedItem?.representedObject as? URL {
            selectedDirectory = url
        } else {
            browseForDirectory()
        }
    }

    @objc private func browseClicked() { browseForDirectory() }

    private func browseForDirectory() {
        guard let sheet = sheet else { return }
        let open = NSOpenPanel()
        open.canChooseFiles = false
        open.canChooseDirectories = true
        open.canCreateDirectories = true
        open.allowsMultipleSelection = false
        open.directoryURL = selectedDirectory
        open.prompt = "Choose"
        open.beginSheetModal(for: sheet) { [weak self] response in
            guard let self = self else { return }
            if response == .OK, let url = open.url { self.selectedDirectory = url }
            self.rebuildWherePopUp(selecting: self.selectedDirectory)
        }
    }

    @objc private func deleteClicked() { finish(.delete) }

    @objc private func cancelClicked() { finish(.cancel) }

    @objc private func saveClicked() {
        var name = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            NSSound.beep()
            return
        }
        if (name as NSString).pathExtension.isEmpty { name += ".txt" }
        let url = selectedDirectory.appendingPathComponent(name)

        if FileManager.default.fileExists(atPath: url.path), !confirmReplace(name: name) { return }
        finish(.save(url))
    }

    private func confirmReplace(name: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = "“\(name)” already exists. Do you want to replace it?"
        alert.informativeText =
            "A file or folder with the same name already exists in the folder "
            + "\(displayNameForFolder(selectedDirectory)). Replacing it will overwrite its "
            + "current contents."
        alert.addButton(withTitle: "Replace")
        alert.addButton(withTitle: "Cancel")
        if #available(macOS 11.0, *) { alert.buttons.first?.hasDestructiveAction = true }
        return alert.runModal() == .alertFirstButtonReturn
    }
}
