import Foundation

extension NSRange {
    /// The offset just past the range. Same as `NSMaxRange`.
    var end: Int { location + length }
}
