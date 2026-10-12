import AppKit
import CoreText
import Testing

@testable import VellumCore
@testable import vellum

/// The editor keeps three derived indexes up to date as the text changes: the
/// storage's line starts, the layout engine's wrap positions, and the list of
/// search matches. Each has a cheap incremental path and an obvious from-scratch
/// path, and the incremental one is only worth having if the two never disagree.
/// These tests hammer the incremental paths with random edits and compare.
struct IncrementalConsistencyTests {

    // MARK: - Storage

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

    @Test func lineIndexMatchesFullRescanAfterRandomEdits() {
        var rng = SplitMix64(state: 0x5EED_1234)
        let storage = TextStorage("first\nsecond\r\nthird\rfourth")
        var reference = storage.string

        for step in 0..<3000 {
            let location = Int.random(in: 0...storage.length, using: &rng)
            let length = Int.random(in: 0...min(6, storage.length - location), using: &rng)
            let insert = rng.randomInsert()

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

    // MARK: - Layout engine

    static func glyphs(of line: CTLine) -> [CGGlyph] {
        var out: [CGGlyph] = []
        for run in CTLineGetGlyphRuns(line) as! [CTRun] {
            let count = CTRunGetGlyphCount(run)
            guard count > 0 else { continue }
            var buffer = [CGGlyph](repeating: 0, count: count)
            CTRunGetGlyphs(run, CFRange(location: 0, length: 0), &buffer)
            out.append(contentsOf: buffer)
        }
        return out
    }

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
            // The row's cached CTLine, not just its geometry — a stale cache
            // entry draws old glyphs inside perfectly correct ranges.
            #expect(
                glyphs(of: engine.ctLine(at: row)) == glyphs(of: fresh.ctLine(at: row)),
                "row \(row) glyphs diverged at step \(step)"
            )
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
            let insert = rng.randomInsert(maxLength: 6)

            let range = NSRange(location: location, length: length)
            let result = storage.replace(range, with: insert)
            engine.applyEdit(result, replacing: range)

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
            let split = NSRange(location: at, length: 0)
            engine.applyEdit(storage.replace(split, with: "\n"), replacing: split)
            Self.expectEngineMatchesRebuild(engine, columns: columns, step: step)
            let join = NSRange(location: at, length: 1)
            engine.applyEdit(storage.replace(join, with: ""), replacing: join)
            Self.expectEngineMatchesRebuild(engine, columns: columns, step: 1000 + step)
        }
    }

    // MARK: - Search

    /// An editor built fresh from `text` and searched for `query`, for
    /// comparing an incrementally maintained match list against.
    @MainActor
    static func rescan(_ text: String, query: String) -> EditorView {
        let editor = LayoutFixture.editor(text: text)
        editor.setSearch(query: query)
        return editor
    }

    @Test @MainActor func incrementalSearchMatchesFullRescan() {
        var rng = SplitMix64(state: 0xBEEF_0007)
        let queries = ["a", "ab", "the", "\n"]

        for query in queries {
            let view = LayoutFixture.editor(
                text: "the quick brown fox\njumps over the lazy dog\nabab aba\n"
            )
            view.setSearch(query: query)

            for step in 0..<300 {
                let location = Int.random(in: 0...view.textLength, using: &rng)
                let length = Int.random(in: 0...min(5, view.textLength - location), using: &rng)
                view.replaceCharacters(
                    in: NSRange(location: location, length: length),
                    with: rng.randomInsert()
                )

                let rescanned = Self.rescan(view.text, query: query)

                #expect(
                    view.searchMatches == rescanned.searchMatches,
                    "query \(query.debugDescription) diverged at step \(step)"
                )
            }
        }
    }

    @Test @MainActor func queryRefinementMatchesFullRescan() {
        // Growing the query character by character takes the refinement path.
        // The ASCII corpus packs overlapping repeats, where refinement is
        // easiest to get wrong: scanning "aa" over "aaab" lists only offset 0,
        // yet "aab" matches at offset 1 — inside the listed match, not at its
        // start. The second corpus is why refinement requires an ASCII
        // document: "ss" matches "ß" (a one-unit match, under full case
        // folding) at an offset where "s" alone matches nothing, so no amount
        // of refining the "s" list can find it — the editor must fall back to
        // a rescan, and the results still have to agree.
        let corpora = [
            "aaab aaaa abab the The THEO -- b aab\nbaab THE",
            "aaab the thé ß ss The SS",
        ]
        for corpus in corpora {
            for target in ["aab", "ab", "the", "THEO", "tHe", "ba", "ss", "zz"] {
                let typed = LayoutFixture.editor(text: corpus)
                var prefix = ""
                for character in target {
                    prefix.append(character)
                    typed.setSearch(query: prefix)

                    let rescanned = Self.rescan(corpus, query: prefix)
                    #expect(
                        typed.searchMatches == rescanned.searchMatches,
                        "prefix \(prefix.debugDescription) of \(target.debugDescription) diverged in \(corpus.debugDescription)"
                    )
                }
            }
        }
    }

    @Test @MainActor func queryRefinementMatchesFullRescanUnderRandomTyping() {
        var rng = SplitMix64(state: 0xF1FD_5EED)
        // A two-letter alphabet maximises the overlapping repeats that make
        // refinement hard.
        let letters: [Character] = ["a", "b", " ", "\n"]

        for trial in 0..<40 {
            var corpus = ""
            for _ in 0..<200 { corpus.append(letters.randomElement(using: &rng)!) }
            let typed = LayoutFixture.editor(text: corpus)

            var query = ""
            for _ in 0..<Int.random(in: 1...5, using: &rng) {
                query.append(["a", "b", " "].randomElement(using: &rng)!)
                typed.setSearch(query: query)

                let rescanned = Self.rescan(corpus, query: query)
                #expect(
                    typed.searchMatches == rescanned.searchMatches,
                    "trial \(trial), query \(query.debugDescription) diverged"
                )
            }
        }
    }

    /// Nudges an offset off the low half of a surrogate pair. No cursor ever sits
    /// there — `moveHorizontal` and the delete commands step over pairs — and
    /// slicing one in half corrupts the text for reasons that have nothing to do
    /// with how edits are batched.
    static func alignedOffset(_ offset: Int, in units: [UInt16]) -> Int {
        guard offset > 0, offset < units.count else { return offset }
        return (0xDC00...0xDFFF).contains(units[offset]) ? offset - 1 : offset
    }

    /// A multi-cursor edit feeds the layout engine and the search index once per
    /// cursor, back to front, and registers one inverse operation covering all of
    /// them. Every part of that is easy to get wrong by an offset, so it is
    /// checked the same way the single-edit path is: against a rebuild, and
    /// against the text the undo has to reproduce exactly.
    @Test @MainActor func batchedCursorEditsMatchARebuildAndUndoExactly() {
        var rng = SplitMix64(state: 0x0BA7_C4ED)
        let query = "ab"
        let context = LayoutFixture.editorInWindow(
            text: "the quick brown fox\njumps over the lazy dog\nabab aba\n"
        )
        let view = context.editor
        view.setSearch(query: query)

        for step in 0..<200 {
            // Cursors are handed over in ascending, disjoint order, on character
            // boundaries, which is what any real command produces.
            let units = Array(view.text.utf16)
            var ranges: [NSRange] = []
            var next = 0
            for _ in 0..<Int.random(in: 1...4, using: &rng) {
                guard next <= view.textLength else { break }
                let start = Int.random(in: next...view.textLength, using: &rng)
                let length = Int.random(in: 0...min(4, view.textLength - start), using: &rng)
                let lo = Self.alignedOffset(start, in: units)
                let hi = max(lo, Self.alignedOffset(start + length, in: units))
                ranges.append(NSRange(location: lo, length: hi - lo))
                next = start + length + 1
            }
            guard !ranges.isEmpty else { continue }
            view.setSelections(ranges)

            let before = view.text
            view.pasteText(rng.randomInsert())
            let after = view.text
            // An edit that changes nothing registers nothing to undo.
            guard after != before else { continue }

            let rescanned = Self.rescan(after, query: query)
            #expect(
                view.searchMatches == rescanned.searchMatches,
                "search index diverged at step \(step)"
            )
            #expect(
                view.visualRowCount == rescanned.visualRowCount,
                "row count diverged at step \(step)"
            )

            view.undo(nil)
            #expect(view.text == before, "undo diverged at step \(step)")
            view.redo(nil)
            #expect(view.text == after, "redo diverged at step \(step)")
        }
    }
}
