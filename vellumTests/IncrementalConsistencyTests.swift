import AppKit
import Testing

@testable import vellum

/// The editor keeps three derived indexes up to date as the text changes: the
/// storage's line starts, the layout engine's wrap positions, and the list of
/// search matches. Each has a cheap incremental path and an obvious from-scratch
/// path, and the incremental one is only worth having if the two never disagree.
/// These tests hammer the incremental paths with random edits and compare.
struct IncrementalConsistencyTests {

    // MARK: - Helpers

    /// Deterministic generator, so a failure is reproducible from the seed.
    struct SplitMix64: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    /// Includes both newline flavours so edits land in the middle of "\r\n"
    /// pairs, which is where line-index bookkeeping is easiest to get wrong.
    static let alphabet: [Character] = [
        "a", "b", "c", " ", "-", "\n", "\n", "\r", "\r\n", "\t", "é", "🙂",
    ]

    static func randomInsert(_ rng: inout SplitMix64, maxLength: Int = 5) -> String {
        var out = ""
        for _ in 0..<Int.random(in: 0...maxLength, using: &rng) {
            out.append(alphabet.randomElement(using: &rng)!)
        }
        return out
    }

    /// Line starts computed by scanning the whole document, independent of any
    /// incremental bookkeeping.
    static func referenceLineStarts(_ text: String) -> [Int] {
        let units = Array(text.utf16)
        var starts = [0]
        var i = 0
        while i < units.count {
            let c = units[i]
            i += 1
            if c == 0x0A {
                starts.append(i)
            } else if c == 0x0D {
                if i < units.count && units[i] == 0x0A { i += 1 }
                starts.append(i)
            }
        }
        return starts
    }

    // MARK: - Storage

