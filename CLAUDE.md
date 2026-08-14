# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project goal

vellum is, at heart, a **fork of macOS TextEdit** — built because TextEdit in plaintext mode is great but a few of its behaviors needed more control. The guiding principle: **default to TextEdit semantics wherever behavior isn't otherwise specified.** When implementing or changing anything user-facing (caret movement, selection, word boundaries, keybindings, find/replace, file handling, defaults), and there's no explicit decision recorded here or in the task, match what TextEdit does.

## Commands

Development is driven through `just` recipes that wrap `xcodebuild`:

- `just build` — Debug build with output filtered to errors/warnings only. `just build --config release` builds Release (case-insensitive); `just build --verbose` shows the full unfiltered `xcodebuild` log (use when the build itself misbehaves). Flags combine in any order.
- `just run` — Build + open the resulting `.app`.
- `just test` — Run unit + UI tests via `xcodebuild test -destination platform=macOS`.
- `just clean` — Wipe the local `build/` derived data (does not touch `~/Library/Developer/Xcode/DerivedData`).
- `just bench` — performance harness (`Benchmarks/main.swift`), compiled straight from the app sources so it can't drift from what ships. `just bench --huge` adds million-line corpora; `just bench --file <path>` measures a real document. It generates its own deterministic corpora covering both short unwrapped lines and long heavily-wrapped ones, since those stress completely different paths.
- `just lint` — `swift-format lint --recursive vellum` **and** `swiftlint lint` (requires `brew install swift-format swiftlint`). `just format` runs `swift-format` in-place.
- `just lint-full` — `just lint` + a full build piped through `swiftlint analyze` (catches analyzer-only rules like `unused_import`).
- `just xcode` — Open the `.xcodeproj` in Xcode.

Derived data goes to `./build/` (a project-local override; gitignored). The built app lives at `build/Build/Products/Debug/vellum.app`.

Running a single test: `xcodebuild test -project vellum.xcodeproj -scheme vellum -destination 'platform=macOS' -only-testing:vellumTests/vellumTests/<methodName>` (replace the suite/method as needed; same `-only-testing:` flag works for UI tests with `vellumUITests/...`).

**Two test frameworks are in play.** The unit target `vellumTests` uses **Swift Testing** (`import Testing`, `@Test func`, `#expect(...)`); the UI target `vellumUITests` uses **XCTest** (`XCTestCase`, `XCUIApplication`). Match the framework of the target you're adding to.

`vellumTests` covers soft-wrap caret semantics and the incremental indexes; `vellumUITests` is still stubs. Two things to know when writing unit tests:

- The unit tests run **inside the real app** (`TEST_HOST` in the project settings). `AppDelegate` skips opening a document window when `XCTestConfigurationFilePath` is set, which is what stops a test run from taking over the machine's keyboard. Don't remove that guard.
- Anything touching undo needs `LayoutFixture.editorInWindow`, because `NSView.undoManager` resolves through the responder chain. The fixture installs an undo manager with `groupsByEvent = false` so grouping is exactly what the editor asked for. Relying on the default per-run-loop grouping does not work under a parallel test runner.

## Architecture

This is a native macOS text editor built **directly on AppKit + Core Text**. There is no Storyboard, no XIB, no SwiftUI, and no `NSTextView`/`NSTextStorage` — `main.swift` boots `NSApplication` manually and installs `AppDelegate`. Likewise there is no `NSDocument` subclass; window controllers are owned by `AppDelegate.controllers`.

### Big-picture layering

```
main.swift
  └── AppDelegate            (app lifecycle, menu bar, document tracking)
        └── EditorWindowController  (window + scroll view + find bar; file I/O)
              ├── EditorView        (the actual text editor — custom NSView)
              │     ├── TextStorage                 (TextStorage.swift — UTF-16 buffer + line index)
              │     ├── TextLayoutEngine            (TextLayoutEngine.swift — rows, on demand)
              │     │     └── WrapIndex             (WrapIndex.swift — visual ↔ logical mapping)
              │     ├── Selection                   (Selection.swift — anchor/head/affinity/preferredX)
              │     ├── KeyBindings → EditorCommand (KeyBindings.swift, Commands.swift)
              │     └── wordBoundary / wordRange    (WordBoundary.swift)
              └── FindBar           (find/replace UI strip above the editor)
```

