# CLAUDE.md

vellum is, at heart, a **fork of macOS TextEdit** — built because TextEdit in plaintext mode is great but a few of its behaviors needed more control. Wherever behavior isn't specified here or in the task — caret movement, selection, word boundaries, keybindings, find/replace, file handling, defaults — **match what TextEdit does**.

Built directly on AppKit + Core Text. No Storyboard, XIB, or SwiftUI; no `NSTextView`, `NSTextStorage`, `NSLayoutManager`, or `NSDocument`.

**The performance rule: nothing on a keystroke or paint path may be proportional to document size.** The editor must stay responsive on million-line files, and essentially every design decision follows from that constraint. When adding anything, ask what it costs on a 1M-line file, and add a `just bench` case if the answer isn't obvious.

## Commands

Everything goes through `just`; `just --list` describes each recipe and its flags. Parallel `just` invocations are safe with no coordination — every build-running recipe takes an exclusive derived-data slot from a pool under `$TMPDIR` (`scripts/ddata-slot --root` prints the root; the built app is at `<pool-root>/build/Build/Products/Debug/vellum.app`).

## Architecture

The editor engine is the local Swift package `VellumCore/`. The app target holds only the document window and its file handling.

```
vellum app
  AppDelegate                  (lifecycle, menu bar, document tracking)
    └── EditorWindowController (one window holding an EditorPane; file I/O, save prompts)

VellumCore
  EditorPane                   (scroll view + EditorView + FindBar; the find actions)
    ├── EditorView             (the actual editor — a custom NSView)
    │     ├── TextStorage        (UTF-16 buffer + line index)
    │     ├── TextLayoutEngine   (rows, on demand)
    │     │     └── WrapIndex    (visual ↔ logical mapping)
    │     ├── SelectionSet       (every cursor, sorted/merged)
    │     ├── EditBatch          (one undoable edit across every cursor)
    │     ├── LineOperations     (indent / outdent / delete-line planning)
    │     ├── SearchIndex        (find matches, patched on every edit)
    │     ├── CaretLayers        (blinking carets + drop caret)
    │     ├── KeyBindings → EditorCommand
    │     └── WordBoundary
    └── FindBar
```

Only what an embedding app needs is `public`: `EditorPane`, `EditorView`'s text/selection/search/edit API, `EditorTheme`, `EditorCommand`, `KeyBindings`, `Edit`, `Affinity`. The hooks other apps use (`theme`, `textInsets`, `lineSpacing`, `onSelectionChange`, `commandInterceptor`, `onEscape`, `decorations`, `onDecorationClick`, `onHoveredDecorationChange`) default to vellum's behaviour; `ExtensionPointTests` pins each one.

Each component's contract and invariants are doc comments at its definition — read those before touching it. Decisions that span files:

- **Every text mutation goes through `EditorView.replaceCharacters(in:primary:actionName:coalescable:)`.** Don't add a second mutation path.
- Multi-cursor follows VSCode, since TextEdit has none. Find/replace deliberately collapses to one cursor, as VSCode's does.
- IME / dead-key composition is not implemented (see `keyDown`).

## Conventions

- Character offsets are UTF-16 indices into `TextStorage` everywhere — never `String.Index` or scalar counts. Watch surrogate-pair boundaries.
- The editor is flipped: y grows downward.
- Movement methods must update `preferredX` (a column for vertical moves, `nil` otherwise) and call `endTypingGroup()` — `moveCursors` does both for you.
- `editor.text` materializes the whole document and is only for saving — use `editor.selectedText` or `storage.substring(_:)` elsewhere.

## Tests

One target, `vellumTests`, using Swift Testing (`@Test`, `#expect`). It covers VellumCore too, through `@testable import VellumCore`. `PerformanceTests.swift` is XCTest because only XCTest has `measure(metrics:)`. There is deliberately no UI-test target: XCUITest's permission prompt hangs unattended runs.

Gotchas, the first of which reports success while testing nothing:

- `-only-testing:` **silently runs zero tests** for Swift Testing on this Xcode version — every identifier form prints `TEST SUCCEEDED` having run nothing. It works only for XCTest classes. Run the full `just test` for Swift Testing changes.
- xcodebuild only notices a **new** source file because `scripts/ddata-slot` drops the slot's cached project description when the file set changes (why: comment in the script). If tests from a new file don't appear in `just test` output, that guard is the first thing to check.
- Tests run inside the real app (`TEST_HOST`). The `XCTestConfigurationFilePath` guard in `AppDelegate` is what keeps a test run from grabbing the machine's keyboard — don't remove it.
- Anything touching undo needs `LayoutFixture.editorInWindow` (rationale in its doc comment).
- If you touch the line-start, wrap, or search-match indexes, `IncrementalConsistencyTests` is what tells you whether you got the incremental maintenance right.
