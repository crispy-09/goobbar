// Render.swift: draws a plugin's region from its description (docs/plugin-protocol.md, "Describing what to show")
// and turns touches into the protocol's gesture events. The Touch Bar rules from LyricsBar apply throughout:
// nothing that moves every frame marks a view for layout (layers are moved with actions off), colours are baked
// into symbols, and hold timers run in the .common run loop mode so they fire while a touch is tracked.
import AppKit
import IOSurface

// MARK: - Helpers

func fmtTime(_ t: Double) -> String {
    let s = clampedInt(t.rounded(.down), 0, Int(Limits.seconds)) ?? 0
    return String(format: "%d:%02d", s / 60, s % 60)
}

/// A button of the host's own (✕, Reply, send) as the bar draws every button: its symbol or title alone, with
/// nothing behind it, dimmed while pressed.
func bareButton(_ b: NSButton, symbol: String? = nil, size: CGFloat = 13, color: NSColor = .white, title: String? = nil) {
    b.isBordered = false
    b.wantsLayer = true
    (b.cell as? NSButtonCell)?.highlightsBy = .contentsCellMask      // pressed: the alternate (dim) picture or title
    if let symbol {
        b.image = bakedSymbol(symbol, size, color)
        b.alternateImage = bakedSymbol(symbol, size, color.withAlphaComponent(0.4))
        b.imagePosition = .imageOnly
    }
    if let title {
        let font = NSFont.systemFont(ofSize: 14, weight: .semibold)
        b.attributedTitle = NSAttributedString(string: title, attributes: [.font: font, .foregroundColor: color])
        b.attributedAlternateTitle = NSAttributedString(string: title, attributes: [.font: font, .foregroundColor: color.withAlphaComponent(0.4)])
        b.imagePosition = .noImage
    }
}

func bakedSymbol(_ name: String, _ size: CGFloat, _ color: NSColor = .white, weight: NSFont.Weight = .semibold) -> NSImage? {
    let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: size, weight: weight).applying(.init(paletteColors: [color])))
    img?.isTemplate = false
    return img
}

/// Who a plugin is, as the host names it on the bar (PluginSession.trustName, from its signature, never from its own
/// `hello`): for a third-party plugin `mark` says who signed it ("Not signed by a developer", "Team ABCDE12345"),
/// `shortMark` is the same in fewer letters, and `name` is its signed identifier; GoobBar's own plugins have no mark
/// and go by their name.
struct TrustName: Equatable {
    let mark: String?, shortMark: String?, name: String
    /// As plain text (the debug dump).
    var plain: String { mark.map { "\($0) · \(name)" } ?? name }
}

/// The signer's mark is drawn in amber, a colour nothing else the host draws uses, so it reads as the host's and not
/// as part of a plugin's own text.
let trustMarkColor = NSColor(srgbRed: 1, green: 0.78, blue: 0.3, alpha: 1)

/// One line of the host's that names a plugin: `who`, then `joiner` and `rest` (a toast's text, a question), fitted to
/// `width` points. A third-party plugin's mark comes first and is never cut (the short mark when the long one leaves no
/// room); the identifier after it is shortened in its middle when it doesn't fit, keeping its start and end; `rest`
/// gets what is left and is cut at its end. Since the mark leads, an identifier made to look like one of GoobBar's own
/// banners ("GoobLink.incoming-call.from-contact") never starts the line and never pushes the mark off it.
func trustLine(_ who: TrustName?, joiner: String = ": ", rest: String, font: NSFont, color: NSColor, width: CGFloat,
               alignment: NSTextAlignment = .natural) -> NSAttributedString {
    let plain: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
    func w(_ s: String, _ a: [NSAttributedString.Key: Any]) -> CGFloat { ceil((s as NSString).size(withAttributes: a).width) }
    let out = NSMutableAttributedString()
    if let who {
        if let long = who.mark {
            var markAttrs = plain; markAttrs[.foregroundColor] = trustMarkColor
            let sep = " · ", minName = w("ab…yz", plain)
            let mark = w(long, markAttrs) + w(sep, plain) + minName > width ? who.shortMark ?? long : long
            let room = max(0, width - w(mark, markAttrs) - w(sep, plain))
            // the identifier gets what the rest doesn't need, and at least half of what follows the mark
            let restW = rest.isEmpty ? 0 : w(joiner + rest, plain)
            let name = middleFit(who.name, max(minName, room - min(restW, room / 2)), plain)
            out.append(NSAttributedString(string: mark, attributes: markAttrs))
            out.append(NSAttributedString(string: sep + name, attributes: plain))
        } else {
            out.append(NSAttributedString(string: who.name, attributes: plain))
        }
        if !rest.isEmpty { out.append(NSAttributedString(string: joiner + rest, attributes: plain)) }
    } else {
        out.append(NSAttributedString(string: rest, attributes: plain))
    }
    let p = NSMutableParagraphStyle(); p.alignment = alignment; p.lineBreakMode = .byTruncatingTail
    out.addAttribute(.paragraphStyle, value: p, range: NSRange(location: 0, length: out.length))
    return out
}

/// `s` shortened in its middle ("dev.goob…from-contact") to fit `room` points, or whole when it fits.
func middleFit(_ s: String, _ room: CGFloat, _ attrs: [NSAttributedString.Key: Any]) -> String {
    func w(_ t: String) -> CGFloat { ceil((t as NSString).size(withAttributes: attrs).width) }
    if w(s) <= room { return s }
    let c = Array(s)
    func cut(_ n: Int) -> String { let head = (n + 1) / 2; return String(c[0..<head]) + "…" + String(c[(c.count - (n - head))...]) }
    var lo = 0, hi = c.count - 1                              // the most characters kept that still fit
    while lo < hi { let mid = (lo + hi + 1) / 2; if w(cut(mid)) <= room { lo = mid } else { hi = mid - 1 } }
    return cut(lo)
}

extension NSColor {
    convenience init?(hex: String?) {
        guard var h = hex?.trimmingCharacters(in: .whitespaces), h.hasPrefix("#") else { return nil }
        h.removeFirst()
        guard h.count == 6, let v = UInt32(h, radix: 16) else { return nil }
        self.init(srgbRed: CGFloat((v >> 16) & 0xff) / 255, green: CGFloat((v >> 8) & 0xff) / 255, blue: CGFloat(v & 0xff) / 255, alpha: 1)
    }
}

