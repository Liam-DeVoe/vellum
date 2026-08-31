# CLAUDE.md

vellum is, at heart, a **fork of macOS TextEdit** — built because TextEdit in plaintext mode is great but a few of its behaviors needed more control. Wherever behavior isn't specified here or in the task — caret movement, selection, word boundaries, keybindings, find/replace, file handling, defaults — **match what TextEdit does**.

## Commands

Everything goes through `just`:

- `just build` — Debug build, output filtered to errors/warnings. `--config release` builds Release; `--verbose` shows the full xcodebuild log.
- `just run` — build and open the app.
- `just test` — run `vellumTests`.
- `just bench` — single-operation timings (`Benchmarks/main.swift`, compiled from the app sources so it can't drift). `--huge` adds million-line corpora; `--file <path>` measures a real document.
- `just perf` — whole-workload CPU numbers (typing burst, scrolling, find-as-you-type) via `EditorPerformanceTests`, run against Release; Debug numbers are `-Onone` noise. `Benchmarks/perf_report.py` extracts the numbers from the `.xcresult`. No checked-in baselines — compare against a previous run.
- `just lint` / `just format` — swift-format + swiftlint (`brew install swift-format swiftlint`). `just lint-full` adds `swiftlint analyze` for analyzer-only rules.
- `just clean` — wipe this checkout's derived-data slots. `just xcode` — open the project.

Derived data lives in a slot pool under `$TMPDIR` (`scripts/ddata-slot --root` prints the root). Every build-running recipe takes an exclusive slot, so parallel `just build`/`just test` invocations (e.g. from parallel agents) are safe with no coordination. The built app is at `<pool-root>/build/Build/Products/Debug/vellum.app`.

## Tests

One target, `vellumTests`, using Swift Testing (`@Test`, `#expect`). The one exception is `PerformanceTests.swift`, which is XCTest because only XCTest has `measure(metrics:)`. There is deliberately no UI-test target: XCUITest's permission prompt hangs unattended runs.

Gotchas:

- `-only-testing:` **silently runs zero tests** for Swift Testing on this Xcode version — every identifier form prints `TEST SUCCEEDED` having run nothing. It works only for XCTest classes (e.g. `-only-testing:vellumTests/EditorPerformanceTests`). Run the full `just test` for Swift Testing changes.
- Tests run inside the real app (`TEST_HOST`). `AppDelegate` skips opening a document window when `XCTestConfigurationFilePath` is set — that guard is what keeps a test run from grabbing the machine's keyboard. Don't remove it.
- Anything touching undo needs `LayoutFixture.editorInWindow`: `NSView.undoManager` resolves through the responder chain, and the fixture installs a manager with `groupsByEvent = false`, which the parallel test runner requires.
- Three indexes are maintained incrementally: line starts, wrap positions, and search matches. `IncrementalConsistencyTests` checks each against its from-scratch equivalent under thousands of random edits. If you touch any of them, that suite is what tells you whether you got it right.

## Architecture

Built directly on AppKit + Core Text. No Storyboard, XIB, or SwiftUI; no `NSTextView`, `NSTextStorage`, `NSLayoutManager`, or `NSDocument`. `main.swift` boots `NSApplication` manually, and `AppDelegate.controllers` owns the window controllers.

```
AppDelegate                  (lifecycle, menu bar, document tracking)
  └── EditorWindowController (window + scroll view + find bar; file I/O)
        ├── EditorView       (the actual editor — a custom NSView)
        │     ├── TextStorage        (UTF-16 buffer + line index)
        │     ├── TextLayoutEngine   (rows, on demand)
        │     │     └── WrapIndex    (visual ↔ logical mapping)
        │     ├── SelectionSet       (every cursor, sorted/merged)
        │     │     └── Selection    (anchor/head/affinity/preferredX)
        │     ├── KeyBindings → EditorCommand
        │     └── WordBoundary
        └── FindBar
```

**The performance rule: nothing on a keystroke or paint path may be proportional to document size.** The editor must stay responsive on million-line files, and essentially every design decision follows from that constraint. When adding anything, ask what it costs on a 1M-line file, and add a `just bench` case if the answer isn't obvious.

- `TextStorage` holds the text as a flat `[UInt16]` plus incrementally maintained line starts. UTF-16 is not incidental: `character(at:)` on a bridged Swift `String` is linear per call once the document contains one non-ASCII character.
- `WrapIndex` maps visual rows ↔ logical lines in O(log n) via a Fenwick tree, short-circuiting to an identity mapping when nothing wraps.
- `TextLayoutEngine` builds and caches `CTLine`s only for rows someone asks about. Line height is uniform (from font metrics), so row geometry is arithmetic — mixed-size runs would need a redesign. String indices inside a `CTLine` are relative to its **logical line's** start, not the row's.

### EditorView invariants

- All offsets are UTF-16 indices into `TextStorage`; watch surrogate-pair boundaries. `editor.text` materializes the whole document and is only for saving — use `editor.selectedText` or `storage.substring(_:)` elsewhere.
- Cursors live in a `SelectionSet`: `Selection` values (`anchor` = fixed end, `head` = moving end) plus a primary index, always sorted by position and pairwise disjoint — anything overlapping or touching merges, and `SelectionSet.init` is the only place that establishes this. Downstream code depends on the order: batched edits apply back to front, painting binary-searches for the cursors on a row.
- **Affinity** resolves the soft-wrap ambiguity where one offset sits at both the end of row N and the start of row N+1: `.upstream` renders at the end of the previous row, `.downstream` at the start of the next. Movement and selection paths must thread it through correctly.
- **Every text mutation goes through `replaceCharacters(in:primary:coalescable:)`**, which takes a list of `TextEdit`s (one-range `replaceCharacters(in:with:coalescable:)` is a wrapper on it). It sorts the edits, unions any that overlap, applies them back to front, registers **one** inverse operation for the batch, re-measures only the logical lines the edits rewrote, updates the search index, scrolls to the caret, and fires `onChange` once.
- Undo coalescing: single-character typing flows through `extendTypingGroup()`, which an idle timer closes. Everything else — delete, paste, caret moves, find/replace, indent — calls `endTypingGroup()` first.
- `draw(_:)` paints exactly the dirty rect, computing selection and search highlights for those rows alone. Offscreen renders (`cacheDisplay`, printing) must be painted honestly — clamping to `visibleRect` is what caused blank-after-scroll bugs.
- Keyboard: `keyDown` does not use `interpretKeyEvents`/`NSTextInputClient`. Each event becomes a `KeyChord`, is looked up in the `keyBindings` table to get an `EditorCommand`, and dispatched via `execute(_:)`; unbound events insert their raw scalars. To add an action: a case in `EditorCommand`, a binding in `KeyBindings.installDefaults`, a branch in `execute`. IME / dead-key composition is **not** implemented.
- Search is incremental: a fresh query scans the document once, then find-as-you-type refines the existing match list and an edit rescans only a window around itself.
- Indent/outdent rewrite each run of consecutive touched logical lines as a **single** replacement (`applySpanRewrite`) — per-line edits would cost selection × document and produce one undo step per line. Cursors far apart give separate runs rather than one edit spanning everything between them, and a line two cursors share is indented once.

### Multiple cursors

TextEdit has no multi-cursor mode, so this follows VSCode.

- ⌥⇧↑ / ⌥⇧↓ (`addCursors(rowDelta:)`): *every* cursor spawns a copy one visual row away and copies landing on an existing cursor merge, which is what makes holding the key grow the block from the moving end. The copy inherits the source's `preferredX`, so a run of short rows doesn't drag the column left. Escape collapses to the primary — the cursor the user started from, which `SelectionSet` tracks through every sort and merge. A plain click collapses because `setCaret`/`setSelection` build a one-element set.
- Editing runs at every cursor: each contributes a `TextEdit`, and a cursor with nothing to do (backspace at offset 0) contributes a *no-op* edit at its own position, which is what keeps it in the set and correctly placed afterwards. Movement runs at every cursor through `moveCursors`; affinity and `preferredX` are per-cursor.
- Copy/cut join the selections with newlines, one line per cursor. Paste distributes a clipboard of exactly as many lines as there are cursors, one each, and otherwise inserts the whole text at every cursor — so a copy from N cursors pastes back into N. `pasteText(_:)` is the seam that tests this without the shared pasteboard.
- Find/replace deliberately collapses to one cursor: every find action routes through `setSelection`. VSCode's find is likewise single-selection without Select All Occurrences, which this editor doesn't have.
- Cost: a keystroke is O(cursors) storage edits, each costing what a single-cursor keystroke costs. That per-edit cost is *not* flat in the document — `TextStorage.replace` memmoves the buffer tail and shifts the line index past the edit, and `updateSearchMatches` rewrites the match list. `just bench` on 1M short lines: 0.55 ms at one cursor, 21.7 ms at fifty. Painting and caret layers stay viewport-bounded because both binary-search `SelectionSet` for the cursors on the rows being drawn. If the typing number ever matters, coalesce runs of nearby edits into one span rewrite the way `applySpanRewrite` does — don't add a second mutation path.

## Conventions

- Character offsets are UTF-16 everywhere — never `String.Index` or scalar counts.
- The editor is flipped: y grows downward.
- Movement methods transform each cursor and must update `preferredX` (a column for vertical moves, `nil` otherwise) and call `endTypingGroup()`. `moveCursors` does both for you.
