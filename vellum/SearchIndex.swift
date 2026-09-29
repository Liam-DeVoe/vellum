import Foundation

/// The find bar's matches: every case-insensitive occurrence of `query` in the
/// document, sorted, plus which one is current.
///
/// The list is always what a full scan would produce. That scan is greedy: each
/// search resumes just past the previous match, so matches never overlap. The
/// two incremental paths, `setQuery` refining a grown query and `didReplace`
/// patching around an edit, must reproduce it exactly, and
/// `IncrementalConsistencyTests` checks both against a rescan.
struct SearchIndex {
    let storage: TextStorage
    private(set) var query = ""
    private(set) var matches: [NSRange] = []
    /// Always a valid index into `matches` when set.
    private(set) var currentIndex: Int?

    init(storage: TextStorage) { self.storage = storage }

    var currentMatch: NSRange? { currentIndex.map { matches[$0] } }

    /// How far past the query's own length a match may reach. Case-insensitive
    /// matches can come out longer than what was typed.
    private var margin: Int { query.utf16.count + 8 }

    // MARK: - Query

    /// Replaces the query and relists its matches. No match is current
    /// afterwards; the caller picks one with `selectMatch(atOrAfter:)`.
    mutating func setQuery(_ newQuery: String) {
        // Typing another character into the find field is the common case, and
        // over an ASCII document the longer query can only match where the
        // shorter one already does, so the existing list is refined instead of
        // rescanning the document. Non-ASCII documents rescan: full case
        // folding ("ss" matching "ß") and decomposed accents let the longer
        // query match at offsets the shorter one skipped.
        let extendsCurrentQuery =
            storage.isASCIIOnly
            && !query.isEmpty && newQuery.utf16.count > query.utf16.count
            && newQuery.range(of: query, options: [.caseInsensitive, .anchored]) != nil
        query = newQuery
        currentIndex = nil
        if extendsCurrentQuery {
            matches = refinedMatches()
        } else {
            matches = findMatches(in: NSRange(location: 0, length: storage.length))
        }
    }

    mutating func clear() {
        query = ""
        matches = []
        currentIndex = nil
    }

    /// Forgets the matches but keeps the query, for when the whole document is
    /// replaced underneath.
    mutating func removeAllMatches() {
        matches = []
        currentIndex = nil
    }

    // MARK: - Current match

    /// Makes the first match starting at or after `offset` current, wrapping
    /// to the first match if there is none. Returns the new current match.
    @discardableResult
    mutating func selectMatch(atOrAfter offset: Int) -> NSRange? {
        let i = firstIndex(startingAtOrAfter: offset)
        if i < matches.count {
            currentIndex = i
        } else {
            currentIndex = matches.isEmpty ? nil : 0
        }
        return currentMatch
    }

    /// Moves the current match by `delta`, wrapping around either end. With no
    /// current match, stepping forward lands on the first and backward on the
    /// last. Returns nil, changing nothing, when there are no matches.
    mutating func step(by delta: Int) -> NSRange? {
        guard !matches.isEmpty else { return nil }
        if let i = currentIndex {
            currentIndex = (i + delta + matches.count) % matches.count
        } else {
            currentIndex = delta > 0 ? 0 : matches.count - 1
        }
        return currentMatch
    }

    // MARK: - Lookup

    /// Matches that could touch `span`, as a range of indices into `matches`.
    ///
    /// The list is sorted, so this is a binary search rather than a filter —
    /// the difference between painting a screenful and walking a million
    /// matches.
    func indices(intersecting span: NSRange) -> Range<Int> {
        let lo = span.location
        let hi = span.end
        var a = 0
        var b = matches.count
        while a < b {
            let mid = (a + b) / 2
            if matches[mid].end <= lo {
                a = mid + 1
            } else {
                b = mid
            }
        }
        var end = a
        while end < matches.count && matches[end].location < hi { end += 1 }
        return a..<end
    }

    /// Index of the first match starting at or after `offset`, or
    /// `matches.count` if there is none.
    private func firstIndex(startingAtOrAfter offset: Int) -> Int {
        var a = 0
        var b = matches.count
        while a < b {
            let mid = (a + b) / 2
            if matches[mid].location < offset { a = mid + 1 } else { b = mid }
        }
        return a
    }

    /// Index of the first match whose resume point is past `offset`, or
    /// `matches.count` if there is none.
    private func firstIndex(endingAfter offset: Int) -> Int {
        var a = 0
        var b = matches.count
        while a < b {
            let mid = (a + b) / 2
            if Self.resumePoint(matches[mid]) <= offset { a = mid + 1 } else { b = mid }
        }
        return a
    }

    /// Where a greedy scan picks up after `match`.
    private static func resumePoint(_ match: NSRange) -> Int {
        match.location + max(1, match.length)
    }

    // MARK: - Editing