/// A clock as the protocol (and the media source contract) defines it. Its fields were checked when the plugin's
/// description was cleaned (Limits.swift); they are clamped again here so the arithmetic stays finite whatever
/// built the JSON.
struct Clock {
    var position: Double, at: Double, rate: Double, duration: Double?, offset: Double
    init?(_ j: JSON?) {
        guard let j, let p = j.num("position", in: 0...Limits.seconds) else { return nil }
        position = p
        at = j.num("positionAt", in: 0...nowMs()) ?? nowMs()      // a time in the future is taken as now
        rate = j.num("rate", in: -16...16) ?? 0
        duration = j.num("duration", in: 0...Limits.seconds)
        offset = j.num("offset", in: -60...60) ?? 0
    }
    var moving: Bool { rate != 0 }
    /// Without the offset (seek bars, times).
    var now: Double {
        var p = position + (nowMs() - at) / 1000 * rate
        p = min(p, duration ?? Limits.seconds)
        return max(0, p)
    }
    /// With the offset (word lighting follows the sound).
    var heard: Double { max(0, now + offset) }
    var fraction: Double { guard let d = duration, d > 0 else { return 0 }; return now / d }
}

// MARK: - Items

class ItemView: NSView {
    let id: String
    var kind: String
    var spec: JSON = [:]
    /// Sends a protocol event to the plugin.
    var emit: (JSON) -> Void = { _ in }
    var gestures: Set<String> { Set((spec.list("gestures") as? [String]) ?? []) }
    /// Dropped from the description and fading out (0.22 s): takes no touches, and lets them through to whatever
    /// is beneath (an item that stays, gliding into its place) instead of swallowing them meanwhile.
    var leaving = false

    init(id: String, kind: String) {
        self.id = id; self.kind = kind
        super.init(frame: .zero)
        wantsLayer = true
        // what an item draws stays inside it: the region beside the strip doesn't clip (its picture behind the row
        // reaches under the strip, RegionView.underlay), so each item clips itself; and an item the row had no room
        // for has no width, so it shows nothing (ItemList.layoutRow)
        layer?.masksToBounds = true
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Takes a new description (`old` is the previous one, for transitions).
    func apply(_ spec: JSON, old: JSON) {
        self.spec = spec
        allowedTouchTypes = touchable ? [.direct] : []
        setAlpha(CGFloat(spec.num("alpha", in: 0...1) ?? 1), animated: !old.isEmpty)
    }
    /// A change of alpha (a cover dimming while paused) fades, as LyricsBar's does.
    func setAlpha(_ a: CGFloat, animated: Bool, duration: Double = 0.5) {
        guard abs(alphaValue - a) > 0.001 else { return }
        if animated { NSAnimationContext.runAnimationGroup { c in c.duration = duration; animator().alphaValue = a } }
        else { alphaValue = a }
    }
    var touchable: Bool { !gestures.isEmpty }
    /// Width for `"width": "fit"`.
    func fitWidth() -> CGFloat { 0 }
    /// Something here moves with a clock: called 20 times a second while one is running.
    var hasRunningClock: Bool { false }
    func tick() {}
    override func layout() { super.layout(); place() }
    override func setFrameSize(_ s: NSSize) {
        super.setFrameSize(s)
        place()
    }
    override func hitTest(_ p: NSPoint) -> NSView? { bounds.width < 1 || leaving ? nil : super.hitTest(p) }
    func place() {}

    // gestures: tap, hold, drag, raw (the same thresholds as LyricsBar)
    private var startX: CGFloat?
    private var startTime = Date()
    private var held = false, dragging = false
    /// When the last `drag` (and raw `moved`) was sent: at most 60 a second go to the plugin.
    private var lastDragSent = 0.0, lastRawSent = 0.0
    private var holdTimer: Timer?

    func send(_ kind: String, dx: CGFloat? = nil) {
        var m: JSON = ["type": "gesture", "item": id, "kind": kind]
        if let dx { m["dx"] = Double(dx) }
        emit(m)
    }
    func raw(_ phase: String, _ x: CGFloat) {
        guard gestures.contains("raw") else { return }
        emit(["type": "touch", "item": id, "phase": phase, "x": Double(x), "at": nowMs()])
    }

    override func touchesBegan(with event: NSEvent) {
        guard let t = event.touches(matching: .began, in: self).first else { return }
        let x = t.location(in: self).x
        startX = x; startTime = Date(); held = false; dragging = false
        raw("began", x)
        touchDown()
        holdTimer?.invalidate()
        guard gestures.contains("hold") else { return }
        let h = Timer(timeInterval: 0.5, repeats: false) { [weak self] _ in
            guard let self, self.startX != nil, !self.dragging else { return }
            self.held = true
            self.send("hold")
        }
        RunLoop.main.add(h, forMode: .common)
        holdTimer = h
    }
    override func touchesMoved(with event: NSEvent) {
        guard let s = startX, let t = event.touches(matching: .moved, in: self).first else { return }
        let x = t.location(in: self).x
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastRawSent >= 1.0 / 60 { lastRawSent = now; raw("moved", x) }
        guard !held else { return }
        let dx = x - s
        if !dragging && abs(dx) > 10 {
            dragging = true; holdTimer?.invalidate()
            if gestures.contains("drag") { send("dragBegan"); dragBegan() }
        }
        if dragging && gestures.contains("drag") {
            dragMoved(dx)                                        // the host's own drawing follows every move
            if now - lastDragSent >= 1.0 / 60 { lastDragSent = now; send("drag", dx: dx) }   // the plugin: 60 a second
        }
    }
    override func touchesEnded(with event: NSEvent) {
        holdTimer?.invalidate()
        guard let s = startX else { return }
        startX = nil
        let x = event.touches(matching: .ended, in: self).first?.location(in: self).x ?? s
        raw("ended", x)
        touchUp(inside: abs(x - s) < 10 || bounds.contains(NSPoint(x: x, y: bounds.midY)))
        if held { return }
        if dragging {
            dragging = false
            if gestures.contains("drag") { send("dragEnded", dx: x - s); dragEnded(x - s) }
            return
        }
        if abs(x - s) < 10 && Date().timeIntervalSince(startTime) < 0.5 { tapped() }
    }
    override func touchesCancelled(with event: NSEvent) {
        holdTimer?.invalidate()
        guard let s = startX else { return }
        startX = nil
        raw("cancelled", s)
        touchUp(inside: false)
        if dragging { dragging = false; if gestures.contains("drag") { send("dragCancelled"); dragEnded(nil) } }
    }
    func touchDown() {}
    func touchUp(inside: Bool) {}
    func tapped() { if gestures.contains("tap") { send("tap") } }
    func dragBegan() {}
    func dragMoved(_ dx: CGFloat) {}
    /// `dx`: where the finger let go; nil when the touch was cancelled.
    func dragEnded(_ dx: CGFloat?) {}
}

final class SpacerItem: ItemView {}

final class TextItem: ItemView {
    let label = PassLabel(labelWithString: "")
    private var lit = -1

    final class PassLabel: NSTextField {
        override func hitTest(_ p: NSPoint) -> NSView? { nil }      // touches go to the item
    }

    override init(id: String, kind: String) {
        super.init(id: id, kind: kind)
        label.wantsLayer = true
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.cell?.truncatesLastVisibleLine = true
        let sh = NSShadow(); sh.shadowColor = NSColor.black.withAlphaComponent(0.55); sh.shadowBlurRadius = 3
        sh.shadowOffset = .init(width: 0, height: -1)
        label.shadow = sh
        addSubview(label)
    }
    required init?(coder: NSCoder) { fatalError() }