### The performance rule

**Nothing on a keystroke or paint path may be proportional to document size.** The editor is expected to stay responsive on files of a million lines and up, and essentially every interesting design decision below follows from that one constraint. When adding anything, ask what it costs on a 1M-line file, and add a case to `just bench` if the answer isn't obvious.

Three layers exist purely to hold that line:

- **`TextStorage`** keeps the text as a flat `[UInt16]` plus an array of logical line start offsets, maintained incrementally. The UTF-16 array is not an optimization detail: bridging a Swift `String` to `NSString` and calling `character(at:)` has to convert UTF-8 to UTF-16, and that conversion is linear per call the moment the document contains one non-ASCII character.
- **`WrapIndex`** maps visual rows to logical lines and back in O(log n) via a Fenwick tree over per-line row counts. When nothing wraps it short-circuits to an identity mapping and does no work at all.
- **`TextLayoutEngine`** builds `CTLine` objects only for rows someone asks about, and caches them. Building every line up front is what made a large document cost hundreds of megabytes and a second to open.

### EditorView (the heart of the project)

`EditorView` is a custom `NSView` that implements text editing from scratch. It does **not** use `NSTextView`/`NSLayoutManager`/`NSTextStorage`. Key invariants to keep in mind when touching it:

- **Text storage** is a `TextStorage`, not a `String`. All offsets are UTF-16 indices into it — surrogate pairs are handled explicitly in `deleteBackward`/`deleteForward`/`moveHorizontal`. `editor.text` materialises the whole document and is only for saving; use `editor.selectedText` or `storage.substring(_:)` anywhere else.
- **Selection** lives in a single `Selection` value type (`Selection.swift`) bundling `anchor`, `head`, `affinity`, and `preferredX`. `head` is the moving end; `anchor` is the fixed end. `selectionRange == selection.range`; `hasSelection == !selection.isCaret`. All selection mutation goes through this struct so the invariants stay in one place.
- **Affinity** (`WordBoundary.swift`, also a `Selection` field) resolves the ambiguity at soft-wrap boundaries where one UTF-16 offset lives at both the end of row N and the start of row N+1. `.upstream` = render at end of previous row; `.downstream` = render at start of next row. Many movement/selection paths must thread affinity through correctly — see `moveToRow`, `moveToVisualLineEnd`, `charIndexAndAffinity`, and `TextLayoutEngine.visualIndex(forCharIndex:affinity:)`.
- **Layout** is owned by `TextLayoutEngine` and updated in place: `replaceCharacters` hands the engine the range of logical lines the edit rewrote and only those get re-measured. Width and font changes re-measure everything. `intrinsicContentSize.height` is driven by `engine.totalHeight`; `syncFrameHeight()` keeps the frame consistent so the enclosing `NSScrollView` scrolls correctly. The view is `isFlipped` (y grows downward).
- **Drawing is clipped to the viewport.** `draw(_:)` intersects its dirty rect with `visibleRect` and paints only the rows in it, and selection and search highlights are computed for those rows alone. The document view is as tall as the whole document, so an unclipped paint means touching every line in the file.
- **Undo/coalescing**: Single-character printable typing flows through `extendTypingGroup()` which opens an undo group and arms a 0.5s idle timer (`typingGroupIdleTimeout`) to close it. Anything else (delete, paste, caret moves, find/replace, indent) calls `endTypingGroup()` first. `replaceCharacters(in:with:coalescable:)` is the single mutation entry point — it registers the inverse op with the `UndoManager`, restores prior selection on undo, and triggers layout + search re-computation + `onChange`.
- **Search**: matches are case-insensitive substring (`NSString.range(of:options:)`) over a no-copy `NSString` view of the UTF-16 buffer. Changing the query scans the whole document; an *edit* does not — `updateSearchMatches(replacing:withLength:)` keeps matches before the edit, shifts the ones after it, and rescans only a window around it. `currentMatchIndex` is preserved across edits where possible. Highlights are painted by `draw(_:)` *under* the selection, and the visible subset is found by binary search.
- **Keyboard**: `keyDown` does not delegate to `interpretKeyEvents`/`NSTextInputClient`. Instead, each `NSEvent` is turned into a `KeyChord` (`KeyBindings.swift`), looked up in the `keyBindings` table to produce an `EditorCommand` (`Commands.swift`), and dispatched through `EditorView.execute(_:)`. Events with no command binding fall back to raw `unicodeScalars` insertion. To add a keyboard-triggerable action: add a case to `EditorCommand`, a binding in `KeyBindings.installDefaults`, and a branch in `execute`. Modifier semantics follow macOS conventions (`⌘←` = visual line start, `⌥←` = previous word, `⌘↑` = document start, etc.). IME / dead-key composition is **not** implemented.
- **Indent/outdent**: operate on every logical line touched by the selection, as a *single* replacement over the whole span (`applySpanRewrite`) rather than one edit per line. Doing it per line makes indenting a large selection cost the selection times the document, and splits it into one undo step per line. Indent acts on logical, not visual, lines. Tab on a non-selection just inserts a literal `\t`.

