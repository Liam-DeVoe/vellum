//
//  vellumTests.swift
//  vellumTests
//
//  Created by Liam on 5/27/26.
//

import AppKit
import Testing

@testable import vellum

struct vellumTests {

    @Test func example() async throws {
        // Write your test here and use APIs like `#expect(...)` to check expected conditions.
    }

    /// Build an editor sized so `text` soft-wraps after `columns` characters.
    @MainActor
    private func makeEditor(text: String, columns: CGFloat) -> EditorView {
        let view = EditorView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        let advance = ("a" as NSString).size(withAttributes: [.font: view.font]).width
        let width = advance * columns + 2 * view.horizontalPadding
        view.setFrameSize(NSSize(width: width, height: 100))
        view.replaceCharacters(in: NSRange(location: 0, length: 0), with: text)
        return view
    }

    @Test @MainActor func moveLeftAtSoftWrapBoundaryFlipsToPreviousLineFirst() {
        // "aaa-bbbb" in a 6.5-column view wraps after the hyphen, so offset 4
        // is both end-of-line-1 and start-of-line-2.
        let view = makeEditor(text: "aaa-bbbb", columns: 6.5)

        // Caret rendered at the start of line 2 (downstream): the first left
        // press flips to the end of line 1 without moving, the second crosses
        // the hyphen.
        view.setCaret(4, affinity: .downstream)
        view.execute(.moveLeft(extending: false))
        #expect(view.caret == 4)
        view.execute(.moveLeft(extending: false))
        #expect(view.caret == 3)

        // Arrowing left out of line 2 stops at the start of line 2, then at
        // the end of line 1 (the flip), then crosses the hyphen.
        view.setCaret(5, affinity: .downstream)
        view.execute(.moveLeft(extending: false))
        #expect(view.caret == 4)
        #expect(view.caretAffinity == .downstream)
        view.execute(.moveLeft(extending: false))
        #expect(view.caret == 4)
        #expect(view.caretAffinity == .upstream)
        view.execute(.moveLeft(extending: false))
        #expect(view.caret == 3)
    }

    @Test @MainActor func moveLeftAtHardNewlineDoesNotFlip() {
        let view = makeEditor(text: "aaa\nbbb", columns: 6.5)
        view.setCaret(4, affinity: .downstream)
        view.execute(.moveLeft(extending: false))
        #expect(view.caret == 3)
    }

    @Test @MainActor func moveLeftWithinWrappedLineLandsAtItsStart() {
        // "aaaaaa" in a 4.5-column view wraps as "aaaa" / "aa"; offset 4 is
        // the soft-wrap boundary. Left from inside line 2 lands at the start
        // of line 2 (downstream), not at the end of line 1.
        let view = makeEditor(text: "aaaaaa", columns: 4.5)
        view.setCaret(5, affinity: .downstream)
        view.execute(.moveLeft(extending: false))
        #expect(view.caret == 4)
        #expect(view.caretAffinity == .downstream)
    }

    /// Lay out `text` in a view `columns` characters wide (monospace).
    @MainActor
    private func makeLayout(text: String, columns: CGFloat) -> TextLayout {
        let font = NSFont.monospacedSystemFont(ofSize: 14, weight: .regular)
        let advance = ("a" as NSString).size(withAttributes: [.font: font]).width
        return layoutText(text, font: font, width: advance * columns, topInset: 0, bottomInset: 0)
    }

    @Test @MainActor func upstreamAffinityResolvesSoftWrapBoundaryOnly() {
        // "aaa-bbbb" wraps after the hyphen; offset 4 is the soft boundary.
        let soft = makeLayout(text: "aaa-bbbb", columns: 6.5)
        #expect(soft.lines.count == 2)
        #expect(soft.lines[0].endsInSoftWrap)
        #expect(!soft.lines[1].endsInSoftWrap)
        #expect(soft.lineIndex(forCharIndex: 4, affinity: .downstream) == 1)
        #expect(soft.lineIndex(forCharIndex: 4, affinity: .upstream) == 0)

        // At a hard newline the same offset is unambiguous: upstream affinity
        // must be ignored, not render the caret on the previous line.
        let hard = makeLayout(text: "aaa\nbbb", columns: 6.5)
        #expect(hard.lines.count == 2)
        #expect(!hard.lines[0].endsInSoftWrap)
        #expect(hard.lineIndex(forCharIndex: 4, affinity: .downstream) == 1)
        #expect(hard.lineIndex(forCharIndex: 4, affinity: .upstream) == 1)
    }

}