    var runs: [JSON] {
        let r = spec.objs("runs")
        return r.isEmpty ? [["text": spec.str("text") ?? ""]] : r
    }
    var plain: String { runs.compactMap { $0.str("text") }.joined() }
    var clock: Clock? { Clock(spec.obj("clock")) }
    var timed: Bool { clock != nil && runs.contains { $0.num("t") != nil } }

    override func apply(_ spec: JSON, old: JSON) {
        let oldText = (old.objs("runs").isEmpty ? [["text": old.str("text") ?? ""]] : old.objs("runs")).compactMap { $0.str("text") }.joined()
        super.apply(spec, old: old)
        let changed = oldText != plain
        // after a swipe landed, the landed text stays until the plugin's text changes; when it changes to the same
        // text (the next song's title) nothing moves
        if settling || swiping { if changed { changedMeanwhile = true }; return }   // shown once the finger's swipe is done
        let holding = landed.map { $0.until > Date() } ?? false
        if holding && !changed { return }
        let sameAsLanded = holding && landed?.plain == plain
        landed = nil
        if changed, !old.isEmpty, !sameAsLanded {
            switch spec.str("transition") ?? "none" {
            case "push":
                let t = CATransition(); t.type = .push; t.subtype = .fromTop; t.duration = 0.22
                t.timingFunction = .init(name: .easeOut)
                label.layer?.add(t, forKey: "text")
            case "fade":
                let t = CATransition(); t.type = .fade; t.duration = 0.25
                label.layer?.add(t, forKey: "text")
            case "slideLeft", "slideRight":
                // the new text comes in from the side (a swipe to the next or previous song)
                let t = CATransition(); t.type = .push; t.subtype = spec.str("transition") == "slideLeft" ? .fromRight : .fromLeft
                t.duration = 0.4; t.timingFunction = .init(name: .easeInEaseOut)
                label.layer?.add(t, forKey: "text")
            default: break
            }
        }
        lit = -1
        draw(force: true)
        if changed || old.isEmpty || sameAsLanded { place() }       // the label is as wide as its text
    }

    private func font(_ weight: String?, size runSize: Double? = nil) -> NSFont {
        let size = CGFloat(max(9, min(18, runSize ?? spec.num("size") ?? 15)))
        let w: NSFont.Weight = ["regular": .regular, "medium": .medium, "semibold": .semibold, "bold": .bold][weight ?? spec.str("weight") ?? "semibold"] ?? .semibold
        return .systemFont(ofSize: size, weight: w)
    }

    func attributed(litUpTo n: Int?, runs given: [JSON]? = nil) -> NSAttributedString {
        let p = NSMutableParagraphStyle()
        p.alignment = .left           // the label is as wide as the text; place() puts it where it goes
        p.lineBreakMode = .byTruncatingTail
        let dim = CGFloat(spec.num("dimAlpha", in: 0...1) ?? 0.4)
        let a = NSMutableAttributedString()
        var timedIndex = 0
        for r in given ?? runs {
            var alpha = CGFloat(r.num("alpha", in: 0...1) ?? 1)
            if let n, r.num("t") != nil {
                if timedIndex >= n { alpha *= dim }
                timedIndex += 1
            }
            a.append(NSAttributedString(string: r.str("text") ?? "", attributes: [
                .font: font(r.str("weight"), size: r.num("size")), .foregroundColor: NSColor.white.withAlphaComponent(alpha), .paragraphStyle: p,
                .baselineOffset: r.num("size").map { max(0, (15 - $0) / 3) } ?? 0, .kern: r.num("size").map { $0 < 13 ? 1.2 : 0 } ?? 0]))
        }
        return a
    }

    /// How many timed runs have been reached.
    private func litCount() -> Int? {
        guard timed, let c = clock else { return nil }
        let pos = c.heard
        return runs.filter { ($0.num("t") ?? .infinity) <= pos }.count
    }

    private func draw(force: Bool) {
        guard landed == nil, !settling, !swiping else { return }
        let n = litCount()
        guard force || n != lit else { return }
        lit = n ?? -1
        label.attributedStringValue = attributed(litUpTo: n)
    }

    override var hasRunningClock: Bool { timed && (clock?.moving ?? false) }
    override func tick() { draw(force: false) }

