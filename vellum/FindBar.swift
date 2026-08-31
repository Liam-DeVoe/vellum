import AppKit

protocol FindBarDelegate: AnyObject {
    func findBarQueryChanged(to query: String)
    func findBarNext()
    func findBarPrevious()
    func findBarReplaceCurrent(with replacement: String)
    func findBarReplaceAll(with replacement: String)
    func findBarDidDismiss()
}

/// Horizontal bar shown above the editor. Holds the find field (always) and an
/// optional replace row below it. Rendered on a vibrant header material with a
/// hairline separator, matching the modern macOS find-bar look.
final class FindBar: NSVisualEffectView, NSSearchFieldDelegate {

    weak var delegate: FindBarDelegate?

    let findField = NSSearchField()
    let replaceField = NSSearchField()
    private let prevButton = NSButton()
    private let nextButton = NSButton()
    private let countLabel = NSTextField(labelWithString: "")
    private let toggleReplaceButton = NSButton()
    private let replaceButton = NSButton()
    private let replaceAllButton = NSButton()
    private let doneButton = NSButton()
    private let separator = NSBox()

    var isReplaceVisible: Bool = false {
        didSet {
            replaceButton.isHidden = !isReplaceVisible
            replaceAllButton.isHidden = !isReplaceVisible
            replaceField.isHidden = !isReplaceVisible
            toggleReplaceButton.state = isReplaceVisible ? .on : .off
            invalidateIntrinsicContentSize()
            needsLayout = true
        }
    }

