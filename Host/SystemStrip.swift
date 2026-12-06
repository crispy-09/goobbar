// SystemStrip.swift: the buttons that are always on the bar, at its right end, as on LyricsBar: the system's own
// (display brightness, volume with mute, keyboard brightness, Siri, Screenshot, the regular Touch Bar) and, after
// them, buttons GoobBar's own plugins add (`stripButtons`: the media plugin's Library). Drawn and handled by the
// host. Each of the host's buttons is on the bar, behind ‹ (shown while ‹ is open, which folds again after a few
// seconds) or off (settings, General). Brightness, volume and keyboard brightness: a tap opens a slider in the
// strip's place (✕, an icon that mutes / dims / turns the light off, the slider; it closes by itself), and a
// finger slid across the button changes the level at once, with the figure as a toast. LyricsBar's sizes: buttons
// 52 points wide and 10 apart, ‹ 34, 14-point symbols in one colour, with nothing behind them (a press dims the
// symbol). Opening and closing glide (Motion.swift): buttons that come fade and slide out of ‹, buttons that go
// fade, the rest move to their places, and the plugins' regions give up or take back the width. The strip is drawn
// over the regions, so a first-party plugin's picture behind its row (the visualiser) can reach under it.
// docs/plugin-protocol.md, "The strip".
import AppKit

/// One of the strip's buttons: a symbol; a tap, and (for the levels) a slide across it.
final class StripButton: NSView {
    let id: String
    private let image = NSImageView()
    var onTap: (() -> Void)?
    /// A slide across the button, as a fraction of the full range (about 160 points of travel for all of it).
    var onSlide: ((Float) -> Void)?
    private(set) var symbol = ""
    private var startX: CGFloat = 0, lastX: CGFloat = 0
    private var sliding = false
    /// On its way out (fading): takes no touches.
    var gone = false

    init(id: String, symbol: String, size: CGFloat = 14, weight: NSFont.Weight = .semibold) {
        self.id = id
        super.init(frame: .zero)
        wantsLayer = true
        allowedTouchTypes = [.direct]
        image.imageScaling = .scaleNone
        image.wantsLayer = true
        addSubview(image)
        set(symbol, size: size, weight: weight)
    }
    required init?(coder: NSCoder) { fatalError() }
    func set(_ name: String, size: CGFloat = 14, weight: NSFont.Weight = .semibold) {
        guard name != symbol else { return }
        symbol = name
        image.image = bakedSymbol(name, size, .white, weight: weight) ?? bakedSymbol("questionmark", size)
    }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); image.frame = bounds }
    override func hitTest(_ p: NSPoint) -> NSView? { gone || super.hitTest(p) == nil ? nil : self }

    /// Pressed: the symbol dims at once (nothing is drawn behind it), and comes back over a moment.
    private(set) var pressed = false
    private func lit(_ on: Bool) {
        pressed = on
        if on { image.alphaValue = 0.4 }
        else { NSAnimationContext.runAnimationGroup { c in c.duration = Motion.duration; c.timingFunction = Motion.timing; image.animator().alphaValue = 1 } }
    }
    override func touchesBegan(with event: NSEvent) {
        guard let t = event.touches(matching: .began, in: self).first else { return }
        startX = t.location(in: self).x; lastX = startX; sliding = false
        lit(true)
    }
    override func touchesMoved(with event: NSEvent) {
        guard let t = event.touches(matching: .moved, in: self).first else { return }
        let x = t.location(in: self).x
        if !sliding && abs(x - startX) > 8 && onSlide != nil { sliding = true }
        if sliding { onSlide?(Float((x - lastX) / 160)) }
        lastX = x
    }
    override func touchesEnded(with event: NSEvent) { lit(false); if !sliding { onTap?() } }
    override func touchesCancelled(with event: NSEvent) { lit(false) }
}