    override func fitWidth() -> CGFloat { measure(attributed(litUpTo: nil)) + 2 }
    /// The width the label needs for this text: its cell's measure (insets and fallback fonts included).
    private func measure(_ a: NSAttributedString) -> CGFloat {
        let cell = NSTextFieldCell(textCell: "")
        cell.attributedStringValue = a
        cell.lineBreakMode = .byClipping
        return ceil(cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: 10_000, height: 100)).width) + 2
    }

    /// Centred text is centred on the glass (as LyricsBar's lyric is) when it fits there, else as close as it can be
    /// within the item; left-aligned text starts at the item's edge. While the strip beside the region is open (‹ or
    /// a slider: RegionView.narrowed) centred text starts at the item's left edge too, so the line stays by the
    /// cover rather than being pushed against the strip, and is cut short at the right as any line is.
    var centred: Bool {
        guard spec.str("align") == "center" else { return false }
        var v: NSView? = superview
        while let c = v, !(c is RegionView) { v = c.superview }
        return !((v as? RegionView)?.narrowed ?? false)
    }
    override func place() {
        let h = ceil(label.intrinsicContentSize.height)
        var x: CGFloat = 0, w = bounds.width
        if centred, let win = window {
            let textW = min(bounds.width, measure(label.attributedStringValue))
            let mid = convert(NSPoint(x: win.frame.width / 2, y: 0), from: nil).x
            x = max(0, min(bounds.width - textW, (mid - textW / 2).rounded()))
            w = textW
        }
        let f = NSRect(x: x, y: ((bounds.height - h) / 2).rounded(), width: w, height: h)
        if label.frame != f { Motion.setFrame(label, f) }
    }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); place() }

    // A dragged line follows the finger and glides back when let go. It moves by its layer's transform with
    // implicit actions off, never by its frame: a frame change on every touch makes the Touch Bar measure the
    // whole bar again (docs/seam.md, "Animation must not cause layout"; LyricsBar does the same).
    //
    // With `swipe` in the description (LyricsBar's swipe between songs): while the finger is down the line shows
    // `swipe.current` (the song), fading as it moves away, and what a swipe lands on comes in beside it: the next
    // song (`swipe.next`, else ⏭) to the left; to the right ↶ when `swipe.restart` (held for `hitch` after `land`
    // points), then the previous song (`swipe.previous`, else ⏮). Let go past `landAt` points and it slides into
    // place and stays there until the plugin's description changes.
    static let landAt: CGFloat = 60, land: CGFloat = 80, hitch: CGFloat = 70, fadeOver: CGFloat = 110
    private let preview = PassLabel(labelWithString: "")
    private var swiping = false, settling = false
    private var restore: NSAttributedString?
    private var shownTarget: String?
    private var landing: (target: String, start: CGFloat, rest: CGFloat, travel: CGFloat)?
    private var landed: (plain: String, until: Date)?
    private var changedMeanwhile = false
    private var swipeSpec: JSON? { spec.obj("swipe") }

    private func swipeText(_ target: String) -> NSAttributedString {
        if let r = swipeSpec?.objs(target), !r.isEmpty { return attributed(litUpTo: nil, runs: r) }
        let name = ["restart": "arrow.uturn.backward", "previous": "backward.end.fill", "next": "forward.end.fill"][target] ?? "music.note"
        let att = NSTextAttachment()
        if let img = bakedSymbol(name, 15) {
            att.image = img; att.bounds = CGRect(x: 0, y: -2, width: img.size.width, height: img.size.height)
        }
        let a = NSMutableAttributedString(attachment: att)
        let p = NSMutableParagraphStyle(); p.alignment = .left
        a.addAttributes([.font: font(nil), .paragraphStyle: p], range: NSRange(location: 0, length: a.length))
        return a
    }
    /// Where text of width `w` rests in this item: centred on the glass, or at the left edge.
    private func restX(_ w: CGFloat) -> CGFloat {
        guard centred, let win = window else { return 0 }
        let mid = convert(NSPoint(x: win.frame.width / 2, y: 0), from: nil).x
        return max(0, min(bounds.width - w, (mid - w / 2).rounded()))
    }

    /// Shows the plugin's own text again after a swipe.
    private func showSpec(fade: Bool) {
        if fade { let t = CATransition(); t.type = .fade; t.duration = 0.2; label.layer?.add(t, forKey: "text") }
        lit = -1; draw(force: true); place()
    }

    override func dragBegan() {
        guard let sw = swipeSpec else { return }
        swiping = true
        if let f = finishSwipe { finishSwipe = nil; f() }
        layer?.masksToBounds = true          // (always so: ItemView clips)
        label.layer?.removeAnimation(forKey: "text")
        restore = nil
        let cur = sw.objs("current")
        if !cur.isEmpty {
            let a = attributed(litUpTo: nil, runs: cur)
            if a.string != label.attributedStringValue.string {
                restore = label.attributedStringValue
                let t = CATransition(); t.type = .fade; t.duration = 0.15
                label.layer?.add(t, forKey: "text")
                label.attributedStringValue = a
                placeLabel(width: measure(a))
            }
        }
        if preview.superview == nil {
            preview.wantsLayer = true; preview.lineBreakMode = .byTruncatingTail; preview.maximumNumberOfLines = 1
            preview.shadow = label.shadow
            addSubview(preview)
        }
        preview.isHidden = true; shownTarget = nil; landing = nil
    }
    private func placeLabel(width: CGFloat) {
        let h = ceil(label.intrinsicContentSize.height)
        let w = min(bounds.width, width)
        label.frame = NSRect(x: restX(w), y: ((bounds.height - h) / 2).rounded(), width: w, height: h)
    }

    override func dragMoved(_ dx: CGFloat) {
        guard let l = label.layer else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        l.removeAnimation(forKey: "back")
        l.setAffineTransform(CGAffineTransform(translationX: dx, y: 0))
        CATransaction.commit()
        guard swiping, let sw = swipeSpec else { return }
        label.alphaValue = max(0, 1 - abs(dx) / Self.fadeOver)
        let restart = sw.bool("restart") ?? false
        var target = dx < 0 ? "next" : (restart ? "restart" : "previous")
        func width(_ t: String) -> CGFloat { min(measure(swipeText(t)) + 4, bounds.width - 6) }
        let gap: CGFloat = (swipeSpec?.objs(target).isEmpty ?? true) ? 30 : 48
        let cur = label.attributedStringValue
        let curLeft = label.frame.minX, curW = min(label.frame.width, measure(cur))
        var w = width(target)
        var px = dx < 0 ? curLeft + curW + gap + dx : curLeft - gap - w + dx
        var alpha = min(1, abs(dx) / 40)
        if target == "restart" {
            let held = curLeft - gap - w + min(dx, Self.land)          // ↶ stops after `land`
            px = held
            let h = Self.hitch / 2
            alpha = min(alpha, 1 - max(0, min(1, (dx - Self.land - h) / h)))
            if dx > Self.land + Self.hitch {
                let s = dx - Self.land - Self.hitch
                target = "previous"
                let right = held + w
                w = width(target)
                px = right - w + s
                alpha = min(1, s / 40)
            }
        }
        if shownTarget != target {
            if let old = shownTarget, old != "restart", target != "restart" {
                let t = CATransition(); t.type = .fade; t.duration = 0.15
                preview.layer?.add(t, forKey: "swap")
            }
            preview.attributedStringValue = swipeText(target)
            shownTarget = target
        }
        let rest = restX(w)
        landing = (target, px - dx, rest, dx + (rest - px))
        CATransaction.begin(); CATransaction.setDisableActions(true)
        preview.frame = NSRect(x: px, y: label.frame.minY, width: w, height: label.frame.height)
        preview.alphaValue = alpha
        preview.isHidden = false
        CATransaction.commit()
    }

    private var finishSwipe: (() -> Void)?
    override func dragEnded(_ dx: CGFloat?) {
        guard let l = label.layer else { return }
        let wasSwiping = swiping
        swiping = false
        if wasSwiping, let dx, abs(dx) > Self.landAt, let g = landing, !preview.isHidden {
            // landed: the preview slides into place, the line slides on and fades, then the line shows it
            settling = true
            let landedText = preview.attributedStringValue
            NSAnimationContext.runAnimationGroup { c in
                c.duration = 0.3; c.timingFunction = .init(name: .easeOut)
                preview.animator().setFrameOrigin(NSPoint(x: g.rest, y: preview.frame.minY))
                preview.animator().alphaValue = 1
                label.animator().alphaValue = 0
            }
            let m = CABasicAnimation(keyPath: "transform.translation.x")
            m.fromValue = l.affineTransform().tx; m.toValue = g.travel; m.duration = 0.3
            m.timingFunction = .init(name: .easeOut)
            l.setAffineTransform(CGAffineTransform(translationX: g.travel, y: 0))
            l.add(m, forKey: "back")
            let finish = { [weak self] in
                guard let self else { return }
                CATransaction.begin(); CATransaction.setDisableActions(true)
                l.removeAnimation(forKey: "back"); l.setAffineTransform(.identity)
                self.label.attributedStringValue = landedText
                self.placeLabel(width: self.measure(landedText))
                self.label.alphaValue = 1
                self.preview.isHidden = true
                // (the line stays clipped to its item: ItemView)
                CATransaction.commit()
                self.settling = false
                // held until the plugin's text changes (an icon, ↶ ⏮ ⏭, never equals it), at most 4 s; if what it
                // sent while this slid is already the landed text, that is shown now
                if self.plain == landedText.string { self.lit = -1; self.draw(force: true); self.place() }
                else if self.changedMeanwhile { self.showSpec(fade: true) }
                else { self.landed = (landedText.string, Date().addingTimeInterval(4)) }
                self.changedMeanwhile = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
                    guard let self, let ld = self.landed, ld.until <= Date().addingTimeInterval(0.1), !self.swiping else { return }
                    self.landed = nil
                    self.showSpec(fade: true)
                }
            }
            finishSwipe = finish
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.32) { [weak self] in
                guard let self, let f = self.finishSwipe else { return }
                self.finishSwipe = nil; f()
            }
            restore = nil
            return
        }
        // back to the middle
        let from = (l.presentation() ?? l).affineTransform()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        l.setAffineTransform(.identity)
        CATransaction.commit()
        let a = CABasicAnimation(keyPath: "transform")
        a.fromValue = NSValue(caTransform3D: CATransform3DMakeAffineTransform(from))
        a.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        a.duration = 0.2
        a.timingFunction = .init(name: .easeOut)
        l.add(a, forKey: "back")
        guard wasSwiping else { return }
        NSAnimationContext.runAnimationGroup({ c in
            c.duration = 0.25
            label.animator().alphaValue = 1
            if let g = landing { preview.animator().setFrameOrigin(NSPoint(x: g.start, y: preview.frame.minY)) }
            preview.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self, !self.swiping else { return }
            self.preview.isHidden = true
            // (still clipped to its item)
            // back to what the line showed (or what the plugin sent meanwhile)
            if self.restore != nil || self.changedMeanwhile { self.showSpec(fade: true) }
            self.restore = nil; self.changedMeanwhile = false
        })
        landing = nil
    }
    /// The swipe preview as drawn now, for the debug dump.
    var swipeState: String { "preview=\(preview.isHidden || preview.superview == nil ? "-" : "\"\(preview.stringValue)\" x=\(Int(preview.frame.minX)) alpha=\(String(format: "%.2f", preview.alphaValue))") lineAlpha=\(String(format: "%.2f", label.alphaValue)) held=\(landed != nil)" }
    /// The translation the line is drawn with now (0 at rest), for the debug dump.
    var dragOffset: CGFloat { label.layer?.affineTransform().tx ?? 0 }
}

