import Foundation
import Testing

@testable import VellumCore
@testable import vellum

struct TextStorageTests {

    @Test func terminatorLengthAndContentRange() {
        // Lines: "ab\r\n", "\n", "c\r", "\r", "d"
        let storage = TextStorage("ab\r\n\nc\r\rd")
        #expect(storage.lineCount == 5)
        let terminators = (0..<storage.lineCount).map { storage.terminatorLength(ofLine: $0) }
        #expect(terminators == [2, 1, 1, 1, 0])
        let contents = (0..<storage.lineCount).map { storage.contentRange(ofLine: $0) }
        #expect(
            contents == [
                NSRange(location: 0, length: 2),
                NSRange(location: 4, length: 0),
                NSRange(location: 5, length: 1),
                NSRange(location: 7, length: 0),
                NSRange(location: 8, length: 1),
            ]
        )
    }

    @Test func documentEndingInNewlineHasATrailingEmptyLine() {
        let storage = TextStorage("a\n")
        #expect(storage.lineCount == 2)
        #expect(storage.lineRange(1) == NSRange(location: 2, length: 0))
        #expect(storage.terminatorLength(ofLine: 1) == 0)
        #expect(storage.contentRange(ofLine: 1) == NSRange(location: 2, length: 0))

        let crlf = TextStorage("a\r\n")
        #expect(crlf.lineCount == 2)
        #expect(crlf.lineRange(1) == NSRange(location: 3, length: 0))

        let empty = TextStorage("")
        #expect(empty.lineCount == 1)
        #expect(empty.contentRange(ofLine: 0) == NSRange(location: 0, length: 0))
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

    @Test func whitespaceOnlyCoversSpacesTabsAndLineTerminators() {
        #expect(TextStorage("").isWhitespaceOnly)
        #expect(TextStorage(" \t\n\r\n   ").isWhitespaceOnly)
        #expect(!TextStorage("   x\n").isWhitespaceOnly)
        // A no-break space is content, not indentation.
        #expect(!TextStorage("\u{00A0}").isWhitespaceOnly)
    }

    @Test func steppingCrossesSurrogatePairsWhole() {
        let storage = TextStorage("a😀b")  // a, high, low, b
        #expect(storage.index(before: 4) == 3)
        #expect(storage.index(before: 3) == 1)
        #expect(storage.index(before: 1) == 0)
        #expect(storage.index(after: 0) == 1)
        #expect(storage.index(after: 1) == 3)
        #expect(storage.index(after: 3) == 4)
    }

    /// Only the unit next to `offset` is inspected, so a lone surrogate still
    /// takes its neighbor with it. This pins the rule ⌫ and ⌦ have always had.
    @Test func steppingOverLoneSurrogates() {
        let lowAfterA = TextStorage(units: [0x61, 0xDC00])
        #expect(lowAfterA.index(before: 2) == 0)

        let lowAtStart = TextStorage(units: [0xDC00, 0x61])
        #expect(lowAtStart.index(before: 1) == 0)

        let highBeforeA = TextStorage(units: [0xD800, 0x61])
        #expect(highBeforeA.index(after: 0) == 2)

        let highAtEnd = TextStorage(units: [0x61, 0xD800])
        #expect(highAtEnd.index(after: 1) == 2)
    }
}

extension TextStorage {
    /// Storage over raw units, which a Swift string can't carry when they
    /// include unpaired surrogates.
    fileprivate convenience init(units: [UInt16]) {
        self.init()
        replace(NSRange(location: 0, length: 0), with: units)
    }
}
