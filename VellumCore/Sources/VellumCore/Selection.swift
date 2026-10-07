import Foundation

/// Caret affinity at a soft-wrap boundary. The same UTF-16 offset can sit at the
/// end of one visual line and the start of the next; affinity says which.
public enum Affinity: Sendable {
    case upstream  // visually at the end of the previous line
    case downstream  // visually at the start of the next line (default)
}

/// Value type that owns "where the cursor is" — both endpoints, soft-wrap
/// affinity, and the x-position preserved across vertical motion. All mutation
/// of selection state in the editor goes through this struct, which keeps the
/// invariants in one place.
struct Selection: Equatable {
    /// The fixed end — where the selection started.
    var anchor: Int
    /// The moving end. Extending a selection moves `head` while `anchor` stays
    /// put; for a caret the two coincide.
    var head: Int
    var affinity: Affinity
    /// Visual x preserved across vertical caret motion (so up/down/up returns
    /// to the original column). `nil` means "recompute from current caret."
    var preferredX: CGFloat?

    static let zero = Selection(anchor: 0, head: 0, affinity: .downstream, preferredX: nil)

    static func caret(at position: Int, affinity: Affinity = .downstream) -> Selection {
        Selection(anchor: position, head: position, affinity: affinity, preferredX: nil)
    }

    var range: NSRange { NSRange(location: min(anchor, head), length: abs(anchor - head)) }
    var isCaret: Bool { anchor == head }
    var low: Int { min(anchor, head) }
    var high: Int { max(anchor, head) }

    func clamped(to length: Int) -> Selection {
        var s = self
        s.anchor = max(0, min(length, s.anchor))
        s.head = max(0, min(length, s.head))
        return s
    }
}

extension Selection {
    /// A forward selection of `range`, with no remembered column. Declared here
    /// rather than in the struct body so the memberwise initializer survives.
    init(_ range: NSRange, affinity: Affinity = .downstream) {
        self.init(anchor: range.location, head: range.end, affinity: affinity, preferredX: nil)
    }
}