### TextLayoutEngine (`TextLayoutEngine.swift`)

Rows are produced on demand. `visualLine(at:)` resolves a row to a logical line and segment through `WrapIndex`, and `ctLine(at:)` typesets that row's text only when someone asks for it. Points worth knowing:

1. **Uniform line height** is derived from the font metrics — fine for monospaced text, but mixed-size runs would need a redesign. It's also what makes row geometry arithmetic: `topY` is `index * lineHeight`, so finding the rows in a rect is a division rather than a search, and no row needs to store its own y coordinate.
2. **Wrap positions** are held for every logical line, but finding them is usually cheap. A line whose width can't possibly exceed the container is one row with no measurement at all. A fixed-pitch line of plain ASCII is wrapped by `arithmeticBreaks`, which divides rather than typesets, breaking after the last space or hyphen in reach and letting trailing spaces hang. Everything else falls back to `CTTypesetterSuggestLineBreak` for that one line. The fallback costs roughly 40µs a line, which is the difference between opening a large wrapped document instantly and waiting most of a second.
3. **Row ranges** include the line terminator on a logical line's last segment, so selection fills to the end of the line. `contentRange` excludes it and is what the row's `CTLine` covers. String indices inside a `CTLine` are relative to its **logical line's** start, not the row's.
4. **Trailing-newline empty line**: a document ending in a terminator gets a final zero-length logical line from `TextStorage`, so the caret can sit on the row below the last row of text.

### EditorWindowController

Each window owns one `EditorView` inside an `NSScrollView`, plus a `FindBar` pinned to the top (toggled by `findBarVisible`). `layoutContent()` is called from `windowDidResize` and on find-bar visibility changes. File I/O is plain `String(contentsOf:)` / `text.write(to:)` UTF-8; dirty tracking comes from `editor.onChange`. Find actions (`performFindAction`, `findNextAction`, etc.) are routed through the responder chain from the menu bar — they require the window controller to be in the chain (it is, because `NSWindowController` sits between `NSWindow` and `NSApplication`).

## Conventions

- All character offsets are UTF-16, not `String.Index` or Unicode scalars. Be careful at surrogate-pair boundaries.
- Y coordinates inside the editor are in flipped space (y grows downward).
- Any mutation to the text should go through `replaceCharacters(in:with:coalescable:)` so undo, incremental relayout, the search index, scroll-to-caret, and `onChange` all happen.
- Three indexes are maintained incrementally: line starts, wrap positions, and search matches. Each has an obvious from-scratch equivalent, and `IncrementalConsistencyTests` checks the fast path against it under thousands of random edits. If you touch any of them, that suite is the thing that will tell you whether you got it right.
- Movement methods that change `selection.head` must update `selection.preferredX` (set to a column for vertical moves, `nil` otherwise) and call `endTypingGroup()` to close any open typing-coalesce group.
