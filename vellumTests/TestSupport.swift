import AppKit
import Testing

@testable import VellumCore
@testable import vellum

// Helpers shared across suites. Editor and layout-engine construction lives in
// `LayoutFixture`.

/// Empty selections at each of `positions`, in the form `selectionRanges`
/// reports them.
func carets(_ positions: [Int]) -> [NSRange] {
    positions.map { NSRange(location: $0, length: 0) }
}

// MARK: - Events

/// A key-down event, as `keyDown(with:)` receives it. Nothing reads `keyCode`:
/// bindings match on `specialKey` and `charactersIgnoringModifiers`, so passing
/// the real one only keeps the event honest.
func keyEvent(
    _ characters: String,
    _ modifiers: NSEvent.ModifierFlags = [],
    keyCode: UInt16 = 0,
    isARepeat: Bool = false
) -> NSEvent {
    NSEvent.keyEvent(
        with: .keyDown,
        location: .zero,
        modifierFlags: modifiers,
        timestamp: 0,
        windowNumber: 0,
        context: nil,
        characters: characters,
        charactersIgnoringModifiers: characters,
        isARepeat: isARepeat,
        keyCode: keyCode
    )!
}

/// Clicks the middle of the caret position for `index`, so tests can say where
/// a click lands in text terms rather than in points.
@MainActor
func click(_ view: EditorView, atCharIndex index: Int, modifiers: NSEvent.ModifierFlags = []) {
    guard let rect = view.caretRect(atCharIndex: index) else {
        Issue.record("no caret rect at offset \(index)")
        return
    }
    let inWindow = view.convert(CGPoint(x: rect.midX, y: rect.midY), to: nil)
    guard
        let event = NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: inWindow,
            modifierFlags: modifiers,
            timestamp: 0,
            windowNumber: view.window?.windowNumber ?? 0,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1
        )
    else {
        Issue.record("could not synthesise a mouse event")
        return
    }
    view.mouseDown(with: event)
}

// MARK: - Rendering

/// Pixels of `rect`, rendered the way AppKit renders a view offscreen.
@MainActor
func pixels(_ view: NSView, in rect: NSRect) throws -> Data {
    let rep = try #require(view.bitmapImageRepForCachingDisplay(in: rect))
    view.cacheDisplay(in: rect, to: rep)
    let data = try #require(rep.bitmapData)
    return Data(bytes: data, count: rep.bytesPerRow * rep.pixelsHigh)
}

/// Whether anything in `rect` was painted on top of the background fill.
@MainActor
func rendersContent(_ view: NSView, in rect: NSRect) throws -> Bool {
    let data = try pixels(view, in: rect)
    return data.contains { $0 != data.first }
}

// MARK: - Randomness

/// Deterministic generator, so a failure is reproducible from the seed.
/// `Benchmarks/main.swift` has its own copy, since it can't import test code.
struct SplitMix64: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// A value in `0..<upperBound`. Plain modulo rather than
    /// `Int.random(in:using:)`, so corpora built with it match the benchmarks'.
    mutating func int(_ upperBound: Int) -> Int { Int(next() % UInt64(upperBound)) }

    /// Includes both newline flavours so edits land in the middle of "\r\n"
    /// pairs, which is where line-index bookkeeping is easiest to get wrong.
    private static let alphabet: [Character] = [
        "a", "b", "c", " ", "-", "\n", "\n", "\r", "\r\n", "\t", "é", "🙂",
    ]

    /// Up to `maxLength` characters of text to insert in a random edit.
    mutating func randomInsert(maxLength: Int = 5) -> String {
        var out = ""
        for _ in 0..<Int.random(in: 0...maxLength, using: &self) {
            out.append(Self.alphabet.randomElement(using: &self)!)
        }
        return out
    }
}
