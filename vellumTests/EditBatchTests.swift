import Foundation
import Testing

@testable import VellumCore
@testable import vellum

/// `EditBatch` on its own: how edits from several cursors combine before the
/// editor applies them.
struct EditBatchTests {

    private func edit(_ location: Int, _ length: Int, _ replacement: String) -> Edit {
        Edit(range: NSRange(location: location, length: length), replacement: replacement)
    }

    /// Applies `edits` back to front, the way the editor does.
    private func apply(_ edits: [Edit], to storage: TextStorage) {
        for e in edits.reversed() { _ = storage.replace(e.range, with: e.replacement) }
    }

    @Test func sortsEditsAndFollowsThePrimary() {
        let batch = EditBatch(
            [edit(8, 0, "c"), edit(0, 0, "a"), edit(4, 0, "b")],
            primary: 0,
            documentLength: 10
        )
        #expect(batch.edits == [edit(0, 0, "a"), edit(4, 0, "b"), edit(8, 0, "c")])
        #expect(batch.primary == 2)
    }

    @Test func unionsOverlappingEditsInPositionOrder() {
        // Two cursors on one line both deleting back to its start nest.
        let batch = EditBatch(
            [edit(0, 5, "y"), edit(0, 2, "x"), edit(9, 1, "")],
            primary: 0,
            documentLength: 10
        )
        #expect(batch.edits == [edit(0, 5, "xy"), edit(9, 1, "")])
        #expect(batch.primary == 0)
    }

    @Test func touchingEditsStaySeparate() {
        let batch = EditBatch([edit(3, 2, ""), edit(0, 3, "")], documentLength: 5)
        #expect(batch.edits == [edit(0, 3, ""), edit(3, 2, "")])
    }

    @Test func clampsToTheDocument() {
        let batch = EditBatch([edit(-2, 4, "a"), edit(8, 10, "b")], documentLength: 10)
        #expect(batch.edits == [edit(0, 2, "a"), edit(8, 2, "b")])
    }

    @Test func caretsLandJustPastWhatEachEditInserted() {
        let batch = EditBatch([edit(0, 1, "abc"), edit(5, 2, "")], documentLength: 10)
        #expect(batch.caretsAfter == [3, 7])
    }

    @Test func noOpOnlyWhenEveryEditIsOne() {
        #expect(EditBatch([.noOp(at: 0), .noOp(at: 3)], documentLength: 5).isNoOp)
        #expect(!EditBatch([.noOp(at: 0), edit(3, 1, "")], documentLength: 5).isNoOp)
        #expect(EditBatch([], documentLength: 5).isNoOp)
    }

    @Test func actionNameFollowsWhatTheEditsDo() {
        func name(_ edits: [Edit]) -> String {
            EditBatch(edits, documentLength: 5).defaultActionName
        }
        #expect(name([edit(0, 0, "a"), .noOp(at: 2)]) == "Typing")
        #expect(name([edit(0, 1, ""), edit(2, 1, "")]) == "Delete")
        #expect(name([edit(0, 0, "a"), edit(2, 1, "")]) == "Replace")
    }

    /// Applying a batch and then its inverse gives back the original text, and
    /// the inverse's ranges are exactly what each edit inserted.
    @Test func inverseRestoresTheDocument() {
        var rng = SplitMix64(state: 0xED17_BA7C)
        let alphabet = ["a", "b", "\n", "é"]
        func text(upTo count: Int) -> String {
            (0..<Int.random(in: 0...count, using: &rng))
                .map { _ in alphabet.randomElement(using: &rng)! }.joined()
        }
        for _ in 0..<500 {
            let original = text(upTo: 20)
            let storage = TextStorage(original)
            let length = storage.length
            let edits = (0..<Int.random(in: 1...4, using: &rng)).map { _ in
                let location = Int.random(in: 0...length, using: &rng)
                return edit(
                    location,
                    Int.random(in: 0...(length - location), using: &rng),
                    text(upTo: 2)
                )
            }
            let batch = EditBatch(
                edits,
                primary: Int.random(in: 0..<edits.count, using: &rng),
                documentLength: length
            )
            let inverse = batch.inverse(in: storage)
            apply(batch.edits, to: storage)
            for (e, caret) in zip(inverse, batch.caretsAfter) {
                #expect(e.range.end == caret)
            }
            apply(EditBatch(inverse, documentLength: storage.length).edits, to: storage)
            #expect(storage.string == original)
        }
    }
}
