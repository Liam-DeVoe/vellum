import Foundation
import Testing

@testable import VellumCore
@testable import vellum

/// The ordering, merging and primary-tracking rules the whole multi-cursor
/// feature rests on.
struct SelectionSetTests {

    private func caret(_ at: Int) -> Selection { .caret(at: at) }

    private func selection(_ anchor: Int, _ head: Int) -> Selection {
        Selection(anchor: anchor, head: head, affinity: .downstream, preferredX: nil)
    }

    @Test func cursorsComeBackSorted() {
        let set = SelectionSet([caret(7), caret(2), caret(5)])
        #expect(set.ranges.map(\.location) == [2, 5, 7])
    }

    @Test func cursorsAtTheSamePositionMerge() {
        #expect(SelectionSet([caret(3), caret(3)]).count == 1)
    }

    @Test func touchingSelectionsMerge() {
        let set = SelectionSet([selection(0, 2), selection(2, 4)])
        #expect(set.ranges == [NSRange(location: 0, length: 4)])
    }

    @Test func overlappingSelectionsMergeIntoTheirUnion() {
        let set = SelectionSet([selection(0, 5), selection(3, 9), selection(20, 21)])
        #expect(set.ranges == [NSRange(location: 0, length: 9), NSRange(location: 20, length: 1)])
    }

    @Test func aMergedSelectionKeepsTheDirectionOfItsPrimary() {
        // The primary runs backwards, so the merged cursor does too.
        let set = SelectionSet([selection(2, 6), selection(9, 4)], primary: 1)
        #expect(set.count == 1)
        #expect(set.primary.anchor == 9)
        #expect(set.primary.head == 2)
    }

    @Test func thePrimaryFollowsSortingAndMerging() {
        let set = SelectionSet([caret(9), caret(1), caret(5)], primary: 0)
        #expect(set.primary.head == 9)
        #expect(set.primaryIndex == 2)
        #expect(set.collapsedToPrimary().ranges == [NSRange(location: 9, length: 0)])
    }

    @Test func addingACursorLeavesThePrimaryAlone() {
        let set = SelectionSet(caret(5)).adding([caret(1)])
        #expect(set.count == 2)
        #expect(set.primary.head == 5)
    }

    @Test func intersectingFindsOnlyTheCursorsOnASpan() {
        let set = SelectionSet([caret(0), caret(10), caret(20), caret(30)])
        #expect(Array(set.indices(intersecting: NSRange(location: 9, length: 12))) == [1, 2])
        #expect(set.indices(intersecting: NSRange(location: 11, length: 2)).isEmpty)
        #expect(Array(set.indices(intersecting: NSRange(location: 0, length: 30))) == [0, 1, 2, 3])
    }

    @Test func anEmptySetFallsBackToACursorAtTheStart() {
        #expect(SelectionSet([]).ranges == [NSRange(location: 0, length: 0)])
    }
}