final class SymbolItem: ItemView {
    let image = NSImageView()
    override init(id: String, kind: String) {
        super.init(id: id, kind: kind)
        image.imageScaling = .scaleNone
        addSubview(image)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func apply(_ spec: JSON, old: JSON) {
        super.apply(spec, old: old)
        image.image = bakedSymbol(spec.str("name") ?? "questionmark", CGFloat(spec.num("size", in: 6...Limits.symbolSize) ?? 14), NSColor(hex: spec.str("color")) ?? .white)
        place()
    }
    override func fitWidth() -> CGFloat { max(30, (image.image?.size.width ?? 14) + 12) }
    override func place() { image.frame = bounds }
}

final class ImageItem: ItemView {
    let image = NSImageView()
    var lookup: (String) -> NSImage? = { _ in nil }
    override init(id: String, kind: String) {
        super.init(id: id, kind: kind)
        image.imageScaling = .scaleProportionallyUpOrDown
        image.wantsLayer = true
        image.layer?.masksToBounds = true
        addSubview(image)
    }
    required init?(coder: NSCoder) { fatalError() }
    var side: CGFloat { CGFloat(max(8, min(30, spec.num("size") ?? 26))) }
    override func apply(_ spec: JSON, old: JSON) {
        super.apply(spec, old: old)
        let new = spec.str("imageId").flatMap(lookup)
        if spec.str("imageId") != old.str("imageId") {
            let t = CATransition(); t.type = .fade; t.duration = 0.3
            image.layer?.add(t, forKey: "img")
        }
        image.image = new
        image.layer?.cornerRadius = CGFloat(spec.num("corner", in: 0...15) ?? 0)
        place()
    }
    override func fitWidth() -> CGFloat { side + 4 }
    override func place() {
        let s = side
        image.frame = NSRect(x: ((bounds.width - s) / 2).rounded(), y: ((bounds.height - s) / 2).rounded(), width: s, height: s)
    }
    override func touchDown() { if touchable { image.alphaValue = 0.6 } }
    override func touchUp(inside: Bool) { image.alphaValue = 1 }
}

/// A button is its symbol or its text alone, in one colour, with nothing behind it (no plate, whatever `style`
/// says): it dims while pressed, and `selected` draws it in the theme's accent. The touch target is the item's
/// whole frame, as before.
final class ButtonItem: ItemView {
    let image = NSImageView()
    let title = NSTextField(labelWithString: "")
    let subtitle = NSTextField(labelWithString: "")
    var enabled: Bool { spec.bool("enabled") ?? true }
    /// The colour of a selected button's text (and of a symbol without a colour of its own): the theme's accent.
    static var accent: NSColor { NSColor(hex: ThemeWatcher.shared.current.accent) ?? .white }
    private var content: [NSView] { [image, title, subtitle] }
    override init(id: String, kind: String) {
        super.init(id: id, kind: kind)
        image.imageScaling = .scaleNone
        title.alignment = .center
        subtitle.alignment = .center
        for t in [title, subtitle] { t.lineBreakMode = .byTruncatingTail; t.cell?.truncatesLastVisibleLine = true }
        for v in content { v.wantsLayer = true; addSubview(v) }
    }
    required init?(coder: NSCoder) { fatalError() }
    override var touchable: Bool { true }
    override func apply(_ spec: JSON, old: JSON) {
        super.apply(spec, old: old)
        let selected = spec.bool("selected") == true
        let base: NSColor = selected ? Self.accent : .white
        let color = base.withAlphaComponent(enabled ? 1 : 0.35)
        // a symbol may take one colour of its own (the accent for "on", as the suite does)
        let symbolColor = (NSColor(hex: spec.str("color")) ?? base).withAlphaComponent(enabled ? 1 : 0.35)
        let centred = NSMutableParagraphStyle(); centred.alignment = .center; centred.lineBreakMode = .byTruncatingTail
        if let s = spec.str("symbol") {
            image.image = bakedSymbol(s, CGFloat(spec.num("size", in: 6...Limits.symbolSize) ?? 15), symbolColor)
            title.isHidden = true; image.isHidden = false
            subtitle.isHidden = true
        } else if let sub = spec.str("subtitle") {
            // two lines, as LyricsBar's Up Next pills: the title over a smaller, dimmer line
            title.attributedStringValue = NSAttributedString(string: spec.str("title") ?? "", attributes: [
                .font: NSFont.systemFont(ofSize: 11.5, weight: .semibold), .foregroundColor: color, .paragraphStyle: centred])
            subtitle.attributedStringValue = NSAttributedString(string: sub, attributes: [
                .font: NSFont.systemFont(ofSize: 9, weight: .medium), .foregroundColor: color.withAlphaComponent(enabled ? 0.6 : 0.3), .paragraphStyle: centred])
            title.isHidden = false; subtitle.isHidden = false; image.isHidden = true
        } else {
            title.attributedStringValue = NSAttributedString(string: spec.str("title") ?? "", attributes: [
                .font: NSFont.systemFont(ofSize: 14, weight: .medium), .foregroundColor: color, .paragraphStyle: centred])
            title.isHidden = false; subtitle.isHidden = true; image.isHidden = true
        }
        place()
    }
    override func fitWidth() -> CGFloat {
        if spec.str("symbol") != nil { return 44 }
        let w = max(title.attributedStringValue.size().width, subtitle.isHidden ? 0 : subtitle.attributedStringValue.size().width)
        return ceil(w) + (subtitle.isHidden ? 24 : 20)
    }
    override func place() {
        image.frame = bounds
        let h = ceil(title.intrinsicContentSize.height)
        if subtitle.isHidden {
            title.frame = NSRect(x: 0, y: ((bounds.height - h) / 2).rounded(), width: bounds.width, height: h)
        } else {
            let sh = ceil(subtitle.intrinsicContentSize.height)
            let top = ((bounds.height + h + sh - 4) / 2).rounded()
            title.frame = NSRect(x: 6, y: top - h, width: max(0, bounds.width - 12), height: h)
            subtitle.frame = NSRect(x: 6, y: top - h - sh + 4, width: max(0, bounds.width - 12), height: sh)
        }
    }
    /// Pressed: the glyph or text dims at once, and comes back over a moment.
    private(set) var pressed = false
    override func touchDown() {
        guard enabled else { return }
        pressed = true
        for v in content { v.layer?.removeAnimation(forKey: "unpress"); v.alphaValue = 0.4 }
    }
    override func touchUp(inside: Bool) {
        guard pressed else { return }
        pressed = false
        NSAnimationContext.runAnimationGroup { c in
            c.duration = Motion.duration; c.timingFunction = Motion.timing
            for v in content { v.animator().alphaValue = 1 }
        }
    }
    override func tapped() {
        guard enabled else { return }
        emit(["type": "press", "item": id])
    }
}

final class TimeItem: ItemView {
    let label = NSTextField(labelWithString: "0:00")
    private var shown = ""
    override init(id: String, kind: String) {
        super.init(id: id, kind: kind)
        label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        label.textColor = NSColor.white.withAlphaComponent(0.85)
        addSubview(label)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func apply(_ spec: JSON, old: JSON) {
        super.apply(spec, old: old)
        label.alignment = spec.str("show") == "remaining" ? .left : .right
        shown = ""; tick()
    }
    override var hasRunningClock: Bool { Clock(spec.obj("clock"))?.moving ?? false }
    override func tick() {
        guard let c = Clock(spec.obj("clock")) else { return }
        let s = spec.str("show") == "remaining" ? "-" + fmtTime((c.duration ?? c.now) - c.now) : fmtTime(c.now)
        if s != shown { shown = s; label.stringValue = s }
    }
    override func fitWidth() -> CGFloat { 42 }
    override func place() {
        let h = ceil(label.intrinsicContentSize.height)
        label.frame = NSRect(x: 0, y: ((bounds.height - h) / 2).rounded(), width: bounds.width, height: h)
    }
}

/// `line`: 2 pt along the bottom edge of the region. `bar`: a slim slider in the row (seekable if asked).
final class ProgressItem: ItemView {
    let track = CALayer(), fill = CALayer(), knob = CALayer()
    private var scrubbing: Double?
    var isLine: Bool { spec.str("style") != "bar" }
    override init(id: String, kind: String) {
        super.init(id: id, kind: kind)
        for l in [track, fill, knob] { layer?.addSublayer(l) }
        knob.backgroundColor = NSColor.white.cgColor
    }
    required init?(coder: NSCoder) { fatalError() }
    override var touchable: Bool { !isLine && (spec.bool("seekable") ?? false) }
    var color: NSColor { NSColor(hex: spec.str("color")) ?? .white }
    var fraction: Double {
        if let s = scrubbing { return s }
        if let c = Clock(spec.obj("clock")) { return c.fraction }
        return spec.num("value", in: 0...1) ?? 0
    }
    override func apply(_ spec: JSON, old: JSON) {
        super.apply(spec, old: old)
        // the progress line fades out while paused and back in when playing (LyricsBar's), rather than vanishing
        if isLine { setAlpha((spec.bool("hidden") ?? false) ? 0 : CGFloat(spec.num("alpha", in: 0...1) ?? 1), animated: !old.isEmpty, duration: 0.35) }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        if isLine {
            track.backgroundColor = NSColor.clear.cgColor
            fill.backgroundColor = color.withAlphaComponent(0.75).cgColor
            fill.cornerRadius = 1
            knob.isHidden = true
        } else {
            track.backgroundColor = NSColor.white.withAlphaComponent(0.25).cgColor
            fill.backgroundColor = color.cgColor
            track.cornerRadius = 1.5; fill.cornerRadius = 1.5
            knob.isHidden = !touchable
            knob.cornerRadius = 4
        }
        CATransaction.commit()
        place()
    }
    override var hasRunningClock: Bool { Clock(spec.obj("clock"))?.moving ?? false }
    override func tick() { place() }
    override func fitWidth() -> CGFloat { isLine ? 0 : 120 }
    override func place() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let f = CGFloat(max(0, min(1, fraction)))
        if isLine {
            track.frame = bounds
            fill.frame = CGRect(x: 0, y: 0, width: (bounds.width * f).rounded(), height: bounds.height)
        } else {
            let h: CGFloat = 3, y = ((bounds.height - h) / 2).rounded()
            track.frame = CGRect(x: 0, y: y, width: bounds.width, height: h)
            fill.frame = CGRect(x: 0, y: y, width: (bounds.width * f).rounded(), height: h)
            knob.frame = CGRect(x: (bounds.width * f - 4).rounded(), y: ((bounds.height - 8) / 2).rounded(), width: 8, height: 8)
        }
        CATransaction.commit()
    }
    // seeking
    private func fractionAt(_ event: NSEvent, _ phase: NSTouch.Phase) -> Double? {
        guard let t = event.touches(matching: phase, in: self).first, bounds.width > 0 else { return nil }
        return Double(max(0, min(1, t.location(in: self).x / bounds.width)))
    }
    private func seek(_ f: Double, _ phase: String) { emit(["type": "seek", "item": id, "fraction": f, "phase": phase]) }
    override func touchesBegan(with event: NSEvent) {
        guard touchable, let f = fractionAt(event, .began) else { return }
        scrubbing = f; place(); seek(f, "moved")
    }
    override func touchesMoved(with event: NSEvent) {
        guard touchable, scrubbing != nil, let f = fractionAt(event, .moved) else { return }
        scrubbing = f; place(); seek(f, "moved")
    }
    override func touchesEnded(with event: NSEvent) {
        guard touchable, let s = scrubbing else { return }
        let f = fractionAt(event, .ended) ?? s
        seek(f, "ended")
        // keep showing where the finger left it until the source's new state arrives (or a moment passes)
        scrubbing = f
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.scrubbing = nil; self?.place() }
    }
    override func touchesCancelled(with event: NSEvent) {
        guard touchable, let s = scrubbing else { return }
        seek(s, "cancelled"); scrubbing = nil; place()
    }
}

