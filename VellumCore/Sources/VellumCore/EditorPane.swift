import AppKit

/// An editor ready to drop into a window: a scroll view holding the
/// `EditorView`, with the find bar above it when it's open.
///
/// The find actions are here rather than on the editor because they also have
/// to work while the find bar's own fields have focus. The pane is an ancestor
/// of both, so menu items sent to the first responder reach it either way.
public final class EditorPane: NSView, FindBarDelegate {

    public let editor: EditorView
    public let scrollView = NSScrollView()
    let findBar = FindBar()

    public private(set) var isFindBarVisible = false {
        didSet { needsLayout = true }
    }

    public override init(frame frameRect: NSRect) {
        editor = EditorView(frame: NSRect(origin: .zero, size: frameRect.size))
        super.init(frame: frameRect)

        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
        scrollView.documentView = editor

        editor.autoresizingMask = [.width]
        editor.setFrameSize(
            NSSize(width: scrollView.contentSize.width, height: editor.frame.height)
        )
        editor.onSearchUpdate = { [weak self] in self?.refreshFindCounts() }
        editor.onEditableChange = { [weak self] in
            guard let self else { return }
            self.findBar.allowsReplace = self.editor.isEditable
            self.layoutContent()
        }

        findBar.isHidden = true
        findBar.delegate = self

        addSubview(findBar)
        addSubview(scrollView)
        layoutContent()
    }

    public required init?(coder: NSCoder) { fatalError() }

    // MARK: - Layout

    public override func layout() {
        super.layout()
        layoutContent()
    }

    private func layoutContent() {
        let width = bounds.width
        let height = bounds.height
        let barHeight = min(isFindBarVisible ? findBar.intrinsicContentSize.height : 0, height)
        findBar.isHidden = !isFindBarVisible
        if isFindBarVisible {
            findBar.frame = NSRect(x: 0, y: height - barHeight, width: width, height: barHeight)
        }
        scrollView.frame = NSRect(x: 0, y: 0, width: width, height: height - barHeight)
    }

    // MARK: - Find actions (sent through the responder chain)

    @objc public func performFindAction(_ sender: Any?) { showFindBar(replace: false) }

    @objc public func performReplaceAction(_ sender: Any?) { showFindBar(replace: true) }

    @objc public func findNextAction(_ sender: Any?) { stepFind(forward: true) }

    @objc public func findPreviousAction(_ sender: Any?) { stepFind(forward: false) }

    /// ⌘G / ⌘⇧G. With the find bar closed, this only opens it.
    private func stepFind(forward: Bool) {
        guard isFindBarVisible else {
            showFindBar(replace: false)
            return
        }
        if forward { editor.findNext() } else { editor.findPrevious() }
    }

    private func showFindBar(replace: Bool) {
        isFindBarVisible = true
        findBar.isReplaceVisible = replace && editor.isEditable
        layoutContent()
        let prefill = editor.hasSelection ? editor.selectedText : nil
        findBar.focusFindField(prefill: prefill)
    }

    /// Closes the find bar, clears the search, and puts focus back in the editor.
    public func hideFindBar() {
        editor.clearSearch()
        isFindBarVisible = false
        layoutContent()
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
}
