import Foundation
import Testing

@testable import VellumCore
@testable import vellum

/// `SearchIndex` on its own, without an editor around it. The editor-level
/// checks that the incremental paths agree with a rescan live in
/// `IncrementalConsistencyTests`; these drive the index directly, so they can
/// afford more edits and pin down the choice of current match.
struct SearchIndexTests {

    private func index(_ text: String, query: String) -> SearchIndex {
        var index = SearchIndex(storage: TextStorage(text))
        index.setQuery(query)
        return index
    }

    private func ranges(_ pairs: [(Int, Int)]) -> [NSRange] {
        pairs.map { NSRange(location: $0.0, length: $0.1) }
    }

    // MARK: - Scanning

    @Test func scanIsCaseInsensitiveAndNeverOverlaps() {
        #expect(index("The the THE", query: "the").matches == ranges([(0, 3), (4, 3), (8, 3)]))
        #expect(index("aaaa", query: "aa").matches == ranges([(0, 2), (2, 2)]))
        #expect(index("abc", query: "").matches.isEmpty)
    }

    /// Longer than the editor-level test, and with edits allowed to replace
    /// whole runs of matches at once, which is what Replace All does.
    @Test func editsMatchAFullRescan() {
        var rng = SplitMix64(state: 0x5EA7_C41D)
        for query in ["a", "ab", "a b", "\n", "é"] {
            let storage = TextStorage("abab aba\nthe ab\r\nab éa")
            var index = SearchIndex(storage: storage)
            index.setQuery(query)

            for step in 0..<500 {
                let location = Int.random(in: 0...storage.length, using: &rng)
                let length = Int.random(in: 0...min(12, storage.length - location), using: &rng)
                let range = NSRange(location: location, length: length)
                let insert = rng.randomInsert(maxLength: 8)
                _ = storage.replace(range, with: insert)
                index.didReplace(range, withLength: insert.utf16.count)

                var rescanned = SearchIndex(storage: storage)
                rescanned.setQuery(query)
                #expect(
                    index.matches == rescanned.matches,
                    "query \(query.debugDescription) diverged at step \(step)"
                )
            }
        }
    }

    /// Inserting one "a" ahead of a run of them moves every "aa" pairing after
    /// it by one, far past the window the edit rescans.
    @Test func anEditCanRepairTheWholeRunOfASelfOverlappingQuery() {
        let storage = TextStorage(String(repeating: "a", count: 40) + " tail aa")
        var index = SearchIndex(storage: storage)
        index.setQuery("aa")
        let edit = NSRange(location: 0, length: 0)
        _ = storage.replace(edit, with: "a")
        index.didReplace(edit, withLength: 1)
        #expect(index.matches == self.index(storage.string, query: "aa").matches)
    }

    /// The random edits above rarely build long runs; these texts are nothing
    /// but, and the queries overlap themselves.
    @Test func editsInsideRepetitiveRunsMatchAFullRescan() {
        var rng = SplitMix64(state: 0xAAAA_AAAA)
        for query in ["aa", "aaa", "aba", "abab"] {
            let storage = TextStorage(
                String(repeating: "ab", count: 30) + String(repeating: "a", count: 60)
            )
            var index = SearchIndex(storage: storage)
            index.setQuery(query)

            for step in 0..<500 {
                let location = Int.random(in: 0...storage.length, using: &rng)
                let length = Int.random(in: 0...min(3, storage.length - location), using: &rng)
                let range = NSRange(location: location, length: length)
                let insert = String(
                    (0..<Int.random(in: 0...3, using: &rng)).map { _ in
                        Bool.random(using: &rng) ? Character("a") : Character("b")
                    }
                )
                _ = storage.replace(range, with: insert)
                index.didReplace(range, withLength: insert.utf16.count)

                #expect(
                    index.matches == self.index(storage.string, query: query).matches,
                    "query \(query.debugDescription) diverged at step \(step)"
                )
            }
        }
    }

    // MARK: - Current match

    @Test func selectMatchPrefersTheFirstAtOrAfterTheOffset() {
        var index = index("ab ab ab", query: "ab")
        #expect(index.selectMatch(atOrAfter: 0) == NSRange(location: 0, length: 2))
        #expect(index.selectMatch(atOrAfter: 1) == NSRange(location: 3, length: 2))
        #expect(index.selectMatch(atOrAfter: 3) == NSRange(location: 3, length: 2))
        #expect(index.currentIndex == 1)
        // Nothing after the offset wraps to the first match.
        #expect(index.selectMatch(atOrAfter: 7) == NSRange(location: 0, length: 2))
        #expect(index.currentIndex == 0)

        var none = self.index("ab", query: "zz")
        #expect(none.selectMatch(atOrAfter: 0) == nil)
        #expect(none.currentIndex == nil)
    }

    @Test func steppingWrapsAroundBothEnds() {
        var index = index("ab ab ab", query: "ab")
        #expect(index.step(by: -1) == NSRange(location: 6, length: 2))
        #expect(index.step(by: +1) == NSRange(location: 0, length: 2))
        #expect(index.step(by: -1) == NSRange(location: 6, length: 2))

        var fresh = self.index("ab ab ab", query: "ab")
        #expect(fresh.step(by: +1) == NSRange(location: 0, length: 2))

        var none = self.index("ab", query: "zz")
        #expect(none.step(by: +1) == nil)
        #expect(none.currentIndex == nil)
    }

    @Test func currentMatchStaysValidWhenMatchesDisappear() {
        let storage = TextStorage("ab ab ab")
        var index = SearchIndex(storage: storage)
        index.setQuery("ab")
        index.selectMatch(atOrAfter: 6)
        #expect(index.currentIndex == 2)

        let range = NSRange(location: 3, length: 5)
        _ = storage.replace(range, with: "")
        index.didReplace(range, withLength: 0)
        #expect(index.matches == ranges([(0, 2)]))
        #expect(index.currentIndex == 0)
    }

    // MARK: - Lookup

    @Test func indicesIntersectingASpan() {
        let index = index("ab ab ab ab", query: "ab")
        // Spans are half-open, so one that ends where a match starts, or starts
        // where a match ends, doesn't touch it.
        #expect(index.indices(intersecting: NSRange(location: 2, length: 1)) == 1..<1)
        #expect(index.indices(intersecting: NSRange(location: 1, length: 3)) == 0..<2)
        #expect(index.indices(intersecting: NSRange(location: 4, length: 5)) == 1..<3)
        #expect(index.indices(intersecting: NSRange(location: 0, length: 11)) == 0..<4)
        #expect(index.indices(intersecting: NSRange(location: 11, length: 0)) == 4..<4)
    }
}