    /// Brings `matches` up to date after `storage` replaced `oldRange` with
    /// `newLength` units, without rescanning the document. Matches before the
    /// edit keep their offsets, matches after it shift by the length change,
    /// and only a window around the edit is searched again.
    mutating func didReplace(_ oldRange: NSRange, withLength newLength: Int) {
        guard !query.isEmpty else { return }
        let delta = newLength - oldRange.length

        // A match has to start within `margin` of the edit to be able to reach
        // it.
        let windowStart = max(0, oldRange.location - margin)
        let windowEnd = min(storage.length, oldRange.location + newLength + margin)

        let keptCount = firstIndex(startingAtOrAfter: windowStart)
        let kept = keptCount > 0 ? matches[keptCount - 1] : nil

        // Start the rescan past anything already kept so the list can never end
        // up with two matches overlapping each other.
        let keptEnd = kept.map(Self.resumePoint) ?? 0
        let rescanStart = max(windowStart, keptEnd)
        let rescanEnd = min(storage.length, windowEnd + margin)
        var rescanned: [NSRange] = []
        if rescanEnd > rescanStart {
            rescanned = findMatches(
                in: NSRange(location: rescanStart, length: rescanEnd - rescanStart)
            ).filter { $0.location < windowEnd }
        }

        // Where a full scan would resume. Nothing starts between the last
        // rescanned match and `windowEnd`, or the rescan would have found it.
        var resume = max(windowEnd, (rescanned.last ?? kept).map(Self.resumePoint) ?? 0)

        // Past `windowEnd` the text is the old text shifted by `delta`, so the
        // old matches are what a scan resuming where the old one did would
        // find. Resuming inside an old match is the one way the two scans
        // differ: through a run like "aaaa", a query that can overlap itself
        // pairs the characters up differently. Scan on until the resume point
        // clears the old matches, and the rest is the old list shifted.
        var resynced: [NSRange] = []
        var firstReused: Int
        while true {
            let straddled = firstIndex(endingAfter: resume - delta)
            guard straddled < matches.count, matches[straddled].location < resume - delta else {
                firstReused = straddled
                break
            }
            // The old scan resumed at the straddled match's end and found the
            // next old match first, so only the gap before that end is new.
            let straddledEnd = Self.resumePoint(matches[straddled]) + delta
            let searchEnd = min(storage.length, straddledEnd + margin)
            guard
                searchEnd > resume,
                let found = findMatches(
                    in: NSRange(location: resume, length: searchEnd - resume)
                ).first,
                found.location < straddledEnd
            else {
                firstReused = straddled + 1
                break
            }
            resynced.append(found)
            resume = Self.resumePoint(found)
        }

        matches.replaceSubrange(keptCount..<firstReused, with: rescanned + resynced)
        if delta != 0 {
            for i in (keptCount + rescanned.count + resynced.count)..<matches.count {
                matches[i].location += delta
            }
        }

        if let i = currentIndex, i >= matches.count {
            currentIndex = matches.isEmpty ? nil : matches.count - 1
        }
    }

    // MARK: - Scanning

    private func findMatches(in range: NSRange) -> [NSRange] {
        guard !query.isEmpty, range.length > 0 else { return [] }
        let query = query
        return storage.withNSString { ns in
            var result: [NSRange] = []
            var loc = max(0, range.location)
            let end = min(ns.length, range.end)
            while loc < end {
                let found = ns.range(
                    of: query,
                    options: [.caseInsensitive],
                    range: NSRange(location: loc, length: end - loc)
                )
                if found.location == NSNotFound { break }
                result.append(found)
                loc = found.location + max(1, found.length)
            }
            return result
        }
    }

    /// `matches` narrowed to the current query after it grew by a suffix,
    /// without rescanning the document. Only sound while the document is pure
    /// ASCII — see the eligibility check in `setQuery`.
    ///
    /// Over ASCII, any occurrence of the longer query starts at an occurrence
    /// of the shorter one, and the greedy scan guarantees every occurrence it
    /// skipped still starts inside a listed match — so searching just the
    /// listed matches' spans, left to right with the same skip rule, reproduces
    /// what a full rescan would list. Cost is the match count, not the
    /// document.
    private func refinedMatches() -> [NSRange] {
        let query = query
        let margin = margin
        let previous = matches
        return storage.withNSString { ns in
            var refined: [NSRange] = []
            var cursor = 0
            for old in previous {
                // New matches must start before the old match's end; they may
                // extend past it, hence the margin on the search window.
                let startLimit = old.end
                var from = max(cursor, old.location)
                while from < startLimit {
                    let windowEnd = min(ns.length, startLimit - 1 + margin)
                    guard windowEnd > from else { break }
                    let found = ns.range(
                        of: query,
                        options: [.caseInsensitive],
                        range: NSRange(location: from, length: windowEnd - from)
                    )
                    guard found.location != NSNotFound, found.location < startLimit else { break }
                    refined.append(found)
                    cursor = found.location + max(1, found.length)
                    from = cursor
                }
            }
            return refined
        }
    }
}
