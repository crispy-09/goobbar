// Strip.swift: the `strip` item, a scrolling row of two-line cells that the host moves itself (LyricsBar's Up Next
// strip, Sources/TouchQueue.swift): a swipe scrolls it and a fling coasts; a tap on a cell sends `tap`; with `edit`,
// a hold picks a cell up, the others make room as it is dragged (the strip scrolls by itself near the edges), and
// letting go sends `move`, or `remove` when it was let go over the bin that appears at the right end; a swipe right
// at the start reveals a Clear pill, and a tap on it sends `clear`. Everything that follows the finger is layers
// moved with actions off, never frames, as the Touch Bar needs (docs/seam.md).
import AppKit

enum Tokens {
    /// GoobKit's dark `--palette-red` (ui/src/tokens.css), for destructive fills: the bin under a held cell, Clear.
    static let danger = NSColor(srgbRed: 0xea / 255, green: 0x0d / 255, blue: 0, alpha: 1)
}

final class StripItem: ItemView {
    struct Cell: Equatable { let id: String; let title: String; let sub: String }
    private(set) var cells: [Cell] = []
    private var pills: [CALayer] = []
    private let content = CALayer()
    private let clearLayer = CALayer(), binLayer = CALayer(), binBack = CALayer()
    private let font = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
    private let subFont = NSFont.systemFont(ofSize: 9, weight: .medium)
    private let spacing: CGFloat = 8, pillH: CGFloat = 30, binW: CGFloat = 52
    private var widths: [CGFloat] = [], xs: [CGFloat] = []
    private var contentW: CGFloat = 0
    private(set) var offset: CGFloat = 0
    private var editable: Bool { spec.bool("edit") ?? false }

    // touch state
    private var startX: CGFloat = 0, startOffset: CGFloat = 0, startTime = Date()
    private var tracking = false, moved = false
    private var holdTimer: Timer?
    private var link: CADisplayLink?
    private var lastFrame: CFTimeInterval = 0
    private(set) var coastV: CGFloat = 0
    private(set) var lifted: Int?
    private var liftOrigin = 0
    private var grabDX: CGFloat = 0
    private var fingerX: CGFloat = 0
    private var overBin = false { didSet { if overBin != oldValue { styleLifted() } } }
    private var velocity: CGFloat = 0, lastSample: (x: CGFloat, t: TimeInterval) = (0, 0)
    private let clearW: CGFloat = 62
    private var maxPull: CGFloat { clearW + spacing }
    private(set) var pull: CGFloat = 0
    private var pullStart: CGFloat = 0
    private var pulling = false
    private var lastInteract = 0.0

    override init(id: String, kind: String) {
        super.init(id: id, kind: kind)
        layer?.masksToBounds = true
        layer?.cornerRadius = 7
        layer?.addSublayer(content)
        // the bin sits on a strip of the bar's own black, so the cells scroll under it rather than show through
        for l in [clearLayer, binBack, binLayer] { l.anchorPoint = .zero; l.opacity = 0; layer?.addSublayer(l) }
        binBack.backgroundColor = NSColor.black.cgColor
    }
    required init?(coder: NSCoder) { fatalError() }
    override var touchable: Bool { true }
    override func fitWidth() -> CGFloat { min(contentW, 600) }
    private var scale: CGFloat { window?.backingScaleFactor ?? 2 }

    override func apply(_ spec: JSON, old: JSON) {
        super.apply(spec, old: old)
        let next = spec.objs("cells").map { Cell(id: $0.str("id") ?? "", title: $0.str("title") ?? "", sub: $0.str("subtitle") ?? "") }
        // a cell held up keeps its place until it is let go; the plugin's next description follows the edit
        if lifted != nil { pendingCells = next; return }
        if next != cells || spec.num("revision") != old.num("revision") { cells = next; rebuild() }
    }
    private var pendingCells: [Cell]?

    // MARK: drawing

