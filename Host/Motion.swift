// Motion.swift: the bar's few animations, all alike: 0.22 s, ease-out (‹ opening and closing, a slider coming up,
// the plugins' regions giving up or taking back width, the controls folding in and out, a takeover coming and
// going, a strip button appearing). Only what is drawn moves: a view's frame, which is what hit-testing reads,
// changes at once, and its layer glides there from where it was drawn, so a touch never waits for an animation
// and always lands where the view is going. With Reduce Motion on nothing slides; things fade instead.
import AppKit

enum Motion {
    static var duration: Double { 0.22 * slow }
    /// Development builds: GOOBBAR_SLOW_MOTION=10 makes every animation ten times longer, so a capture can catch one
    /// half way.
    static let slow: Double = {
        #if GOOB_DEBUG_HOOKS
        return Double(ProcessInfo.processInfo.environment["GOOBBAR_SLOW_MOTION"] ?? "").map { max(1, min(50, $0)) } ?? 1
        #else
        return 1
        #endif
    }()
    static var timing: CAMediaTimingFunction { CAMediaTimingFunction(name: .easeOut) }
    static var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    /// Set while a change the user caused (‹, a slider, a takeover) lays the bar out again: frame changes made
    /// meanwhile glide instead of jumping.
    static var active = false
    static func animating(_ body: () -> Void) {
        let was = active
        active = true
        body()
        active = was
    }

    /// Sets a view's frame. While `active` (or with `animated`), the layer slides and resizes from where it was
    /// drawn (its presentation, so a change in the middle of another one carries on from there). A view that had no
    /// size yet just appears there.
    /// `shift`: how far the view's superview moved meanwhile (the strip, which keeps the bar's right end), so the
    /// glide starts where the view was on the bar.
    static func setFrame(_ v: NSView, _ f: NSRect, animated: Bool? = nil, shift: CGFloat = 0) {
        guard v.frame != f || shift != 0 else { return }
        let old = v.frame
        guard let layer = v.layer, animated ?? active, !reduced, old.width > 0, !v.isHidden, v.superview != nil else {
            v.frame = f
            return
        }
        let shown = layer.presentation() ?? layer
        let fromPos = CGPoint(x: shown.position.x + shift, y: shown.position.y), fromSize = shown.bounds.size
        v.frame = f
        let a = layer.anchorPoint
        let toPos = CGPoint(x: f.minX + a.x * f.width, y: f.minY + a.y * f.height)
        if fromPos != toPos { add(layer, "position", NSValue(point: fromPos), NSValue(point: toPos), key: "goob.position") }
        if fromSize != f.size { add(layer, "bounds.size", NSValue(size: fromSize), NSValue(size: f.size), key: "goob.size") }
    }

    private static func add(_ layer: CALayer, _ path: String, _ from: Any, _ to: Any, key: String, duration: Double = Motion.duration) {
        let m = CABasicAnimation(keyPath: path)
        m.fromValue = from; m.toValue = to
        m.duration = duration
        m.timingFunction = timing
        layer.add(m, forKey: key)
    }

    /// Fades a view in (its layer's opacity only: the view takes touches from the start). With `from`, it also
    /// slides in from that offset (not with Reduce Motion). A view that was fading out turns back from where it was.
    static func fadeIn(_ v: NSView, from dx: CGFloat = 0, duration: Double = Motion.duration) {
        guard let layer = v.layer else { return }
        let start: Float = layer.animation(forKey: "goob.fadeOut") != nil ? (layer.presentation()?.opacity ?? 0) : 0
        reset(v)
        add(layer, "opacity", NSNumber(value: start), NSNumber(value: layer.opacity), key: "goob.fadeIn", duration: duration)
        if dx != 0, !reduced {
            let x = v.frame.minX + layer.anchorPoint.x * v.frame.width
            let m = CABasicAnimation(keyPath: "position.x")
            m.fromValue = x + dx; m.toValue = x
            m.duration = duration; m.timingFunction = timing
            layer.add(m, forKey: "goob.slideIn")
        }
    }

    /// A view going away: it stops taking touches at once (`gone` runs now, and must make it pass touches through
    /// or take it out of the way), fades out, and `done` runs at the end (remove it, or hide it).
    static func fadeOut(_ v: NSView, to dx: CGFloat = 0, done: @escaping () -> Void) {
        guard let layer = v.layer, v.superview != nil, !v.isHidden else { done(); return }
        let start = (layer.presentation() ?? layer).opacity
        CATransaction.begin()
        CATransaction.setCompletionBlock(done)
        add(layer, "opacity", NSNumber(value: start), NSNumber(value: 0), key: "goob.fadeOut")
        layer.removeAnimation(forKey: "goob.fadeIn")
        if dx != 0, !reduced {
            let m = CABasicAnimation(keyPath: "position.x")
            m.fromValue = layer.position.x; m.toValue = layer.position.x + dx
            m.duration = duration; m.timingFunction = timing
            layer.add(m, forKey: "goob.slideOut")
        }
        CATransaction.commit()
        // the model value is set too, so the layer stays invisible after the animation until `done` runs
        CATransaction.begin(); CATransaction.setDisableActions(true)
        layer.opacity = 0
        CATransaction.commit()
    }
    /// Undoes `fadeOut`'s model change on a view that is shown again.
    static func reset(_ v: NSView) {
        guard let layer = v.layer else { return }
        layer.removeAnimation(forKey: "goob.fadeOut"); layer.removeAnimation(forKey: "goob.slideOut")
        CATransaction.begin(); CATransaction.setDisableActions(true)
        layer.opacity = Float(v.alphaValue)
        CATransaction.commit()
    }
}
