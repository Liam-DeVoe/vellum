import Foundation

/// An image in plain text: a line holding only `![alt](target)`, the markdown
/// image syntax. What `target` names is up to the host.
///
/// The alt text can end with `|` and a number, as in `![alt|300](target)`, which
/// is the width to show the image at, in points.
///
/// Only whole lines count, because an image is shown through an `Embed`, which
/// replaces whole lines. The same syntax inside a sentence stays text.
public enum ImageLine {
    public struct Match: Equatable {
        /// The whole line, terminator included.
        public var range: NSRange
        /// Without the width.
        public var alt: String
        public var target: String
        /// Nil if the line gives none.
        public var width: Int?
    }

    /// The alt text is group 1, the width group 2, and the target group 3. Spaces
    /// and tabs around the image are allowed.
    private static let regex = try! NSRegularExpression(  // swiftlint:disable:this force_try
        pattern: #"^[ \t]*!\[([^\]\n\r]*?)(?:\|([0-9]{1,5}))?\]\(([^)\s]+)\)[ \t]*$"#,
        options: [.anchorsMatchLines]
    )

    /// Every image line in `text`, in order.
    public static func matches(in text: NSString) -> [Match] {
        regex.matches(in: text as String, range: NSRange(location: 0, length: text.length)).filter {
            $0.range.length <= maxLength
        }.map {
            Match(
                range: text.lineRange(for: $0.range),
                alt: text.substring(with: $0.range(at: 1)),
                target: text.substring(with: $0.range(at: 3)),
                width: width(in: text, at: $0.range(at: 2))
            )
        }
    }

    /// A width of zero is no width.
    private static func width(in text: NSString, at range: NSRange) -> Int? {
        guard range.location != NSNotFound, let width = Int(text.substring(with: range)), width > 0
        else { return nil }
        return width
    }

    /// The text of an image line, without a terminator.
    public static func text(target: String, alt: String = "", width: Int? = nil) -> String {
        "![\(alt)\(width.map { "|\($0)" } ?? "")](\(target))"
    }

    /// The edit that gives the image line `line` the width `width`, or takes its
    /// width away for nil: the range within `line` to replace, and the text to
    /// put there. Nil if `line` isn't an image line or already has that width.
    public static func edit(settingWidth width: Int?, in line: NSString)
        -> (range: NSRange, replacement: String)?
    {
        let whole = NSRange(location: 0, length: line.length)
        guard let match = regex.firstMatch(in: line as String, range: whole),
            self.width(in: line, at: match.range(at: 2)) != width
        else { return nil }
        // From the end of the alt text to the `]`.
        let altEnd = match.range(at: 1).end
        let close = match.range(at: 3).location - 2
        return (
            NSRange(location: altEnd, length: close - altEnd), width.map { "|\($0)" } ?? ""
        )
    }

    /// The text that puts images for `targets` on lines of their own when it
    /// replaces `range` of `text`. It starts a new line unless `range` starts
    /// one, and always ends with a line break, so a caret left after it is on a
    /// line below the images.
    public static func insertion(of targets: [String], replacing range: NSRange, in text: NSString)
        -> String
    {
        insertion(
            of: targets,
            atLineStart: range.location == 0
                || isTerminator(text.character(at: range.location - 1))
        )
    }

    /// The same, for a caller that knows whether the insertion starts a line
    /// without having the whole text to hand.
    public static func insertion(of targets: [String], atLineStart: Bool) -> String {
        let lines = targets.map { self.text(target: $0) + "\n" }.joined()
        return (atLineStart ? "" : "\n") + lines
    }

    /// A longer line isn't an image, so a caller can skip a very long line
    /// without reading it.
    public static let maxLength = 1024

    private static func isTerminator(_ unit: unichar) -> Bool { unit == 0x0A || unit == 0x0D }
}