    @Test func lineIndexMatchesFullRescanAfterRandomEdits() {
        var rng = SplitMix64(state: 0x5EED_1234)
        let storage = TextStorage("first\nsecond\r\nthird\rfourth")
        var reference = storage.string

        for step in 0..<3000 {
            let location = Int.random(in: 0...storage.length, using: &rng)
            let length = Int.random(in: 0...min(6, storage.length - location), using: &rng)
            let insert = Self.randomInsert(&rng)

            let range = NSRange(location: location, length: length)
            storage.replace(range, with: insert)
            reference = (reference as NSString).replacingCharacters(in: range, with: insert)

            #expect(storage.string == reference, "text diverged at step \(step)")
            #expect(
                storage.lineStarts == Self.referenceLineStarts(reference),
                "line index diverged at step \(step)"
            )
        }
    }

    @Test func lineIndexLookupsAgreeWithLineRanges() {
        let storage = TextStorage("alpha\nbeta\r\ngamma\rdelta\n")
        // Every offset must resolve to the line whose range actually contains it,
        // and the ranges must tile the document with no gaps or overlaps.
        var expectedStart = 0
        for line in 0..<storage.lineCount {
            let range = storage.lineRange(line)
            #expect(range.location == expectedStart)
            for offset in range.location..<(range.location + max(1, range.length))
            where offset < storage.length {
                #expect(storage.lineIndex(containing: offset) == line)
            }
            expectedStart = range.location + range.length
        }
        #expect(expectedStart == storage.length)
        #expect(storage.lineIndex(containing: storage.length) == storage.lineCount - 1)
    }

    @Test func documentEndingInNewlineHasTrailingEmptyLine() {
        let storage = TextStorage("a\n")
        #expect(storage.lineCount == 2)
        #expect(storage.lineRange(1) == NSRange(location: 2, length: 0))

        let crlf = TextStorage("a\r\n")
        #expect(crlf.lineCount == 2)
        #expect(crlf.lineRange(1) == NSRange(location: 3, length: 0))

        #expect(TextStorage("").lineCount == 1)
    }

    // MARK: - Layout engine

    /// Compares every row and every offset of an incrementally updated engine
    /// against one built fresh from the same text.
    @MainActor
    static func expectEngineMatchesRebuild(
        _ engine: TextLayoutEngine,
        columns: CGFloat,
        step: Int
    ) {
        let text = engine.storage.string
        let fresh = LayoutFixture.engine(text: text, columns: columns)

        #expect(
            engine.visualLineCount == fresh.visualLineCount,
            "row count diverged at step \(step) for \(text.debugDescription)"
        )
        guard engine.visualLineCount == fresh.visualLineCount else { return }

        for row in 0..<engine.visualLineCount {
            let a = engine.visualLine(at: row)
            let b = fresh.visualLine(at: row)
            #expect(a.range == b.range, "row \(row) range diverged at step \(step)")
            #expect(
                a.contentRange == b.contentRange,
                "row \(row) content diverged at step \(step)"
            )
            #expect(
                a.endsInSoftWrap == b.endsInSoftWrap,
                "row \(row) wrap flag diverged at step \(step)"
            )
            #expect(a.logicalLine == b.logicalLine)
            #expect(a.segment == b.segment)
        }

        for offset in 0...engine.storage.length {
            #expect(
                engine.visualIndex(forCharIndex: offset, affinity: .downstream)
                    == fresh.visualIndex(forCharIndex: offset, affinity: .downstream),
                "downstream row for offset \(offset) diverged at step \(step)"
            )
            #expect(
                engine.visualIndex(forCharIndex: offset, affinity: .upstream)
                    == fresh.visualIndex(forCharIndex: offset, affinity: .upstream),
                "upstream row for offset \(offset) diverged at step \(step)"
            )
            #expect(engine.isSoftWrapBoundary(offset) == fresh.isSoftWrapBoundary(offset))
        }
    }

    @Test @MainActor func wrapIndexMatchesRebuildAfterRandomEdits() {
        var rng = SplitMix64(state: 0xC0FF_EE01)
        let columns: CGFloat = 8.5
        let storage = TextStorage("the quick brown fox\njumps over\nthe lazy dog")
        let engine = LayoutFixture.engine(storage: storage, columns: columns)

        for step in 0..<400 {
            let location = Int.random(in: 0...storage.length, using: &rng)
            let length = Int.random(in: 0...min(6, storage.length - location), using: &rng)
            let insert = Self.randomInsert(&rng, maxLength: 6)

            let result = storage.replace(
                NSRange(location: location, length: length),
                with: insert
            )
            engine.applyEdit(result)

            Self.expectEngineMatchesRebuild(engine, columns: columns, step: step)
        }
    }

    @Test @MainActor func wrapIndexSurvivesLineCountChangesInWrappedDocument() {
        // Long lines guarantee most rows are soft-wrapped, so the Fenwick tree
        // is actually in play rather than the identity fast path.
        let columns: CGFloat = 6.5
        let storage = TextStorage(String(repeating: "abcdefghij ", count: 12))
        let engine = LayoutFixture.engine(storage: storage, columns: columns)
        #expect(engine.visualLineCount > storage.lineCount)

        // Splitting and rejoining lines exercises the splice path.
        for step in 0..<40 {
            let at = (step * 17) % max(1, storage.length)
            engine.applyEdit(storage.replace(NSRange(location: at, length: 0), with: "\n"))
            Self.expectEngineMatchesRebuild(engine, columns: columns, step: step)
            engine.applyEdit(storage.replace(NSRange(location: at, length: 1), with: ""))
            Self.expectEngineMatchesRebuild(engine, columns: columns, step: 1000 + step)
        }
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

    // MARK: - Search

    @Test @MainActor func incrementalSearchMatchesFullRescan() {
        var rng = SplitMix64(state: 0xBEEF_0007)
        let queries = ["a", "ab", "the", "\n"]

        for query in queries {
            let view = EditorView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
            view.loadText("the quick brown fox\njumps over the lazy dog\nabab aba\n")
            view.setSearch(query: query)

            for step in 0..<300 {
                let location = Int.random(in: 0...view.textLength, using: &rng)
                let length = Int.random(in: 0...min(5, view.textLength - location), using: &rng)
                view.replaceCharacters(
                    in: NSRange(location: location, length: length),
                    with: Self.randomInsert(&rng)
                )

                let rescanned = EditorView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
                rescanned.loadText(view.text)
                rescanned.setSearch(query: query)

                #expect(
                    view.searchMatches == rescanned.searchMatches,
                    "query \(query.debugDescription) diverged at step \(step)"
                )
            }
        }
    }

    @Test @MainActor func replaceAllRewritesEveryMatch() {
        let context = LayoutFixture.editorInWindow(
            text: "one fish two fish red fish blue fish"
        )
        let view = context.editor
        view.setSearch(query: "fish")
        view.replaceAllMatches(with: "cat")
        #expect(view.text == "one cat two cat red cat blue cat")
        #expect(view.searchMatches.isEmpty)

        // Replacing every match is one edit, so it undoes in one step.
        view.undo(nil)
        #expect(view.text == "one fish two fish red fish blue fish")
    }

    @Test @MainActor func indentAndOutdentEachUndoInOneStep() {
        let context = LayoutFixture.editorInWindow(text: "one\ntwo\nthree\n")
        let view = context.editor
        view.setSelection(NSRange(location: 0, length: 9))

        view.execute(.indentOrInsertTab)
        #expect(view.text == "\tone\n\ttwo\n\tthree\n")
        // The selection has to follow the text it was on, shifted by the tabs
        // inserted ahead of each endpoint.
        #expect(view.selectionRange == NSRange(location: 0, length: 12))

        view.execute(.outdent)
        #expect(view.text == "one\ntwo\nthree\n")
        #expect(view.selectionRange == NSRange(location: 0, length: 9))

        // Indenting three lines is a single edit, so one undo reverses all of
        // it rather than one line at a time.
        view.undo(nil)
        #expect(view.text == "\tone\n\ttwo\n\tthree\n")
        view.undo(nil)
        #expect(view.text == "one\ntwo\nthree\n")
        #expect(!(view.undoManager?.canUndo ?? false))
    }
}