    private func render(_ c: Cell, width w: CGFloat) -> CGImage? {
        let img = NSImage(size: NSSize(width: w, height: pillH), flipped: false) { r in
            NSColor.white.withAlphaComponent(0.14).setFill()
            NSBezierPath(roundedRect: r, xRadius: 7, yRadius: 7).fill()
            let para = NSMutableParagraphStyle(); para.lineBreakMode = .byTruncatingTail; para.alignment = .center
            let t = NSAttributedString(string: c.title, attributes: [.font: self.font, .foregroundColor: NSColor.white, .paragraphStyle: para])
            let a = NSAttributedString(string: c.sub, attributes: [.font: self.subFont, .foregroundColor: NSColor.white.withAlphaComponent(0.6), .paragraphStyle: para])
            let th = ceil(self.font.ascender - self.font.descender), ah = c.sub.isEmpty ? 0 : ceil(self.subFont.ascender - self.subFont.descender)
            let gap: CGFloat = c.sub.isEmpty ? 0 : -1
            let y0 = (r.height - (th + ah + gap)) / 2
            let box = { (y: CGFloat, h: CGFloat) in NSRect(x: 10, y: y, width: r.width - 20, height: h) }
            if !c.sub.isEmpty { a.draw(with: box(y0, ah), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine]) }
            t.draw(with: box(y0 + ah + gap, th), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            return true
        }
        var rect = NSRect(x: 0, y: 0, width: w * scale, height: pillH * scale)
        return img.cgImage(forProposedRect: &rect, context: nil, hints: nil)
    }
    private func renderLabel(_ text: String?, symbol: String?, width: CGFloat, fill: NSColor) -> CGImage? {
        let img = NSImage(size: NSSize(width: width, height: pillH), flipped: false) { r in
            fill.setFill()
            NSBezierPath(roundedRect: r, xRadius: 7, yRadius: 7).fill()
            if let text {
                let para = NSMutableParagraphStyle(); para.alignment = .center
                let t = NSAttributedString(string: text, attributes: [.font: self.font, .foregroundColor: NSColor.white, .paragraphStyle: para])
                let h = ceil(self.font.ascender - self.font.descender)
                t.draw(with: NSRect(x: 0, y: (r.height - h) / 2, width: r.width, height: h), options: .usesLineFragmentOrigin)
            }
            if let symbol, let s = bakedSymbol(symbol, 14) {
                s.draw(in: NSRect(x: (r.width - s.size.width) / 2, y: (r.height - s.size.height) / 2, width: s.size.width, height: s.size.height))
            }
            return true
        }
        var rect = NSRect(x: 0, y: 0, width: width * scale, height: pillH * scale)
        return img.cgImage(forProposedRect: &rect, context: nil, hints: nil)
    }

    /// Layers that have their picture: only those near the visible part (a long queue froze LyricsBar's bar when
    /// every cell was drawn at once).
    private var drawn = Set<ObjectIdentifier>()
    private func draw() {
        guard xs.count == pills.count, widths.count == pills.count, cells.count == pills.count, bounds.width > 0 else { return }
        let lo = offset - pull - 500, hi = offset - pull + bounds.width + 500
        for i in pills.indices where xs[i] + widths[i] > lo && xs[i] < hi || i == lifted {
            if drawn.insert(ObjectIdentifier(pills[i])).inserted { pills[i].contents = render(cells[i], width: widths[i]) }
        }
        guard drawn.count > 60 else { return }
        for i in pills.indices where i != lifted && (xs[i] + widths[i] < lo - 1500 || xs[i] > hi + 1500) {
            if drawn.remove(ObjectIdentifier(pills[i])) != nil { pills[i].contents = nil }
        }
    }

    private var measured: [String: CGFloat] = [:]
    private func measure(_ c: Cell) -> CGFloat {
        let k = c.title + "\n" + c.sub
        if let w = measured[k] { return w }
        let w = max((c.title as NSString).size(withAttributes: [.font: font]).width, (c.sub as NSString).size(withAttributes: [.font: subFont]).width)
        let r = max(70, min(200, ceil(w) + 24))
        if measured.count > 2000 { measured = [:] }
        measured[k] = r
        return r
    }

