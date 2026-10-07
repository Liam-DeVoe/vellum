import AppKit
import Testing

@testable import VellumCore
@testable import vellum

/// `TextLayoutEngine` on its own, without an editor around it. The check that
/// its incremental updates agree with a rebuild lives in
/// `IncrementalConsistencyTests`.
struct LayoutEngineTests {

    @Test @MainActor func upstreamAffinityResolvesSoftWrapBoundaryOnly() {
        // "aaa-bbbb" wraps after the hyphen; offset 4 is the soft boundary.
        let soft = LayoutFixture.engine(text: "aaa-bbbb", columns: 6.5)
        #expect(soft.visualLineCount == 2)
        #expect(soft.visualLine(at: 0).endsInSoftWrap)
        #expect(!soft.visualLine(at: 1).endsInSoftWrap)
        #expect(soft.visualIndex(forCharIndex: 4, affinity: .downstream) == 1)
        #expect(soft.visualIndex(forCharIndex: 4, affinity: .upstream) == 0)

        // At a hard newline the same offset is unambiguous: upstream affinity
        // must be ignored, not render the caret on the previous line.
        let hard = LayoutFixture.engine(text: "aaa\nbbb", columns: 6.5)
        #expect(hard.visualLineCount == 2)
        #expect(!hard.visualLine(at: 0).endsInSoftWrap)
        #expect(hard.visualIndex(forCharIndex: 4, affinity: .downstream) == 1)
        #expect(hard.visualIndex(forCharIndex: 4, affinity: .upstream) == 1)
    }

    @Test @MainActor func rowsTileTheDocumentInOrder() {
        let engine = LayoutFixture.engine(
            text: "the quick brown fox\njumps\n\nover the lazy dog\n",
            columns: 7.5
        )
        var expected = 0
        for row in 0..<engine.visualLineCount {
            let line = engine.visualLine(at: row)
            #expect(line.range.location == expected, "gap before row \(row)")
            expected = line.range.location + line.range.length
        }
        #expect(expected == engine.storage.length)
    }

    /// Whitespace past the wrap edge hangs rather than widening the row, so no
    /// part of a row, and no caret position in it, reaches past the container.
    @Test(arguments: LayoutFixture.hangingWhitespaceTexts, LayoutFixture.hangingWhitespaceColumns)
    @MainActor
    func rowGeometryStaysInsideTheTextContainer(text: String, columns: CGFloat) {
        let engine = LayoutFixture.engine(text: text, columns: columns)
        for v in 0..<engine.visualLineCount {
            let row = engine.visualLine(at: v)
            #expect(engine.width(ofRow: row) <= engine.wrapWidth)
            let rowEnd = row.range.location + row.range.length
            for offset in row.range.location...rowEnd {
                #expect(engine.xOffset(ofCharIndex: offset, inRow: row) <= engine.wrapWidth)
            }
        }
    }
}