/// A slim slider with a pill handle (LyricsBar's), its filled part in the theme's accent.
final class StripSlider: NSView {
    var value = 0.0 { didSet { needsDisplay = true } }
    var onChange: ((Double) -> Void)?
    var accent = NSColor.white { didSet { needsDisplay = true } }
    private var dragging = false { didSet { needsDisplay = true } }
    /// On its way out (fading): takes no touches.
    var gone = false
    override func hitTest(_ p: NSPoint) -> NSView? { gone ? nil : super.hitTest(p) }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        allowedTouchTypes = [.direct]
    }
    required init?(coder: NSCoder) { fatalError() }
    private var knob: NSSize { dragging ? NSSize(width: 26, height: 12) : NSSize(width: 20, height: 9) }

    override func draw(_ dirty: NSRect) {
        let k = knob, inset = k.width / 2
        let w = bounds.width - inset * 2, midY = bounds.midY
        let trackH: CGFloat = dragging ? 5 : 4
        let track = NSRect(x: inset, y: midY - trackH / 2, width: w, height: trackH)
        NSColor.white.withAlphaComponent(0.22).setFill()
        NSBezierPath(roundedRect: track, xRadius: trackH / 2, yRadius: trackH / 2).fill()
        let x = inset + w * CGFloat(max(0, min(1, value)))
        accent.setFill()
        NSBezierPath(roundedRect: NSRect(x: inset, y: track.minY, width: x - inset, height: trackH), xRadius: trackH / 2, yRadius: trackH / 2).fill()
        let knobRect = NSRect(x: x - k.width / 2, y: midY - k.height / 2, width: k.width, height: k.height)
        NSGraphicsContext.saveGraphicsState()
        let sh = NSShadow(); sh.shadowColor = NSColor.black.withAlphaComponent(0.35); sh.shadowBlurRadius = 3
        sh.set()
        NSColor.white.setFill()
        NSBezierPath(roundedRect: knobRect, xRadius: k.height / 2, yRadius: k.height / 2).fill()
        NSGraphicsContext.restoreGraphicsState()
    }
    private func track(_ event: NSEvent, _ phase: NSTouch.Phase) {
        guard let t = event.touches(matching: phase, in: self).first else { return }
        let inset = knob.width / 2
        value = Double(max(0, min(1, (t.location(in: self).x - inset) / max(1, bounds.width - inset * 2))))
        onChange?(value)
    }
    override func touchesBegan(with event: NSEvent) { dragging = true; track(event, .began) }
    override func touchesMoved(with event: NSEvent) { track(event, .moved) }
    override func touchesEnded(with event: NSEvent) { dragging = false }
    override func touchesCancelled(with event: NSEvent) { dragging = false }
}

final class SystemStrip: NSView {
    enum Panel: String { case none, brightness, volume, keyboard }
    /// The host's own buttons, left to right (LyricsBar's order, the extras first).
    static let order = ["regular", "siri", "screenshot", "keyboard", "brightness", "volume"]
    static let titles = ["regular": "Regular Touch Bar", "siri": "Siri", "screenshot": "Screenshot",
                         "keyboard": "Keyboard Brightness", "brightness": "Brightness", "volume": "Volume"]
    static let symbols = ["regular": "rectangle.badge.xmark", "siri": "siri", "screenshot": "camera.viewfinder",
                          "keyboard": "light.max", "brightness": "sun.max.fill", "volume": "speaker.wave.2.fill"]
    /// Where a button is unless the user said otherwise: brightness and volume on the bar, the rest off.
    static func place(_ id: String) -> String {
        if id == "keyboard" && !KeyboardLight.available { return "off" }
        if let p = cfg.strip[id], ["bar", "more", "off"].contains(p) { return p }
        return id == "brightness" || id == "volume" ? "bar" : "off"
    }
    static let buttonWidth: CGFloat = 52, moreWidth: CGFloat = 34, gap: CGFloat = 10, inset: CGFloat = 4
    /// How long the slider, and ‹ once opened, stay without a touch.
    static let autoHide = 5.0

