import AppKit

/// A keyboard shortcut as a (key, modifiers) pair. Modifiers include shift —
/// `⌘G` and `⌘⇧G` are distinct chords. Character keys are stored lowercased
/// (so the chord for `c` is the same whether shift is down or not; case is
/// expressed via the shift modifier).
public struct KeyChord: Hashable {
    public enum Key: Hashable {
        case special(NSEvent.SpecialKey)
        case character(String)
    }
    public let key: Key
    /// Only command, option, shift and control; everything else is masked off.
    public let modifiers: NSEvent.ModifierFlags

    public init(special: NSEvent.SpecialKey, modifiers: NSEvent.ModifierFlags = []) {
        self.init(key: .special(special), modifiers: modifiers)
    }

    public init(character: String, modifiers: NSEvent.ModifierFlags = []) {
        self.init(key: .character(character.lowercased()), modifiers: modifiers)
    }

    /// The chord a key event carries, or `nil` if it has no usable key (rare).
    public init?(_ event: NSEvent) {
        if let special = event.specialKey {
            self.init(special: special, modifiers: event.modifierFlags)
        } else if let chars = event.charactersIgnoringModifiers, !chars.isEmpty {
            self.init(character: chars, modifiers: event.modifierFlags)
        } else {
            return nil
        }
    }

    private init(key: Key, modifiers: NSEvent.ModifierFlags) {
        self.key = key
        self.modifiers = modifiers.intersection([.command, .option, .shift, .control])
    }

    // `ModifierFlags` is Equatable but not Hashable.
    public func hash(into hasher: inout Hasher) {
        hasher.combine(key)
        hasher.combine(modifiers.rawValue)
    }
}

/// Maps key chords to editor commands. Initialised with macOS-ish defaults;
/// callers can `bind`/`unbind` to customise.
public struct KeyBindings {
    private var map: [KeyChord: EditorCommand] = [:]

    public init() { installDefaults() }

    public func command(for event: NSEvent) -> EditorCommand? {
        guard let chord = KeyChord(event) else { return nil }
        return map[chord]
    }

    public mutating func bind(_ chord: KeyChord, to command: EditorCommand) {
        map[chord] = command
    }

    public mutating func unbind(_ chord: KeyChord) { map.removeValue(forKey: chord) }

    // MARK: - Defaults

    private mutating func installDefaults() {
        // Arrow keys: plain, with-word, and to-line/document boundaries.
        bindMotion(.leftArrow) { .moveLeft(extending: $0) }
        bindMotion(.rightArrow) { .moveRight(extending: $0) }
        bindMotion(.upArrow) { .moveUp(extending: $0) }
        bindMotion(.downArrow) { .moveDown(extending: $0) }

        bindMotion(.leftArrow, modifiers: [.option]) { .moveLeftByWord(extending: $0) }
        bindMotion(.rightArrow, modifiers: [.option]) { .moveRightByWord(extending: $0) }

        bindMotion(.leftArrow, modifiers: [.command]) { .moveToLineStart(extending: $0) }
        bindMotion(.rightArrow, modifiers: [.command]) { .moveToLineEnd(extending: $0) }
        bindMotion(.upArrow, modifiers: [.command]) { .moveToDocumentStart(extending: $0) }
        bindMotion(.downArrow, modifiers: [.command]) { .moveToDocumentEnd(extending: $0) }

        // Option+up/down are plain up/down here, not TextEdit's paragraph motion.
        bind(KeyChord(special: .upArrow, modifiers: [.option]), to: .moveUp(extending: false))
        bind(KeyChord(special: .downArrow, modifiers: [.option]), to: .moveDown(extending: false))

        // Multiple cursors. Escape has no `SpecialKey`, so it is bound as the
        // character AppKit reports for it.
        bind(KeyChord(special: .upArrow, modifiers: [.option, .shift]), to: .addCursorAbove)
        bind(KeyChord(special: .downArrow, modifiers: [.option, .shift]), to: .addCursorBelow)
        bind(KeyChord(character: "\u{1B}"), to: .collapseCursors)

        bindMotion(.home) { .moveToLineStart(extending: $0) }
        bindMotion(.end) { .moveToLineEnd(extending: $0) }
        bindMotion(.pageUp) { .movePageUp(extending: $0) }
        bindMotion(.pageDown) { .movePageDown(extending: $0) }

        // Newline / tab / indent / outdent.
        bind(KeyChord(special: .carriageReturn), to: .insertNewline)
        bind(KeyChord(special: .enter), to: .insertNewline)
        bind(KeyChord(special: .carriageReturn, modifiers: [.shift]), to: .insertNewline)
        bind(KeyChord(special: .enter, modifiers: [.shift]), to: .insertNewline)
        bind(KeyChord(special: .carriageReturn, modifiers: [.command]), to: .insertLineBelow)
        bind(KeyChord(special: .enter, modifiers: [.command]), to: .insertLineBelow)
        bind(KeyChord(special: .tab), to: .indentOrInsertTab)
        bind(KeyChord(special: .backTab), to: .outdent)
        bind(KeyChord(character: "]", modifiers: [.command]), to: .indent)
        bind(KeyChord(character: "[", modifiers: [.command]), to: .outdent)
        bind(KeyChord(character: "d", modifiers: [.command]), to: .deleteLine)

        // Backspace (the key labeled "delete" on Mac kbs). AppKit may report this
        // as `event.specialKey == .delete` OR as a bare character 0x7F depending
        // on context; bind both representations so we're covered either way.
        bind(KeyChord(special: .delete), to: .deleteBackward)
        bind(KeyChord(special: .delete, modifiers: [.option]), to: .deleteBackwardByWord)
        bind(KeyChord(special: .delete, modifiers: [.command]), to: .deleteToLineStart)
        bind(KeyChord(special: .delete, modifiers: [.shift]), to: .deleteBackward)
        let bksp = "\u{7F}"
        bind(KeyChord(character: bksp), to: .deleteBackward)
        bind(KeyChord(character: bksp, modifiers: [.option]), to: .deleteBackwardByWord)
        bind(KeyChord(character: bksp, modifiers: [.command]), to: .deleteToLineStart)
        bind(KeyChord(character: bksp, modifiers: [.shift]), to: .deleteBackward)

        // Forward delete (Fn+backspace on laptops, Delete on extended kbs — 0xF728).
        bind(KeyChord(special: .deleteForward), to: .deleteForward)
        bind(KeyChord(special: .deleteForward, modifiers: [.option]), to: .deleteForwardByWord)
    }

    /// Binds the chord to `command(false)` and its shifted variant to
    /// `command(true)`, the selection-extending flavor.
    private mutating func bindMotion(
        _ key: NSEvent.SpecialKey,
        modifiers: NSEvent.ModifierFlags = [],
        to command: (Bool) -> EditorCommand
    ) {
        bind(KeyChord(special: key, modifiers: modifiers), to: command(false))
        bind(KeyChord(special: key, modifiers: modifiers.union([.shift])), to: command(true))
    }
}