    private let rowHeight: CGFloat = 32

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        material = .headerView
        blendingMode = .withinWindow
        state = .followsWindowActiveState
        setupSubviews()
    }
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: rowHeight * (isReplaceVisible ? 2 : 1))
    }

    // MARK: - Setup

    /// Configures a borderless symbol button (the prev/next chevrons).
    private func styleSymbolButton(
        _ button: NSButton,
        symbol: String,
        description: String,
        action: Selector
    ) {
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: description)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .medium))
        button.isBordered = false
        button.bezelStyle = .accessoryBar
        button.imagePosition = .imageOnly
        button.contentTintColor = .secondaryLabelColor
        button.target = self
        button.action = action
    }

    /// Configures a text button with the subtle rounded accessory-bar bezel.
    private func styleTextButton(_ button: NSButton, title: String) {
        button.title = title
        button.bezelStyle = .accessoryBar
        button.controlSize = .small
        button.target = self
    }

    private func setupSubviews() {
        findField.placeholderString = "Find"
        findField.delegate = self
        findField.sendsSearchStringImmediately = true
        findField.sendsWholeSearchString = false
        findField.controlSize = .regular
        addSubview(findField)

        styleSymbolButton(
            prevButton,
            symbol: "chevron.up",
            description: "Previous",
            action: #selector(prevTapped)
        )
        styleSymbolButton(
            nextButton,
            symbol: "chevron.down",
            description: "Next",
            action: #selector(nextTapped)
        )
        addSubview(prevButton)
        addSubview(nextButton)

        countLabel.alignment = .right
        countLabel.font = .systemFont(ofSize: 11)
        countLabel.textColor = .secondaryLabelColor
        addSubview(countLabel)

        styleTextButton(toggleReplaceButton, title: "Replace")
        toggleReplaceButton.setButtonType(.pushOnPushOff)
        toggleReplaceButton.action = #selector(toggleReplaceTapped)
        addSubview(toggleReplaceButton)

        styleTextButton(doneButton, title: "Done")
        doneButton.action = #selector(doneTapped)
        doneButton.keyEquivalent = "\u{1B}"  // Escape
        addSubview(doneButton)

        replaceField.placeholderString = "Replace with"
        replaceField.delegate = self
        replaceField.isHidden = true
        // The replace field is a plain text field dressed as a search field so it
        // visually matches `findField`; hide the magnifier to avoid implying search.
        (replaceField.cell as? NSSearchFieldCell)?.searchButtonCell = nil
        addSubview(replaceField)

        styleTextButton(replaceButton, title: "Replace")
        replaceButton.action = #selector(replaceTapped)
        replaceButton.isHidden = true
        addSubview(replaceButton)

        styleTextButton(replaceAllButton, title: "Replace All")
        replaceAllButton.action = #selector(replaceAllTapped)
        replaceAllButton.isHidden = true
        addSubview(replaceAllButton)

        separator.boxType = .separator
        addSubview(separator)
    }

    // MARK: - Layout

    override func layout() {
        super.layout()
        let w = bounds.width
        let h = bounds.height
        let pad: CGFloat = 10
        let buttonW: CGFloat = 24
        let countW: CGFloat = 80
        let replaceToggleW: CGFloat = 78
        let doneW: CGFloat = 58
        let fieldH: CGFloat = 22
        // Vertically center the controls within the (top) find row.
        let rowMidY = h - rowHeight / 2
        let fieldY = rowMidY - fieldH / 2

        separator.frame = NSRect(x: 0, y: 0, width: w, height: 1)

        // Find row, laid out right-to-left.
        var x = w - pad
        doneButton.frame = NSRect(x: x - doneW, y: fieldY, width: doneW, height: fieldH)
        x -= doneW + pad
        toggleReplaceButton.frame = NSRect(
            x: x - replaceToggleW,
            y: fieldY,
            width: replaceToggleW,
            height: fieldH
        )
        x -= replaceToggleW + pad
        countLabel.frame = NSRect(x: x - countW, y: fieldY, width: countW, height: fieldH)
        x -= countW + pad
        nextButton.frame = NSRect(x: x - buttonW, y: fieldY, width: buttonW, height: fieldH)
        x -= buttonW
        prevButton.frame = NSRect(x: x - buttonW, y: fieldY, width: buttonW, height: fieldH)
        x -= buttonW + pad
        // The window has no minimum width, so the text fields are what gives: they
        // shrink to nothing and let the buttons run off the left edge rather than
        // taking a negative width.
        findField.frame = NSRect(x: pad, y: fieldY, width: max(0, x - pad), height: fieldH)

        // Replace row (below find).
        if isReplaceVisible {
            let replaceMidY = h - rowHeight - rowHeight / 2
            let replaceY = replaceMidY - fieldH / 2
            var rx = w - pad
            let replaceAllW: CGFloat = 96
            let replaceW: CGFloat = 78
            replaceAllButton.frame = NSRect(
                x: rx - replaceAllW,
                y: replaceY,
                width: replaceAllW,
                height: fieldH
            )
            rx -= replaceAllW + pad
            replaceButton.frame = NSRect(
                x: rx - replaceW,
                y: replaceY,
                width: replaceW,
                height: fieldH
            )
            rx -= replaceW + pad
            replaceField.frame = NSRect(
                x: pad,
                y: replaceY,
                width: max(0, rx - pad),
                height: fieldH
            )
        }
    }

    // MARK: - State

    func setCounts(current: Int?, total: Int) {
        if total == 0 {
            countLabel.stringValue = ""
            return
        }
        if let c = current {
            countLabel.stringValue = "\(c + 1) of \(total)"
        } else {
            countLabel.stringValue = "\(total) match\(total == 1 ? "" : "es")"
        }
    }

    func focusFindField(prefill: String? = nil) {
        if let prefill = prefill, !prefill.isEmpty {
            findField.stringValue = prefill
            delegate?.findBarQueryChanged(to: prefill)
        }
        window?.makeFirstResponder(findField)
        if let editor = findField.currentEditor() { editor.selectAll(nil) }
    }

    // MARK: - Actions

    @objc private func prevTapped() { delegate?.findBarPrevious() }
    @objc private func nextTapped() { delegate?.findBarNext() }
    @objc private func doneTapped() { delegate?.findBarDidDismiss() }
    @objc private func toggleReplaceTapped() { isReplaceVisible.toggle() }
    @objc private func replaceTapped() {
        delegate?.findBarReplaceCurrent(with: replaceField.stringValue)
    }
    @objc private func replaceAllTapped() {
        delegate?.findBarReplaceAll(with: replaceField.stringValue)
    }

    // MARK: - NSTextFieldDelegate

    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSTextField, field === findField else { return }
        delegate?.findBarQueryChanged(to: findField.stringValue)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector)
        -> Bool
    {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            if control === findField {
                if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
                    delegate?.findBarPrevious()
                } else {
                    delegate?.findBarNext()
                }
                return true
            }
            if control === replaceField {
                delegate?.findBarReplaceCurrent(with: replaceField.stringValue)
                return true
            }
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            delegate?.findBarDidDismiss()
            return true
        }
        return false
    }
}
