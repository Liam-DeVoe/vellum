import Foundation

/// One replacement. A multi-cursor command produces one of these per cursor
/// and hands the lot to `EditorView.replaceCharacters(in:primary:actionName:coalescable:)`.
public struct Edit: Equatable {
    public let range: NSRange
    public let replacement: String

    public init(range: NSRange, replacement: String) {
        self.range = range
        self.replacement = replacement
    }

    /// An edit that changes nothing. Cursors that have nothing to do — a
    /// backspace at offset zero — contribute one of these, which is what keeps
    /// them alive through the batch and correctly placed afterwards.
    static func noOp(at position: Int) -> Edit {
        Edit(range: NSRange(location: position, length: 0), replacement: "")
    }

    var isNoOp: Bool { range.length == 0 && replacement.isEmpty }
}

/// Edits ready to apply as one step: clamped to the document, sorted by
/// position, and with overlapping edits unioned.
///
/// Edits may arrive in any order and may overlap: two cursors on one line both
/// deleting back to its start produce ranges that nest. Once normalized they
/// can be applied back to front, so no edit ever runs against offsets a
/// previous one has already moved.
struct EditBatch {
    /// Sorted by position. No two overlap, though they may touch.
    let edits: [Edit]
    /// Index into `edits` of the edit holding the primary cursor's edit.
    let primary: Int

    /// `primary` indexes `edits` as given, and is clamped into range.
    init(_ edits: [Edit], primary: Int = 0, documentLength: Int) {
        let clamped = edits.map {
            Edit(
                range: Self.clamp($0.range, to: documentLength),
                replacement: $0.replacement
            )
        }
        (self.edits, self.primary) = Self.merged(clamped, primary: primary)
    }

    /// True when applying the batch would leave the document as it is.
    var isNoOp: Bool { edits.allSatisfy(\.isNoOp) }

    /// Where each edit leaves its cursor once the whole batch is applied: just
    /// past what it inserted.
    var caretsAfter: [Int] {
        var shift = 0
        return edits.map { edit in
            let insertedLength = edit.replacement.utf16.count
            defer { shift += insertedLength - edit.range.length }
            return edit.range.location + shift + insertedLength
        }
    }

    /// The batch that undoes this one, in the coordinates the document will
    /// have once this one is applied. Reads the text about to be replaced, so
    /// it must be taken from `storage` before the batch is applied.
    func inverse(in storage: TextStorage) -> [Edit] {
        var shift = 0
        return edits.map { edit in
            let insertedLength = edit.replacement.utf16.count
            defer { shift += insertedLength - edit.range.length }
            return Edit(
                range: NSRange(location: edit.range.location + shift, length: insertedLength),
                replacement: storage.substring(edit.range)
            )
        }
    }

    /// The Undo menu name for a batch that no command has named.
    var defaultActionName: String {
        let removesText = edits.contains { $0.range.length > 0 }
        let insertsText = edits.contains { !$0.replacement.isEmpty }
        if !removesText { return "Typing" }
        if !insertsText { return "Delete" }
        return "Replace"
    }

    private static func clamp(_ range: NSRange, to length: Int) -> NSRange {
        let lo = max(0, min(length, range.location))
        let hi = max(lo, min(length, range.end))
        return NSRange(location: lo, length: hi - lo)
    }

    /// Sorts edits by position and unions any that overlap, concatenating their
    /// replacements in position order. Returns where the primary edit ended up.
    private static func merged(_ edits: [Edit], primary: Int) -> ([Edit], Int) {
        guard edits.count > 1 else { return (edits, 0) }
        let primary = max(0, min(edits.count - 1, primary))
        var order = Array(edits.indices)
        order.sort { a, b in
            let x = edits[a].range
            let y = edits[b].range
            if x.location != y.location { return x.location < y.location }
            if x.length != y.length { return x.length < y.length }
            return a < b
        }

        var result: [Edit] = []
        var primaryOut = 0
        var i = 0
        while i < order.count {
            let location = edits[order[i]].range.location
            var end = edits[order[i]].range.end
            var replacement = edits[order[i]].replacement
            var groupHasPrimary = order[i] == primary
            var j = i + 1
            while j < order.count && edits[order[j]].range.location < end {
                let next = edits[order[j]]
                end = max(end, next.range.end)
                replacement += next.replacement
                if order[j] == primary { groupHasPrimary = true }
                j += 1
            }
            if groupHasPrimary { primaryOut = result.count }
            result.append(
                Edit(
                    range: NSRange(location: location, length: end - location),
                    replacement: replacement
                )
            )
            i = j
        }
        return (result, primaryOut)
    }
}
