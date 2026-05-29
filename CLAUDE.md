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
- `just lint` — `swift-format lint --recursive vellum` **and** `swiftlint lint` (requires `brew install swift-format swiftlint`). `just format` runs `swift-format` in-place.
- `just lint-full` — `just lint` + a full build piped through `swiftlint analyze` (catches analyzer-only rules like `unused_import`).
- `just xcode` — Open the `.xcodeproj` in Xcode.

Derived data goes to `./build/` (a project-local override; gitignored). The built app lives at `build/Build/Products/Debug/vellum.app`.

Running a single test: `xcodebuild test -project vellum.xcodeproj -scheme vellum -destination 'platform=macOS' -only-testing:vellumTests/vellumTests/<methodName>` (replace the suite/method as needed; same `-only-testing:` flag works for UI tests with `vellumUITests/...`).

**Two test frameworks are in play.** The unit target `vellumTests` uses **Swift Testing** (`import Testing`, `@Test func`, `#expect(...)`); the UI target `vellumUITests` uses **XCTest** (`XCTestCase`, `XCUIApplication`). Match the framework of the target you're adding to. Both targets currently contain only stub/example tests — there is no meaningful coverage yet, so don't assume existing tests guard a change.

## Architecture

This is a native macOS text editor built **directly on AppKit + Core Text**. There is no Storyboard, no XIB, no SwiftUI, and no `NSTextView`/`NSTextStorage` — `main.swift` boots `NSApplication` manually and installs `AppDelegate`. Likewise there is no `NSDocument` subclass; window controllers are owned by `AppDelegate.controllers`.

### Big-picture layering

```
main.swift
  └── AppDelegate            (app lifecycle, menu bar, document tracking)
        └── EditorWindowController  (window + scroll view + find bar; file I/O)
              ├── EditorView        (the actual text editor — custom NSView)
              │     ├── Selection                   (Selection.swift — anchor/head/affinity/preferredX)
              │     ├── KeyBindings → EditorCommand (KeyBindings.swift, Commands.swift)
              │     ├── TextLayout / layoutText()   (Layout.swift, Core Text)
              │     └── wordBoundary / wordRange    (WordBoundary.swift)
              └── FindBar           (find/replace UI strip above the editor)
```

### EditorView (the heart of the project)

`EditorView` is a custom `NSView` that implements text editing from scratch. It does **not** use `NSTextView`/`NSLayoutManager`/`NSTextStorage`. Key invariants to keep in mind when touching it:

- **Text storage** is a plain `String` (`text`). All offsets are UTF-16 indices into `text as NSString` — surrogate pairs are handled explicitly in `deleteBackward`/`deleteForward`/`moveHorizontal`.
- **Selection** lives in a single `Selection` value type (`Selection.swift`) bundling `anchor`, `head`, `affinity`, and `preferredX`. `head` is the moving end; `anchor` is the fixed end. `selectionRange == selection.range`; `hasSelection == !selection.isCaret`. All selection mutation goes through this struct so the invariants stay in one place.
- **Affinity** (`WordBoundary.swift`, also a `Selection` field) resolves the ambiguity at soft-wrap boundaries where one UTF-16 offset lives at both the end of line N and the start of line N+1. `.upstream` = render at end of previous line; `.downstream` = render at start of next line. Many movement/selection paths must thread affinity through correctly — see `moveVertical`, `moveToVisualLineEnd`, `charIndexAndAffinity`, and `TextLayout.lineIndex(forCharIndex:affinity:)`.
- **Layout cache**: `cachedLayout` is invalidated by width change or text change. `intrinsicContentSize.height` is driven by `currentLayout.totalHeight`; `syncFrameHeight()` keeps the frame consistent so the enclosing `NSScrollView` scrolls correctly. The view is `isFlipped` (y grows downward).
- **Undo/coalescing**: Single-character printable typing flows through `extendTypingGroup()` which opens an undo group and arms a 0.5s idle timer (`typingGroupIdleTimeout`) to close it. Anything else (delete, paste, caret moves, find/replace, indent) calls `endTypingGroup()` first. `replaceCharacters(in:with:coalescable:)` is the single mutation entry point — it registers the inverse op with the `UndoManager`, restores prior selection on undo, and triggers layout + search re-computation + `onChange`.
- **Search**: matches are case-insensitive substring (`NSString.range(of:options:)`), recomputed on every text change. `currentMatchIndex` is preserved across edits where possible. Highlights are painted by `draw(_:)` *under* the selection.
- **Keyboard**: `keyDown` does not delegate to `interpretKeyEvents`/`NSTextInputClient`. Instead, each `NSEvent` is turned into a `KeyChord` (`KeyBindings.swift`), looked up in the `keyBindings` table to produce an `EditorCommand` (`Commands.swift`), and dispatched through `EditorView.execute(_:)`. Events with no command binding fall back to raw `unicodeScalars` insertion. To add a keyboard-triggerable action: add a case to `EditorCommand`, a binding in `KeyBindings.installDefaults`, and a branch in `execute`. Modifier semantics follow macOS conventions (`⌘←` = visual line start, `⌥←` = previous word, `⌘↑` = document start, etc.). IME / dead-key composition is **not** implemented.
- **Indent/outdent**: operate on every logical line touched by the selection. `lineStartsTouched` walks the string explicitly (not the layout cache) because indent acts on logical, not visual, lines. Tab on a non-selection just inserts a literal `\t`.

### TextLayout (`Layout.swift`)

`layoutText` runs `CTTypesetterSuggestLineBreak` line-by-line and builds `LayoutLine` records with absolute `baselineY`/`topY` coordinates in the view's flipped space. Two subtleties:

1. **Uniform line height** is derived from the font metrics — fine for monospaced text, but mixed-size runs would need a redesign.
2. **Trailing-newline empty line**: when `text` ends in `\n` or `\r`, an extra zero-length `LayoutLine` is appended at offset `length` so the caret can sit on the "next" line.

### EditorWindowController

Each window owns one `EditorView` inside an `NSScrollView`, plus a `FindBar` pinned to the top (toggled by `findBarVisible`). `layoutContent()` is called from `windowDidResize` and on find-bar visibility changes. File I/O is plain `String(contentsOf:)` / `text.write(to:)` UTF-8; dirty tracking comes from `editor.onChange`. Find actions (`performFindAction`, `findNextAction`, etc.) are routed through the responder chain from the menu bar — they require the window controller to be in the chain (it is, because `NSWindowController` sits between `NSWindow` and `NSApplication`).

### Sandbox

The app is sandboxed (`vellum.entitlements`) with `com.apple.security.files.user-selected.read-write` — file access is granted only through `NSOpenPanel`/`NSSavePanel`, so don't add code paths that read/write arbitrary paths without going through those panels.

## Conventions

- All character offsets are UTF-16 (`NSString.length`), not `String.Index` or Unicode scalars. Be careful at surrogate-pair boundaries.
- Y coordinates inside the editor are in flipped space (y grows downward).
- Any mutation to `text` should go through `replaceCharacters(in:with:coalescable:)` so undo, layout invalidation, search re-computation, scroll-to-caret, and `onChange` all happen.
- Movement methods that change `selection.head` must update `selection.preferredX` (set to a column for vertical moves, `nil` otherwise) and call `endTypingGroup()` to close any open typing-coalesce group.