/// The fast path's picture: frames the plugin draws into shared memory, shown as the layer's contents. With
/// `place: "behind"` it spans the whole region beneath the row (a visualiser behind the lyric).
final class SurfaceItem: ItemView {
    var behind: Bool { spec.str("place") == "behind" }
    override init(id: String, kind: String) {
        super.init(id: id, kind: kind)
        layer?.contentsGravity = .resize
        layer?.magnificationFilter = .linear
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ p: NSPoint) -> NSView? { behind || gestures.isEmpty ? nil : super.hitTest(p) }
    /// Two IOSurfaces taken in turn: a frame is copied into the one not on screen and handed to the layer as is,
    /// so Core Animation neither converts nor copies it again (a CGImage was colour-converted on every commit:
    /// about 6 % of a core at 30 frames a second for the whole bar).
    /// Used only on the frame copy queue (`fill`); `present` and `blank` run on the main thread.
    private var shown: [IOSurface] = []
    private var next = 0
    /// Copies a frame into the IOSurface not on screen and returns it. Runs on the frame copy queue.
    func fill(_ src: UnsafeRawPointer, width: Int, height: Int, stride: Int) -> IOSurface? {
        if shown.first.map({ $0.width != width || $0.height != height }) ?? true {
            let props: [IOSurfacePropertyKey: Any] = [.width: width, .height: height, .bytesPerElement: 4, .pixelFormat: 0x42475241 /* 'BGRA' */]
            shown = (0..<2).compactMap { _ in IOSurface(properties: props) }
            guard shown.count == 2 else { shown = []; return nil }
        }
        let s = shown[next]; next ^= 1
        s.lock(options: [], seed: nil)
        let dst = s.baseAddress, ds = s.bytesPerRow
        if ds == stride { memcpy(dst, src, stride * height) }
        else { for y in 0..<height { memcpy(dst + y * ds, src + y * stride, min(ds, stride)) } }
        s.unlock(options: [], seed: nil)
        return s
    }
    func present(_ s: IOSurface) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        layer?.contents = s
        CATransaction.commit()
    }
    func blank() { layer?.contents = nil }
    override func fitWidth() -> CGFloat { CGFloat(spec.num("pixelWidth", in: 0...4000) ?? 0) / 2 }
}

