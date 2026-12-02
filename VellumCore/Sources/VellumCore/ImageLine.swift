import Foundation

/// An image in plain text: a line holding only `![alt](target)`, the markdown
/// image syntax. What `target` names is up to the host.
///
/// Only whole lines count, because an image is shown through an `Embed`, which
/// replaces whole lines. The same syntax inside a sentence stays text.
public enum ImageLine {
    public struct Match: Equatable {
        /// The whole line, terminator included.
        public var range: NSRange
        public var alt: String
        public var target: String
    }

    /// The alt text is group 1 and the target group 2. Spaces and tabs around the
    /// image are allowed.
    private static let regex = try! NSRegularExpression(  // swiftlint:disable:this force_try
        pattern: #"^[ \t]*!\[([^\]\n\r]*)\]\(([^)\s]+)\)[ \t]*$"#,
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
                target: text.substring(with: $0.range(at: 2))
            )
        }
    }

    /// The text of an image line, without a terminator.
    public static func text(target: String, alt: String = "") -> String {
        "![\(alt)](\(target))"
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
