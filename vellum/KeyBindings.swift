import AppKit

/// A keyboard shortcut as a (key, modifiers) pair. Modifiers include shift —
/// `⌘G` and `⌘⇧G` are distinct chords. Character keys are stored lowercased
/// (so the chord for `c` is the same whether shift is down or not; case is
/// expressed via the shift modifier).
struct KeyChord: Hashable {
    enum Key: Hashable {
        case special(NSEvent.SpecialKey)
        case character(String)
    }
    let key: Key
    let modifiersRaw: UInt

    var modifiers: NSEvent.ModifierFlags { NSEvent.ModifierFlags(rawValue: modifiersRaw) }

    init(special: NSEvent.SpecialKey, modifiers: NSEvent.ModifierFlags = []) {
        self.key = .special(special)
        self.modifiersRaw = modifiers.intersection(Self.relevantMask).rawValue
    }

    init(character: String, modifiers: NSEvent.ModifierFlags = []) {
        self.key = .character(character.lowercased())
        self.modifiersRaw = modifiers.intersection(Self.relevantMask).rawValue
    }

    /// Build a chord from a live event. Returns `nil` for events that don't
    /// carry a usable key (rare).
    static func from(_ event: NSEvent) -> KeyChord? {
        let mods = event.modifierFlags.intersection(relevantMask)
        if let sk = event.specialKey {
            return KeyChord(key: .special(sk), modifiersRaw: mods.rawValue)
        }
        if let chars = event.charactersIgnoringModifiers, !chars.isEmpty {
            return KeyChord(key: .character(chars.lowercased()), modifiersRaw: mods.rawValue)
        }
        return nil
    }

    private init(key: Key, modifiersRaw: UInt) {
        self.key = key
        self.modifiersRaw = modifiersRaw
    }

    private static let relevantMask: NSEvent.ModifierFlags = [.command, .option, .shift, .control]
}

/// Maps key chords to editor commands. Initialised with macOS-ish defaults;
/// callers can `bind`/`unbind` to customise.
struct KeyBindings {
    private var map: [KeyChord: EditorCommand] = [:]

    init() { installDefaults() }

    func command(for event: NSEvent) -> EditorCommand? {
        guard let chord = KeyChord.from(event) else { return nil }
        return map[chord]
    }

    mutating func bind(_ chord: KeyChord, to command: EditorCommand) { map[chord] = command }

    mutating func unbind(_ chord: KeyChord) { map.removeValue(forKey: chord) }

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

    /// Bind both the bare chord (no shift) and its shift variant to the same
    /// motion command, with `extending` toggled. Saves a lot of boilerplate
    /// for the motion table.
    private mutating func bindMotion(
        _ key: NSEvent.SpecialKey,
        modifiers: NSEvent.ModifierFlags = [],
        to command: (Bool) -> EditorCommand
    ) {
        bind(KeyChord(special: key, modifiers: modifiers), to: command(false))
        bind(KeyChord(special: key, modifiers: modifiers.union([.shift])), to: command(true))
    }
}
