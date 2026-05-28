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
/// optional replace row below it.
final class FindBar: NSView, NSSearchFieldDelegate {

    weak var delegate: FindBarDelegate?

    let findField = NSSearchField()
    let replaceField = NSTextField()
    private let prevButton = NSButton()
    private let nextButton = NSButton()
    private let countLabel = NSTextField(labelWithString: "")
    private let toggleReplaceButton = NSButton()
    private let replaceButton = NSButton()
    private let replaceAllButton = NSButton()
    private let doneButton = NSButton()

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

    private let rowHeight: CGFloat = 28

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        setupSubviews()
    }
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: rowHeight * (isReplaceVisible ? 2 : 1))
    }

    // MARK: - Setup

    private func setupSubviews() {
        findField.placeholderString = "Find"
        findField.delegate = self
        findField.sendsSearchStringImmediately = true
        findField.sendsWholeSearchString = false
        addSubview(findField)

        prevButton.image = NSImage(
            systemSymbolName: "chevron.up",
            accessibilityDescription: "Previous"
        )
        prevButton.bezelStyle = .smallSquare
        prevButton.target = self
        prevButton.action = #selector(prevTapped)
        addSubview(prevButton)

        nextButton.image = NSImage(
            systemSymbolName: "chevron.down",
            accessibilityDescription: "Next"
        )
        nextButton.bezelStyle = .smallSquare
        nextButton.target = self
        nextButton.action = #selector(nextTapped)
        addSubview(nextButton)

        countLabel.alignment = .right
        countLabel.font = .systemFont(ofSize: 11)
        countLabel.textColor = .secondaryLabelColor
        addSubview(countLabel)

        toggleReplaceButton.title = "Replace"
        toggleReplaceButton.setButtonType(.pushOnPushOff)
        toggleReplaceButton.bezelStyle = .smallSquare
        toggleReplaceButton.target = self
        toggleReplaceButton.action = #selector(toggleReplaceTapped)
        addSubview(toggleReplaceButton)

        doneButton.title = "Done"
        doneButton.bezelStyle = .smallSquare
        doneButton.target = self
        doneButton.action = #selector(doneTapped)
        doneButton.keyEquivalent = "\u{1B}"  // Escape
        addSubview(doneButton)

        replaceField.placeholderString = "Replace with"
        replaceField.delegate = self
        replaceField.isHidden = true
        addSubview(replaceField)

        replaceButton.title = "Replace"
        replaceButton.bezelStyle = .smallSquare
        replaceButton.target = self
        replaceButton.action = #selector(replaceTapped)
        replaceButton.isHidden = true
        addSubview(replaceButton)

        replaceAllButton.title = "Replace All"
        replaceAllButton.bezelStyle = .smallSquare
        replaceAllButton.target = self
        replaceAllButton.action = #selector(replaceAllTapped)
        replaceAllButton.isHidden = true
        addSubview(replaceAllButton)
    }

    // MARK: - Layout

    override func layout() {
        super.layout()
        let w = bounds.width
        let h = bounds.height
        let pad: CGFloat = 8
        let buttonW: CGFloat = 26
        let countW: CGFloat = 80
        let replaceToggleW: CGFloat = 80
        let doneW: CGFloat = 60
        let fieldH: CGFloat = rowHeight - 6
        let topY = h - rowHeight + 3  // bottom edge of subviews in find row

        // Find row, laid out right-to-left.
        var x = w - pad
        doneButton.frame = NSRect(x: x - doneW, y: topY, width: doneW, height: fieldH)
        x -= doneW + pad
        toggleReplaceButton.frame = NSRect(
            x: x - replaceToggleW,
            y: topY,
            width: replaceToggleW,
            height: fieldH
        )
        x -= replaceToggleW + pad
        countLabel.frame = NSRect(x: x - countW, y: topY + 5, width: countW, height: fieldH - 10)
        x -= countW + pad
        nextButton.frame = NSRect(x: x - buttonW, y: topY, width: buttonW, height: fieldH)
        x -= buttonW
        prevButton.frame = NSRect(x: x - buttonW, y: topY, width: buttonW, height: fieldH)
        x -= buttonW + pad
        findField.frame = NSRect(x: pad, y: topY, width: x - pad, height: fieldH)

        // Replace row (below find).
        if isReplaceVisible {
            let bottomY: CGFloat = 3
            var rx = w - pad
            let replaceAllW: CGFloat = 100
            let replaceW: CGFloat = 80
            replaceAllButton.frame = NSRect(
                x: rx - replaceAllW,
                y: bottomY,
                width: replaceAllW,
                height: fieldH
            )
            rx -= replaceAllW + pad
            replaceButton.frame = NSRect(
                x: rx - replaceW,
                y: bottomY,
                width: replaceW,
                height: fieldH
            )
            rx -= replaceW + pad
            replaceField.frame = NSRect(x: pad, y: bottomY, width: rx - pad, height: fieldH)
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