final class GroupItem: ItemView {
    var children: ItemList!
    override init(id: String, kind: String) {
        super.init(id: id, kind: kind)
        layer?.masksToBounds = true             // what it holds stays inside it
        clipsToBounds = true
    }
    required init?(coder: NSCoder) { fatalError() }
    /// Nothing is drawn behind a group: `style: "pill"` is drawn as `none` (docs/plugin-protocol.md, "Buttons").
    override func apply(_ spec: JSON, old: JSON) {
        super.apply(spec, old: old)
        children.set(spec.objs("items"))
    }
    override var hasRunningClock: Bool { children.views.contains { $0.hasRunningClock } }
    override func tick() { children.views.forEach { $0.tick() } }
    override func fitWidth() -> CGFloat { children.fitWidth(gapDefault: 0) + 4 }
    override func place() {
        // narrower than its inset (a zero-width group): an empty rect, not `CGRect.null`
        let r = bounds.width > 4 ? bounds.insetBy(dx: 2, dy: 0) : NSRect(x: bounds.minX, y: bounds.minY, width: 0, height: bounds.height)
        children.layoutRow(in: r, gapDefault: 0)
    }
}

// MARK: - A row of items, matched by id

final class ItemList {
    weak var container: NSView?
    var views: [ItemView] = []
    var specs: [String: JSON] = [:]
    let emit: (JSON) -> Void
    let images: (String) -> NSImage?
    /// The `line` progress items, laid out along the bottom edge instead of in the row.
    var lines: [ProgressItem] { views.compactMap { $0 as? ProgressItem }.filter(\.isLine) }
    /// Surfaces placed behind the row: they span the whole row's rectangle, beneath everything else.
    var behind: [SurfaceItem] { views.compactMap { $0 as? SurfaceItem }.filter(\.behind) }
    /// Laid out outside the row.
    private func outOfRow(_ v: ItemView) -> Bool { ((v as? ProgressItem)?.isLine ?? false) || ((v as? SurfaceItem)?.behind ?? false) }

    init(container: NSView, emit: @escaping (JSON) -> Void, images: @escaping (String) -> NSImage?) {
        self.container = container; self.emit = emit; self.images = images
    }

    static func make(_ kind: String, _ id: String) -> ItemView {
        switch kind {
        case "text": return TextItem(id: id, kind: kind)
        case "symbol": return SymbolItem(id: id, kind: kind)
        case "image": return ImageItem(id: id, kind: kind)
        case "button": return ButtonItem(id: id, kind: kind)
        case "time": return TimeItem(id: id, kind: kind)
        case "progress": return ProgressItem(id: id, kind: kind)
        case "group": return GroupItem(id: id, kind: kind)
        case "surface": return SurfaceItem(id: id, kind: kind)
        case "strip": return StripItem(id: id, kind: kind)
        default: return SpacerItem(id: id, kind: kind)        // spacer, and kinds this host doesn't know
        }
    }

    /// Replaces the row (`render`). Items with the same id and kind are kept and updated.
    func set(_ list: [JSON]) {
        guard let container else { return }
        var old: [String: ItemView] = [:]
        for v in views { old[v.id] = v }
        var next: [ItemView] = []
        var seen = Set<String>()
        for (i, s) in list.prefix(Limits.items).enumerated() {
            let kind = s.str("kind") ?? "spacer"
            var id = s.str("id") ?? "#\(i)"
            if seen.contains(id) { id += "#\(i)" }
            seen.insert(id)
            let v: ItemView
            var prev: JSON = [:]
            if let o = old[id], o.kind == kind { v = o; prev = specs[id] ?? [:]; old[id] = nil }
            else {
                v = ItemList.make(kind, id)
                v.emit = emit
                if let img = v as? ImageItem { img.lookup = images }
                if let g = v as? GroupItem { g.children = ItemList(container: g, emit: emit, images: images) }
                if kind == "surface", s.str("place") == "behind" { container.addSubview(v, positioned: .below, relativeTo: nil) }
                else { container.addSubview(v) }
            }
            specs[id] = s
            let lineProgress = kind == "progress" && s.str("style") != "bar"      // fades instead (ProgressItem)
            v.isHidden = lineProgress ? false : s.bool("hidden") ?? false
            // an item whose description hasn't changed isn't touched (an `update` re-sends the whole region)
            if prev.isEmpty || !(s as NSDictionary).isEqual(to: prev) { v.apply(s, old: prev) }
            // what a new description brings in fades in, and what it drops fades out (LyricsBar's 0.2 s when the
            // controls open over the line), except on the region's first picture
            if prev.isEmpty && !views.isEmpty && !v.isHidden {
                let a = v.alphaValue
                v.alphaValue = 0
                NSAnimationContext.runAnimationGroup { c in c.duration = Motion.duration; c.timingFunction = Motion.timing; v.animator().alphaValue = a }
            }
            next.append(v)
        }
        for v in old.values {
            specs[v.id] = nil
            v.allowedTouchTypes = []
            v.leaving = true
            NSAnimationContext.runAnimationGroup({ c in c.duration = Motion.duration; c.timingFunction = Motion.timing; v.animator().alphaValue = 0 },
                                                 completionHandler: { v.removeFromSuperview() })
        }
        views = next
    }

