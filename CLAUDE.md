# CLAUDE.md

vellum is a fork of macOS TextEdit's plaintext mode, built for more control over a few behaviors. For anything not specified here or in the task (caret movement, selection, word boundaries, keybindings, find/replace, file handling, defaults), **match TextEdit**.

It's built directly on AppKit + Core Text. No Storyboard, XIB, SwiftUI, `NSTextView`, `NSTextStorage`, `NSLayoutManager`, or `NSDocument`.

**Performance rule: nothing on a keystroke or paint path may scale with document size.** The editor must stay responsive on million-line files. If the cost of something on a 1M-line file isn't obvious, add a `just bench` case.

## Commands

Everything goes through `just` (`just --list` for recipes). Parallel `just` runs are safe. Each build gets its own derived-data slot; `scripts/ddata-slot --root` prints the pool root, and the app is at `<root>/build/Build/Products/Debug/vellum.app`.

## Architecture

The editor engine is the local Swift package `VellumCore/`. The app target only holds the document window and file handling.

```
vellum app
  AppDelegate                  (lifecycle, menu bar, document tracking)
    └── EditorWindowController (one window holding an EditorPane; file I/O, save prompts)
          └── ImageDocument    (the file format: text, then a block of images)

VellumCore
  EditorPane                   (scroll view + EditorView + FindBar; the find actions)
    ├── EditorView             (the actual editor — a custom NSView)
    │     ├── TextStorage        (UTF-16 buffer + line index)
    │     ├── TextLayoutEngine   (rows, on demand)
    │     │     ├── WrapIndex    (visual ↔ logical mapping)
    │     │     └── EmbedSet     (whole lines drawn by host views; the caret skips them)
    │     ├── SelectionSet       (every cursor, sorted/merged)
    │     ├── EditBatch          (one undoable edit across every cursor)
    │     ├── LineOperations     (indent / outdent / delete-line planning)
    │     ├── SearchIndex        (find matches, patched on every edit)
    │     ├── CaretLayers        (blinking carets + drop caret)
    │     ├── KeyBindings → EditorCommand
    │     └── WordBoundary
    └── FindBar
  ImageLines                   (keeps an editor's image lines shown, looking only at edited lines)
    ├── ImageLine              (the `![](name)` line syntax)
    ├── ImageEmbedView         (draws one image as an embed)
    ├── PasteboardImage        (the images a paste or drop carries)
    └── CopiedText             (copied text with images, in every form other apps take)
```

A document can hold images. A pasted or dropped image is stored in the document's own file, after the text, and the text shows it with a line reading `![](name)`. `ImageDocument` documents the format. The file is still saved as `.txt`, so other editors show the text followed by a block of base64.

Keep the `public` surface to what an embedding app needs. Hooks for embedding apps (`theme`, `onSelectionChange`, `commandInterceptor`, etc.) default to vellum's behavior, and `ExtensionPointTests` pins each one.

Each component documents its contract and invariants in doc comments at its definition. Read those before changing it. Rules that span files:

- **Every text mutation goes through `EditorView.replaceCharacters(in:primary:actionName:coalescable:)`.** Don't add another mutation path.
- Multi-cursor follows VSCode, since TextEdit has none. Find/replace collapses to one cursor, like VSCode.
- IME / dead-key composition is not implemented (see `keyDown`).

## Conventions

- Character offsets are UTF-16 indices into `TextStorage` everywhere, never `String.Index` or scalar counts. Watch surrogate pairs.
- The editor is flipped: y grows downward.
- Movement methods must update `preferredX` (a column for vertical moves, `nil` otherwise) and call `endTypingGroup()`. `moveCursors` does both.
- `editor.text` materializes the whole document; use it only for saving. Elsewhere use `editor.selectedText` or `storage.substring(_:)`.

## Tests

One target, `vellumTests`, using Swift Testing. It covers VellumCore via `@testable import VellumCore`. `PerformanceTests.swift` is XCTest because it needs `measure(metrics:)`. There's no UI-test target on purpose: XCUITest's permission prompt hangs unattended runs.

Gotchas:

- **`-only-testing:` silently runs zero Swift Testing tests** and still prints `TEST SUCCEEDED`. It only works for XCTest classes. Use the full `just test`.
- If tests in a new file don't show up in `just test`, check the new-file guard in `scripts/ddata-slot`.
- Tests run inside the real app (`TEST_HOST`). Don't remove the `XCTestConfigurationFilePath` guard in `AppDelegate`; it stops test runs from grabbing the keyboard.
- Anything touching undo needs `LayoutFixture.editorInWindow`.
- If you touch the line-start, wrap, or search-match indexes, `IncrementalConsistencyTests` is what catches mistakes in their incremental updates.