    private(set) var expanded = false
    private(set) var panel = Panel.none
    private var own: [String: StripButton] = [:]
    private let more = StripButton(id: "more", symbol: "chevron.left", size: 13, weight: .bold)
    private var plugins: [String: StripButton] = [:]          // "<plugin id>/<button id>"
    private let close = StripButton(id: "close", symbol: "xmark", size: 11, weight: .bold)
    private let icon = StripButton(id: "icon", symbol: "sun.min.fill")
    private let slider = StripSlider(frame: .zero)
    private var shown: [NSView] = []
    private var timer: Timer?
    /// The width the strip needs now (0: nothing to show).
    private(set) var wanted: CGFloat = 0
    weak var bar: BarView?
    /// Something has the whole bar (a takeover, a notification's toast): the strip is fading out or hidden, and
    /// takes no touches from the moment it was covered.
    var covered = false
    override func hitTest(_ p: NSPoint) -> NSView? { covered ? nil : super.hitTest(p) }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        for id in Self.order {
            let b = StripButton(id: id, symbol: Self.symbols[id] ?? "questionmark", size: id == "siri" ? 15 : 14)
            b.onTap = { [weak self] in self?.tapped(id) }
            if let p = Panel(rawValue: id) { b.onSlide = { [weak self] d in self?.slid(p, d) } }
            own[id] = b
        }
        more.onTap = { [weak self] in self?.setExpanded(!(self?.expanded ?? true)) }
        close.onTap = { [weak self] in self?.closePanel() }
        icon.onTap = { [weak self] in self?.iconTapped() }
        slider.onChange = { [weak self] v in self?.sliderMoved(Float(v)) }
    }
    required init?(coder: NSCoder) { fatalError() }

    /// The buttons GoobBar's own plugins added, in the plugins' order on the bar.
    private var pluginButtons: [(session: PluginSession, id: String, symbol: String)] {
        BarView.inOrder(PluginHost.shared.sessions.filter { $0.greeted }).flatMap { s in s.stripButtons.map { (s, $0.id, $0.symbol) } }
    }

    /// Works out what is shown and how wide it is, and places it. Called by the bar's layout (which then gives the
    /// strip its frame); whatever changes the strip asks the bar to lay out again.
    func rebuild() {
        var views: [NSView] = []
        var widths: [CGFloat] = []
        if panel != .none {
            views = [close, icon, slider]; widths = [34, 40, 210]
        } else {
            let places = Self.order.map { ($0, Self.place($0)) }
            let extras = places.contains { $0.1 == "more" }
            if !extras { expanded = false }
            if extras { more.set(expanded ? "chevron.right" : "chevron.left", size: 13, weight: .bold); views.append(more); widths.append(Self.moreWidth) }
            for (id, p) in places where p == "bar" || (p == "more" && expanded) { views.append(own[id]!); widths.append(Self.buttonWidth) }
            own["volume"]?.set(Sys.volumeSymbol)
            var keep = Set<String>()
            for pb in pluginButtons {
                let key = pb.session.pluginId + "/" + pb.id
                keep.insert(key)
                let b = plugins[key] ?? StripButton(id: pb.id, symbol: pb.symbol)
                b.set(pb.symbol)
                b.onTap = { [weak s = pb.session] in s?.stripPressed(pb.id) }
                plugins[key] = b
                views.append(b); widths.append(Self.buttonWidth)
            }
            for k in plugins.keys where !keep.contains(k) { plugins[k]?.removeFromSuperview(); plugins[k] = nil }
        }
        let spacing: CGFloat = panel == .none ? Self.gap : 4
        let start: CGFloat = panel == .none ? Self.inset : 2
        wanted = views.isEmpty ? 0 : start + widths.reduce(0, +) + spacing * CGFloat(views.count - 1) + (panel == .none ? Self.inset : 12)
        // the strip keeps the bar's right end, so a wider strip starts further left. The bar gives it its new frame
        // at once (BarView.layoutRegions; touches go where things are going), and what is in it is moved by the
        // same amount the other way, so nothing jumps: each part then glides from where it was drawn.
        let shift = frame.width > 0 && !isHidden ? (frame.maxX - wanted) - frame.minX : 0
        // what goes fades out where it is (and takes no touches meanwhile); what comes fades in, out of ‹ when ‹
        // opened; what stays moves to its place (gliding while Motion.active: laid out after the user's touch)
        for v in subviews where !views.contains(where: { $0 === v }) {
            if shift != 0 { CATransaction.begin(); CATransaction.setDisableActions(true); v.setFrameOrigin(NSPoint(x: v.frame.minX - shift, y: v.frame.minY)); CATransaction.commit() }
            guard shown.contains(where: { $0 === v }) else { continue }       // already going
            (v as? StripButton)?.gone = true
            (v as? StripSlider)?.gone = true
            Motion.fadeOut(v) { [weak self, weak v] in
                guard let self, let v, !self.shown.contains(where: { $0 === v }) else { return }
                v.removeFromSuperview(); Motion.reset(v)
            }
        }
        var x = start
        let fresh = shown.isEmpty || isHidden
        for (v, w) in zip(views, widths) {
            let f = NSRect(x: x, y: 0, width: w, height: barSize.height)
            let coming = !shown.contains { $0 === v } || (v as? StripButton)?.gone == true || (v as? StripSlider)?.gone == true
            (v as? StripButton)?.gone = false
            (v as? StripSlider)?.gone = false
            if v.superview !== self { addSubview(v) }
            if coming {
                v.frame = f
                // out of ‹ (from its side) when ‹ opened; otherwise just fading in
                if !fresh { Motion.fadeIn(v, from: expanded && panel == .none && v !== more && Self.place((v as? StripButton)?.id ?? "") == "more" ? -24 : 0) }
                else { Motion.reset(v) }
            } else {
                Motion.setFrame(v, f, shift: -shift)
            }
            x += w + spacing
        }
        shown = views
    }
    /// ‹ is open or a slider is up: the strip is wider than usual for a moment.
    var open: Bool { expanded || panel != .none }
    /// The strip changed after a touch (or its timer): the bar is laid out again, gliding.
    private func changed() { Motion.animating { bar?.layoutRegions() } }

    private func arm(_ run: @escaping () -> Void) {
        timer?.invalidate()
        let t = Timer(timeInterval: Self.autoHide, repeats: false) { _ in run() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func setExpanded(_ on: Bool) {
        timer?.invalidate()
        expanded = on
        if on { arm { [weak self] in self?.setExpanded(false) } }
        changed()
    }

    private func tapped(_ id: String) {
        switch id {
        case "brightness", "volume", "keyboard": openPanel(Panel(rawValue: id)!)
        case "siri": setExpanded(false); NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Siri.app"))
        case "screenshot": setExpanded(false); NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Screenshot.app"))
        case "regular": setExpanded(false); (NSApp.delegate as? App)?.setBarHidden(true)
        default: break
        }
    }

    // MARK: the slider

    private func level(_ p: Panel) -> Float {
        switch p {
        case .brightness: return Sys.brightness
        case .volume: return Sys.muted ? 0 : Sys.volume
        case .keyboard: return KeyboardLight.level
        case .none: return 0
        }
    }
    func openPanel(_ p: Panel) {
        expanded = false
        panel = p
        slider.accent = NSColor(hex: ThemeWatcher.shared.current.accent) ?? .white
        refreshPanel()
        arm { [weak self] in self?.closePanel() }
        changed()
    }
    private func refreshPanel() {
        icon.set(panel == .volume ? Sys.volumeSymbol : panel == .keyboard ? "light.min" : "sun.min.fill")
        slider.value = Double(level(panel))
    }
    func closePanel() {
        guard panel != .none else { return }
        timer?.invalidate()
        panel = .none
        changed()
    }
    private func sliderMoved(_ v: Float) {
        arm { [weak self] in self?.closePanel() }
        switch panel {
        case .brightness: Sys.brightness = v
        case .volume: Sys.volume = v; icon.set(Sys.volumeSymbol)
        case .keyboard: KeyboardLight.level = v
        case .none: break
        }
    }
    /// The icon beside the slider: mute and back, the display down to its dimmest that still shows, the light off.
    private func iconTapped() {
        arm { [weak self] in self?.closePanel() }
        switch panel {
        case .volume: Sys.muted.toggle()
        case .brightness: Sys.brightness = Sys.minBrightness
        case .keyboard: KeyboardLight.level = 0
        case .none: break
        }
        refreshPanel()
    }
    /// A finger slid across a level's button: the level follows, and the bar says where it is.
    private func slid(_ p: Panel, _ d: Float) {
        let name: String
        switch p {
        case .volume:
            if Sys.muted && d > 0 { Sys.muted = false }
            Sys.volume = max(0, min(1, Sys.volume + d))
            own["volume"]?.set(Sys.volumeSymbol)
            name = "Volume"
        case .keyboard: KeyboardLight.level = max(0, min(1, KeyboardLight.level + d)); name = "Keyboard"
        case .brightness: Sys.brightness = max(Sys.minBrightness, min(1, Sys.brightness + d)); name = "Brightness"
        case .none: return
        }
        bar?.toast("\(name)  \(Int((level(p) * 100).rounded()))%", symbol: nil, seconds: 1.2)
    }
    /// The volume's symbol follows changes made elsewhere (the keyboard's keys); called when Core Audio says the
    /// volume or mute changed (Sys.audioChanged). Reads only the kept values: no Core Audio call on the main thread.
    func refresh() {
        guard panel == .none, !isHidden, wanted > 0 else { return }
        own["volume"]?.set(Sys.volumeSymbol)
    }

    #if GOOB_DEBUG_HOOKS
    /// For the hooks: what is on the strip, and a touch on one of its parts.
    var debugState: String {
        let ids = shown.map { ($0 as? StripButton)?.id ?? "slider" }
        return "strip=\(ids.joined(separator: ",")) expanded=\(expanded) panel=\(panel.rawValue) width=\(Int(wanted)) hidden=\(isHidden || superview == nil) covered=\(covered) frame=\(frame) slider=\(String(format: "%.2f", slider.value)) volumeSymbol=\(own["volume"]?.symbol ?? "")"
    }
    func debugButton(_ id: String) -> StripButton? { shown.compactMap { $0 as? StripButton }.first { $0.id == id } }
    func debugSlider(_ v: Double) -> Bool {
        guard panel != .none else { return false }
        slider.value = v; sliderMoved(Float(v)); return true
    }
    #endif
}