    private func gap(_ s: JSON, first: Bool, _ def: CGFloat) -> CGFloat { first ? 0 : CGFloat(s.num("gap", in: 0...200) ?? Double(def)) }
    private func fixed(_ s: JSON) -> CGFloat? { s.num("width", in: 0...1000).map { CGFloat($0) } }

    func fitWidth(gapDefault: CGFloat) -> CGFloat {
        var w: CGFloat = 0, first = true
        for v in views where !v.isHidden && !outOfRow(v) {
            w += gap(v.spec, first: first, gapDefault)
            if let n = fixed(v.spec) { w += n } else if v.spec.str("width") != "flex" { w += v.fitWidth() }
            first = false
        }
        return w
    }

    /// Frames for the row, left to right: fixed widths, then fitting ones, then flexible ones share the rest. An
    /// item is never squeezed below its width: one that doesn't fit whole (nor any after it) gets no width at all
    /// and shows nothing, so a narrower region drops items from the right end instead of shrinking its buttons.
    /// Frames glide while the bar is laid out after the user's touch (Motion.active).
    func layoutRow(in r: NSRect, gapDefault: CGFloat) {
        let r = r.isNull || !r.width.isFinite || r.width < 0 ? NSRect(x: 0, y: 0, width: 0, height: r.isNull ? 0 : max(0, r.height)) : r
        let row = views.filter { v in !v.isHidden && !outOfRow(v) }
        var widths: [CGFloat] = []
        var used: CGFloat = 0, flex = 0
        for (i, v) in row.enumerated() {
            used += gap(v.spec, first: i == 0, gapDefault)
            if let n = fixed(v.spec) { widths.append(n); used += n }
            else if v.spec.str("width") == "flex" { widths.append(-1); flex += 1 }
            else { let w = v.fitWidth(); widths.append(w); used += w }
        }
        let share = flex > 0 ? max(0, (r.width - used) / CGFloat(flex)) : 0
        var x = r.minX
        var full = false
        for (i, v) in row.enumerated() {
            x += gap(v.spec, first: i == 0, gapDefault)
            let w = widths[i] < 0 ? share : widths[i]
            if !full && x + w > r.maxX + 0.5 && widths[i] >= 0 { full = true }
            let f = full ? NSRect(x: min(x, r.maxX).rounded(), y: r.minY, width: 0, height: r.height)
                         : NSRect(x: x.rounded(), y: r.minY, width: max(0, min(w, r.maxX - x)).rounded(), height: r.height)
            Motion.setFrame(v, f)
            x += w
        }
        // a surface behind the row: the region's rectangle, and for GoobBar's own plugins the bar's margins and the
        // strip beside it too (RegionView.underlay); a progress line runs the same width, so it ends at the bar's
        // edge and not where the strip's buttons begin
        let u: (left: CGFloat, right: CGFloat) = (container as? RegionView)?.underlay ?? (0, 0)
        for l in lines where !l.isHidden {
            let f = NSRect(x: r.minX - u.left, y: 0, width: r.width + u.left + u.right, height: 2)
            if l.frame != f { l.frame = f }
        }
        let under = NSRect(x: r.minX - u.left, y: r.minY, width: r.width + u.left + u.right, height: r.height)
        for b in behind where !b.isHidden { if b.frame != under { b.frame = under } }
    }
}

// MARK: - A plugin's region

final class RegionView: NSView {
    var list: ItemList!
    private var clockTimer: Timer?
    /// How far past its left and right edges a `behind` surface reaches: set by the bar for GoobBar's own plugins
    /// (to the bar's edges and under the strip, which is drawn over it). Otherwise nothing a plugin draws leaves its
    /// region.
    var underlay: (left: CGFloat, right: CGFloat) = (0, 0) {
        didSet {
            guard underlay != oldValue else { return }
            let inside = underlay == (0, 0)
            layer?.masksToBounds = inside; clipsToBounds = inside
            relayout()
        }
    }
    /// Fading out (Motion.fadeOut): already takes no touches.
    var fading = false
    /// The strip beside it is open (‹ or a slider): the region is narrower for a moment, and a centred line
    /// starts at its item's left edge instead of moving towards the glass's middle (TextItem.place).
    var narrowed = false {
        didSet { if narrowed != oldValue { relayoutText() } }
    }

    init(emit: @escaping (JSON) -> Void, images: @escaping (String) -> NSImage?) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true             // a plugin draws only inside its own region
        clipsToBounds = true
        list = ItemList(container: self, emit: emit, images: images)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ p: NSPoint) -> NSView? { fading ? nil : super.hitTest(p) }

    /// Shows a cleaned description (DescriptionCleaner): a `render`, or the region after `update`s were merged in.
    /// Items that stay glide to their new places (the controls folding in and out); new ones fade in.
    func render(_ items: [JSON]) {
        let first = list.views.isEmpty
        list.set(items)
        if first { relayout() } else { Motion.animating { relayout() } }
        clocks()
    }

    /// Lays the row out now. Only called for a new description or a new size, never from a clock.
    func relayout() { list.layoutRow(in: bounds, gapDefault: 8) }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); relayout() }
    private func relayoutText() {
        func walk(_ l: ItemList) { for v in l.views { if let t = v as? TextItem { t.place() }; if let g = v as? GroupItem { walk(g.children) } } }
        Motion.animating { walk(list) }
    }

    /// Runs the clock-driven items 20 times a second while one of them moves; stops when none does.
    private func clocks() {
        let running = list.views.contains { !$0.isHidden && $0.hasRunningClock }
        if running, clockTimer == nil {
            let t = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
                guard let self else { return }
                for v in self.list.views where !v.isHidden { v.tick() }
            }
            RunLoop.main.add(t, forMode: .common)
            clockTimer = t
        } else if !running {
            clockTimer?.invalidate(); clockTimer = nil
        }
    }

    func stop() { clockTimer?.invalidate(); clockTimer = nil }
}