    private func rebuild() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        pills.forEach { $0.removeFromSuperlayer() }
        widths = cells.map(measure)
        drawn = []
        pills = widths.map { w in
            let l = CALayer()
            l.contentsScale = scale
            l.bounds = CGRect(x: 0, y: 0, width: w, height: pillH)
            l.anchorPoint = .zero
            content.addSublayer(l)
            return l
        }
        lifted = nil
        for l in [clearLayer, binLayer] { l.contentsScale = scale }
        clearLayer.contents = renderLabel(spec.str("clearTitle") ?? "Clear", symbol: nil, width: clearW, fill: Tokens.danger.withAlphaComponent(0.75))
        clearLayer.bounds = CGRect(x: 0, y: 0, width: clearW, height: pillH)
        binLayer.bounds = CGRect(x: 0, y: 0, width: binW, height: pillH)
        styleBin()
        setPull(cells.isEmpty || !editable ? 0 : pull, animated: false)
        place(animated: false)
        CATransaction.commit()
    }

    private func setPull(_ p: CGFloat, animated: Bool) {
        pull = max(0, min(maxPull, p))
        CATransaction.begin(); CATransaction.setDisableActions(!animated); CATransaction.setAnimationDuration(0.2)
        clearLayer.position = CGPoint(x: pull - maxPull, y: (bounds.height - pillH) / 2)
        clearLayer.opacity = Float(pull / maxPull)
        content.frame = CGRect(x: -offset + pull, y: 0, width: max(contentW, bounds.width), height: bounds.height)
        CATransaction.commit()
    }

    private func place(animated: Bool) {
        recalcXs()
        CATransaction.begin(); CATransaction.setDisableActions(!animated); CATransaction.setAnimationDuration(0.18)
        let y = (bounds.height - pillH) / 2
        for (i, l) in pills.enumerated() where i != lifted { l.position = CGPoint(x: xs[i], y: y) }
        binLayer.position = CGPoint(x: bounds.width - binW, y: y)
        binBack.frame = CGRect(x: bounds.width - binW - spacing, y: 0, width: binW + spacing, height: bounds.height)
        CATransaction.commit()
        setOffset(offset)
    }
    private func recalcXs() { xs = []; var x: CGFloat = 0; for w in widths { xs.append(x); x += w + spacing }; contentW = max(0, x - spacing) }
    /// While a cell is held the strip can scroll past its end by the bin's width, so the last cell can reach it.
    private func clamp(_ o: CGFloat) -> CGFloat { max(0, min(max(0, contentW - bounds.width + (lifted != nil ? binW + spacing : 0)), o)) }
    private func setOffset(_ o: CGFloat) {
        offset = clamp(o)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        content.frame = CGRect(x: -offset + pull, y: 0, width: max(contentW, bounds.width), height: bounds.height)
        // the held cell is lifted out of the scrolling row onto the strip itself, above the bin
        if let l = lifted { pills[l].position = CGPoint(x: fingerX - grabDX - 3, y: (bounds.height - pillH) / 2 - 1) }
        draw()
        CATransaction.commit()
    }
    override func place() { place(animated: false) }

    private func index(at x: CGFloat) -> Int? {
        let cx = x - pull + offset
        return xs.indices.first { cx >= xs[$0] && cx <= xs[$0] + widths[$0] }
    }
    private func styleBin() {
        CATransaction.begin(); CATransaction.setAnimationDuration(0.12)
        binLayer.contents = renderLabel(nil, symbol: "trash", width: binW, fill: overBin ? Tokens.danger : NSColor.white.withAlphaComponent(0.14))
        binLayer.opacity = lifted != nil ? 1 : 0
        binBack.opacity = binLayer.opacity
        CATransaction.commit()
    }
    private func styleLifted() {
        guard let l = lifted else { styleBin(); return }
        CATransaction.begin(); CATransaction.setAnimationDuration(0.12)
        pills[l].backgroundColor = (overBin ? Tokens.danger.withAlphaComponent(0.55) : NSColor.white.withAlphaComponent(0.2)).cgColor
        pills[l].opacity = overBin ? 0.85 : 1
        CATransaction.commit()
        styleBin()
    }

    private func event(_ action: String, _ extra: JSON = [:]) {
        var m: JSON = ["type": "strip", "item": id, "action": action]
        for (k, v) in extra { m[k] = v }
        emit(m)
    }
    /// Keeps the plugin from folding the strip away while the finger is on it (at most twice a second).
    private func interact() {
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastInteract > 0.5 { lastInteract = now; event("interact") }
    }

    // MARK: touches (also driven by the debug hooks through began/moved/ended)

    override func touchesBegan(with event: NSEvent) {
        guard let t = event.touches(matching: .began, in: self).first else { return }
        began(t.location(in: self).x)
    }
    override func touchesMoved(with event: NSEvent) {
        guard let t = event.touches(matching: .moved, in: self).first else { return }
        moved(t.location(in: self).x)
    }
    override func touchesEnded(with event: NSEvent) { ended(cancelled: false) }
    override func touchesCancelled(with event: NSEvent) { ended(cancelled: true) }

    func began(_ x: CGFloat) {
        stopTick()
        tracking = true
        startX = x; fingerX = x
        startOffset = offset; startTime = Date(); moved = false
        pullStart = pull; pulling = false
        lastSample = (x, ProcessInfo.processInfo.systemUptime); velocity = 0
        interact()
        holdTimer?.invalidate()
        guard editable else { return }
        let h = Timer(timeInterval: 0.45, repeats: false) { [weak self] _ in self?.pickUp() }
        RunLoop.main.add(h, forMode: .common)
        holdTimer = h
    }

    private func pickUp() {
        guard tracking, !moved, startX >= pull, let i = index(at: startX) else { return }
        lifted = i; liftOrigin = i
        grabDX = startX - pull - (xs[i] - offset)
        if pull > 0 { setPull(0, animated: true) }
        let p = pills[i]
        CATransaction.begin(); CATransaction.setDisableActions(true)
        p.removeFromSuperlayer(); layer?.addSublayer(p)
        p.position = CGPoint(x: xs[i] - offset - 3, y: (bounds.height - pillH) / 2 - 1)
        CATransaction.commit()
        p.cornerRadius = 7; p.zPosition = 10
        CATransaction.begin(); CATransaction.setAnimationDuration(0.15)
        p.setAffineTransform(CGAffineTransform(scaleX: 1.04, y: 1.04))
        CATransaction.commit()
        styleLifted()
        startLink(coasting: 0)
    }

    func moved(_ x: CGFloat) {
        guard tracking else { return }
        fingerX = x
        if lifted != nil {
            interact()
            overBin = x >= bounds.width - binW - 4
            reorder()
            setOffset(offset)
            return
        }
        if !moved && abs(x - startX) > 6 {
            moved = true; holdTimer?.invalidate(); interact()
            pulling = editable && !cells.isEmpty && startOffset <= 0.5 && (x > startX || pullStart > 0)
        }
        if moved && pulling { let dx = x - startX; setPull(pullStart + (dx > 0 ? dx * 0.6 : dx), animated: false); return }
        if moved {
            interact()
            setOffset(startOffset - (x - startX))
            let now = ProcessInfo.processInfo.systemUptime, dt = now - lastSample.t
            if dt > 0.008 { velocity = 0.6 * (x - lastSample.x) / CGFloat(dt) + 0.4 * velocity; lastSample = (x, now) }
        }
    }

    func ended(cancelled: Bool) {
        guard tracking else { return }
        tracking = false
        holdTimer?.invalidate()
        stopTick()
        if pulling {
            pulling = false
            setPull(pull > maxPull * 0.55 && !cancelled ? maxPull : 0, animated: true)
            return
        }
        if pull > 0 && !moved && !cancelled && lifted == nil {
            if startX < pull { setPull(0, animated: true); event("clear"); return }    // tapped Clear
            setPull(0, animated: true); return                                         // tapped elsewhere: tuck it away
        }
        if let l = lifted {
            let p = pills[l], cell = cells[l]
            let binIt = overBin && !cancelled
            lifted = nil; overBin = false
            if binIt {
                p.removeFromSuperlayer(); drawn.remove(ObjectIdentifier(p))
                pills.remove(at: l); widths.remove(at: l); cells.remove(at: l)
                event("remove", ["cell": cell.id, "index": liftOrigin])
            } else {
                CATransaction.begin(); CATransaction.setDisableActions(true)
                p.removeFromSuperlayer(); content.addSublayer(p)
                p.position = CGPoint(x: fingerX - grabDX - 3 + offset, y: (bounds.height - pillH) / 2 - 1)
                CATransaction.commit()
                CATransaction.begin(); CATransaction.setAnimationDuration(0.15)
                p.setAffineTransform(.identity); p.backgroundColor = nil; p.opacity = 1; p.zPosition = 0
                CATransaction.commit()
                if cancelled, l != liftOrigin { let c = cells.remove(at: l); cells.insert(c, at: liftOrigin); let q = pills.remove(at: l); pills.insert(q, at: liftOrigin); let w = widths.remove(at: l); widths.insert(w, at: liftOrigin) }
                else if l != liftOrigin { event("move", ["cell": cell.id, "index": liftOrigin, "to": l]) }
            }
            styleBin()
            place(animated: true)
            if let n = pendingCells { pendingCells = nil; if n != cells { cells = n; rebuild() } }
            return
        }
        if !moved && !cancelled && Date().timeIntervalSince(startTime) < 0.45, let i = index(at: startX) {
            event("tap", ["cell": cells[i].id, "index": i]); return
        }
        // the finger rested before lifting: no fling
        if ProcessInfo.processInfo.systemUptime - lastSample.t > 0.08 { velocity = 0 }
        if moved && abs(velocity) > 80 { startLink(coasting: -velocity) }
    }

    /// The held cell swaps with a neighbour once it passes the neighbour's middle; the neighbours glide over.
    private func reorder() {
        guard var l = lifted else { return }
        let left = fingerX - grabDX + offset
        var changed = false
        while l + 1 < cells.count, left + widths[l] > xs[l + 1] + widths[l + 1] / 2 { swap(l, l + 1); l += 1; changed = true; lifted = l; recalcXs() }
        while l > 0, left < xs[l - 1] + widths[l - 1] / 2 { swap(l, l - 1); l -= 1; changed = true; lifted = l; recalcXs() }
        if changed { place(animated: true) }
    }
    private func swap(_ a: Int, _ b: Int) { cells.swapAt(a, b); pills.swapAt(a, b); widths.swapAt(a, b) }

    // one display-synced link drives both the edge scrolling while a cell is held and the coasting after a fling
    private func startLink(coasting v: CGFloat) {
        coastV = v
        if link == nil {
            let l = displayLink(target: self, selector: #selector(frame(_:)))
            l.add(to: .main, forMode: .common)
            link = l
        }
        lastFrame = CACurrentMediaTime()
    }
    private func stopTick() { link?.invalidate(); link = nil; coastV = 0 }

    @objc private func frame(_ l: CADisplayLink) {
        let now = CACurrentMediaTime()
        let dt = CGFloat(min(0.05, max(0.001, now - lastFrame)))
        lastFrame = now
        if lifted != nil {
            var d: CGFloat = 0
            if fingerX > 0 && fingerX < 36 { d = -300 }
            if fingerX > bounds.width - binW - 36 && fingerX < bounds.width - binW - 4 { d = 300 }
            if d != 0 { setOffset(offset + d * dt); reorder() }
            return
        }
        guard coastV != 0 else { stopTick(); return }
        let before = offset
        setOffset(offset + coastV * dt)
        coastV *= pow(0.015, dt)          // friction that doesn't depend on the frame rate (LyricsBar's feel)
        if abs(coastV) < 15 || offset == before { stopTick() }
    }
    override func removeFromSuperview() { stopTick(); holdTimer?.invalidate(); super.removeFromSuperview() }
}
