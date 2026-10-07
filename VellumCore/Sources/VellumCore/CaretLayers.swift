import AppKit

/// The editor's carets, drawn as sublayers of its view so the blink is an
/// opacity animation on the compositor rather than a redraw. Matches TextEdit's
/// smooth pulse rather than a hard blink.
///
/// One layer per visible cursor, reused across updates. Only the cursors on
/// screen get one, so a document full of cursors costs a viewport's worth of
/// layers rather than a document's worth.
///
/// Also owns the caret shown at the would-be drop point while a file drag
/// hovers. It can't be one of the ordinary carets, which the editor hides
/// unless it is the key window's first responder — neither is true of a
/// window being dragged onto.
final class CaretLayers {
    private unowned let view: NSView
    private var pool: [CALayer] = []

    /// May be dynamic; it is resolved against the view's appearance.
    var color: NSColor {
        didSet { appearanceDidChange() }
    }
    private lazy var dropCaret = makeLayer()

    private static let animationKey = "caretPulse"
    private static let pulseDuration: CFTimeInterval = 1.06

    init(view: NSView, color: NSColor) {
        self.view = view
        self.color = color
    }

    /// Shows a caret at each of `rects`, hiding the rest, and restarts the
    /// pulse so every caret is fully visible straight away.
    func show(at rects: [CGRect]) {
        while pool.count < rects.count { pool.append(makeLayer()) }
        for (i, l) in pool.enumerated() {
            if i < rects.count {
                l.isHidden = false
                l.frame = rects[i]
            } else {
                l.isHidden = true
                l.removeAnimation(forKey: Self.animationKey)
            }
        }
        if !rects.isEmpty { startPulse(count: rects.count) }
    }

    func appearanceDidChange() {
        let resolved = currentColor()
        for l in pool { l.backgroundColor = resolved }
    }

    /// Where the drop caret is drawn, or nil when it is hidden.
    var dropCaretFrame: CGRect? { dropCaret.isHidden ? nil : dropCaret.frame }

    func showDropCaret(at rect: CGRect) {
        dropCaret.backgroundColor = currentColor()
        dropCaret.frame = rect
        dropCaret.isHidden = false
    }

    func hideDropCaret() { dropCaret.isHidden = true }

    private func makeLayer() -> CALayer {
        let l = CALayer()
        l.actions = ["position": NSNull(), "bounds": NSNull(), "hidden": NSNull()]
        l.isHidden = true
        l.backgroundColor = currentColor()
        view.layer?.addSublayer(l)
        return l
    }

    private func currentColor() -> CGColor {
        var cg: CGColor = color.cgColor
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            cg = color.cgColor
        }
        return cg
    }

    /// Restarts the pulse on the first `count` layers. They all get the same
    /// animation with the same start time, so every caret blinks in phase.
    private func startPulse(count: Int) {
        let anim = CAKeyframeAnimation(keyPath: "opacity")
        // Long hold-on, brief fade-out, hold-off, fade-in. Mirrors TextEdit's
        // pulse: most of the cycle the caret is fully visible.
        anim.values = [1.0, 1.0, 0.0, 0.0, 1.0]
        anim.keyTimes = [0.0, 0.45, 0.55, 0.95, 1.0]
        anim.timingFunctions = [
            CAMediaTimingFunction(name: .linear), CAMediaTimingFunction(name: .easeInEaseOut),
            CAMediaTimingFunction(name: .linear), CAMediaTimingFunction(name: .easeInEaseOut),
        ]
        anim.duration = Self.pulseDuration
        anim.repeatCount = .infinity
        anim.beginTime = CACurrentMediaTime()
        for l in pool.prefix(count) {
            l.removeAnimation(forKey: Self.animationKey)
            l.add(anim, forKey: Self.animationKey)
        }
    }
}
