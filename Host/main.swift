// GoobBar: owns the Touch Bar and shows plugins on it. The bar itself, the tray item that brings it back, the
// background, laying the plugins' regions out, toasts, and the menu bar item. See README.md and docs/.
import AppKit
import CoreImage

// First thing, before anything else can run: a SIGHUP's default action ends the process. Development builds
// handle it later (the debug hooks); until then, and always in a release build, it is ignored (docs/seam.md).
signal(SIGHUP, SIG_IGN)

let barSize = NSSize(width: 1000, height: 30)
let lyricsBarId = "com.crispy.lyricsbar"

// MARK: - Background

/// The wallpaper squashed into the bar's shape and heavily blurred, lifted when dark (LyricsBar's look, its defaults).
func blurredWallpaper() -> NSImage? {
    let screen = NSScreen.screens.first(where: { $0.frame.origin == .zero }) ?? NSScreen.main
    guard let s = screen, let url = NSWorkspace.shared.desktopImageURL(for: s) else { return nil }
    var isDir: ObjCBool = false
    guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue,
          let img = CIImage(contentsOf: url) else { return nil }
    return blurredStrip(img)
}

/// A picture (the wallpaper, or a plugin's album cover) as the bar's background, LyricsBar's way.
func blurredStrip(_ source: CIImage) -> NSImage? {
    var img = source
    guard img.extent.width >= 1, img.extent.height >= 1, img.extent.width.isFinite, img.extent.height.isFinite else { return nil }
    let outW = barSize.width * 2, outH = barSize.height * 2
    img = img.transformed(by: .init(scaleX: outW / img.extent.width, y: outH / img.extent.height))
    img = img.clampedToExtent().applyingGaussianBlur(sigma: 18).cropped(to: CGRect(x: 0, y: 0, width: outW, height: outH))
    let ctx = CIContext()
    var px = [UInt8](repeating: 0, count: 4)
    let avg = img.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: img.extent)])
    ctx.render(avg, toBitmap: &px, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
    let lum = max(0.02, (0.2126 * Double(px[0]) + 0.7152 * Double(px[1]) + 0.0722 * Double(px[2])) / 255)
    let ev = max(-1.5, min(2.5, log2(0.28 / lum)))
    img = img.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: ev])
        .applyingFilter("CIColorControls", parameters: ["inputSaturation": 1.35])
    guard let cg = ctx.createCGImage(img, from: CGRect(x: 0, y: 0, width: outW, height: outH)) else { return nil }
    return NSImage(cgImage: cg, size: barSize)
}

// MARK: - The bar

final class BarView: NSView {
    let bg = NSImageView()
    let content = NSView()                  // regions live here, shifted to centre on the glass
    /// A toast is only looked at: a touch on it (or where it was: it stays in place, faded out, after it is over)
    /// goes to the region beneath. Without this the faded toast kept every touch on the region it had covered.
    final class ToastView: NSView {
        override func hitTest(_ p: NSPoint) -> NSView? { nil }
    }
    let toastView = ToastView()
    let toastLabel = NSTextField(labelWithString: "")
    private var toastTimer: Timer?
    private var regions: [RegionView] = []
    /// The host's own mark during a takeover: a close button the plugin can't draw over.
    let takeoverGuard = TakeoverGuard()
    /// The always-there buttons at the right end (SystemStrip.swift).
    let strip = SystemStrip(frame: .zero)
    static let edge: CGFloat = 6, between: CGFloat = 8

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.cornerRadius = 6
        layer?.masksToBounds = true
        bg.imageScaling = .scaleAxesIndependently
        bg.frame = bounds
        bg.wantsLayer = true
        addSubview(bg)
        content.frame = bounds
        addSubview(content)
        strip.bar = self
        content.addSubview(strip)
        toastView.wantsLayer = true
        // nothing of its own behind the text: the bar's background stays as it is, and what the toast covers fades out
        toastView.layer?.backgroundColor = NSColor.clear.cgColor
        toastView.alphaValue = 0
        toastView.isHidden = true
        toastLabel.lineBreakMode = .byTruncatingTail
        toastLabel.alignment = .center
        toastView.addSubview(toastLabel)
        // in the content, over the regions and the strip but under a takeover's guard (✕ and the signed name,
        // added above everything when a takeover starts), which nothing a plugin causes may cover
        content.addSubview(toastView)
    }
    required init?(coder: NSCoder) { fatalError() }

    func setBackground(_ img: NSImage?) {
        let t = CATransition(); t.type = .fade; t.duration = 0.6
        bg.layer?.add(t, forKey: "bg")
        bg.image = img
    }

    func addRegion(_ r: RegionView) {
        guard !regions.contains(where: { $0 === r }) else { return }
        regions.append(r)
        content.addSubview(r, positioned: .below, relativeTo: strip)     // the strip is drawn over the regions
    }

    /// The user's order first, then the order they connected in.
    static func inOrder(_ live: [PluginSession]) -> [PluginSession] {
        live.sorted { a, b in
            let ia = cfg.order.firstIndex(of: a.pluginId) ?? Int.max, ib = cfg.order.firstIndex(of: b.pluginId) ?? Int.max
            return ia != ib ? ia < ib : a.connectedAt < b.connectedAt
        }
    }
    /// The plugins with a place on the bar, left to right.
    static var placed: [String] { inOrder(PluginHost.shared.sessions.filter { $0.greeted && $0.region != nil }).map(\.pluginId) }
    /// Moves a plugin one place left (-1) or right (+1) among those on the bar; the whole order is stored.
    func move(_ id: String, by d: Int) {
        var ids = Self.placed
        guard let i = ids.firstIndex(of: id), ids.indices.contains(i + d) else { return }
        ids.swapAt(i, i + d)
        ConfigStore.shared.c.order = ids + cfg.order.filter { !ids.contains($0) }
        layoutRegions()
    }

    /// Shows or hides a plugin's region. While a change the user caused is laid out (Motion.active) it fades: in
    /// at once taking touches, out no longer taking any.
    private func setShown(_ v: RegionView, _ on: Bool) {
        if on {
            guard v.isHidden || v.fading else { return }
            let fade = Motion.active || v.fading
            v.isHidden = false; v.fading = false
            if fade { Motion.fadeIn(v) } else { Motion.reset(v) }
        } else {
            guard !v.isHidden, !v.fading else { return }
            guard Motion.active, v.superview != nil else { v.isHidden = true; return }
            v.fading = true
            Motion.fadeOut(v) { [weak v] in
                guard let v, v.fading else { return }
                v.fading = false; v.isHidden = true; Motion.reset(v)
            }
        }
    }

    /// Shows or hides the strip. Hidden while something has the whole bar (a takeover, a toast from a plugin
    /// without a region): it takes no touches from that moment, and fades out (Motion.swift) while a change the
    /// user caused is laid out; it comes back the same way.
    private var stripFading = false
    private func setStripShown(_ on: Bool) {
        if on {
            strip.covered = false
            guard strip.isHidden || stripFading else { return }
            let fade = Motion.active || stripFading
            strip.isHidden = false; stripFading = false
            if fade { Motion.fadeIn(strip) } else { Motion.reset(strip) }
        } else {
            strip.covered = true
            guard !strip.isHidden, !stripFading else { return }
            guard Motion.active, strip.superview != nil else { strip.isHidden = true; return }
            stripFading = true
            Motion.fadeOut(strip) { [weak self] in
                guard let self, self.stripFading else { return }
                self.stripFading = false; self.strip.isHidden = true; Motion.reset(self.strip)
            }
        }
    }

    /// Shares the width among the plugins (docs/plugin-protocol.md, "How the width is shared").
    func layoutRegions() {
        regions.removeAll { $0.superview == nil }
        let live = PluginHost.shared.sessions.filter { $0.greeted && ($0.region != nil || $0 === Takeover.shared.holder) }
        let ordered = Self.inOrder(live)
        // the bar as wide as it is drawn (on the Touch Bar the system's window is a few points wider than barSize)
        let barRight = content.bounds.width > 0 ? content.bounds.width : barSize.width
        var avail = barRight - 2 * Self.edge
        // a takeover: its plugin alone, across the whole bar but for the host's close button (and, for a
        // third-party plugin, its name) at the left edge; everyone else is told it isn't shown meanwhile
        if let t = Takeover.shared.holder, t.greeted {
            setStripShown(false)
            let gw = takeoverGuard.show(for: t)
            takeoverGuard.frame = NSRect(x: Self.edge, y: 0, width: gw, height: barSize.height)
            if takeoverGuard.superview == nil {
                content.addSubview(takeoverGuard, positioned: .above, relativeTo: nil)
                if Motion.active { Motion.fadeIn(takeoverGuard) }
            }
            let f = NSRect(x: Self.edge + gw + Self.between, y: 0, width: avail - gw - Self.between, height: barSize.height)
            // (every other plugin, also one without a region whose banner this takeover took the bar from)
            for s in PluginHost.shared.sessions where s.greeted && s !== t { setShown(s.view, false); s.sendSize(width: 0, shown: false) }
            let wasHidden = t.view.isHidden || t.view.fading
            t.view.underlay = (0, 0)
            t.view.narrowed = false
            if wasHidden { t.view.frame = f } else { Motion.setFrame(t.view, f) }
            setShown(t.view, true)
            t.sendSize(width: f.width, shown: true)
            MediaBridge.shared.levelsInterestChanged()
            return
        }
        takeoverGuard.removeFromSuperview()
        // the strip of buttons keeps the right end; the plugins share what is left of it
        strip.rebuild()
        let sw = strip.wanted
        // (under a toast that has the whole bar the strip is hidden, but keeps its width: the regions don't move)
        setStripShown(sw > 0 && !wideToast)
        if sw > 0 {
            let f = NSRect(x: Self.edge + avail - sw, y: 0, width: sw, height: barSize.height)
            // at once: what is in it glides (SystemStrip.rebuild)
            strip.frame = f
            avail -= sw + Self.between
        }
        var shown = ordered
        func room(_ list: [PluginSession]) -> Double { Double(avail - Self.between * CGFloat(max(0, list.count - 1))) }
        // 1. everyone gets min; drop the lowest priority (ties: the one placed last) until it fits
        while !shown.isEmpty, shown.reduce(0, { $0 + $1.region!.min }) > room(shown) {
            let victim = shown.enumerated().min { x, y in
                x.element.region!.priority != y.element.region!.priority ? x.element.region!.priority < y.element.region!.priority : x.offset > y.offset
            }!
            shown.remove(at: victim.offset)
        }
        var width: [ObjectIdentifier: Double] = [:]
        for s in shown { width[ObjectIdentifier(s)] = s.region!.min }
        var left = room(shown) - shown.reduce(0) { $0 + $1.region!.min }
        // 2. towards ideal, highest priority first
        for s in shown.sorted(by: { $0.region!.priority > $1.region!.priority }) where left > 0 {
            let k = ObjectIdentifier(s), add = min(left, s.region!.ideal - width[k]!)
            width[k]! += add; left -= add
        }
        // 3. towards max, shared equally among those that can grow
        var growing = shown.filter { width[ObjectIdentifier($0)]! < $0.region!.max }
        while left > 0.5, !growing.isEmpty {
            let share = left / Double(growing.count)
            for s in growing {
                let k = ObjectIdentifier(s), add = min(share, s.region!.max - width[k]!)
                width[k]! += add; left -= add
            }
            growing = growing.filter { width[ObjectIdentifier($0)]! < $0.region!.max - 0.5 }
        }
        // GoobBar's own plugins may draw a `behind` surface past their region: the first one shown out to the bar's
        // left edge, the last one out to its right edge, under the strip (drawn over it) and the margins. The row,
        // and every touch, stays inside the region. (docs/plugin-protocol.md, "Behind the strip")
        let placedIds = ordered.filter { width[ObjectIdentifier($0)] != nil }
        var x = Self.edge
        for s in ordered {
            if let w = width[ObjectIdentifier(s)] {
                let f = NSRect(x: x, y: 0, width: CGFloat(w).rounded(), height: barSize.height)
                let first = isFirstParty(s.pluginId)
                let ul: CGFloat = first && s === placedIds.first ? f.minX : 0
                let ur: CGFloat = first && s === placedIds.last ? max(0, barRight - f.maxX) : 0
                let wasHidden = s.view.isHidden || s.view.fading
                s.view.underlay = (ul, ur)
                s.view.narrowed = strip.open
                if wasHidden { s.view.frame = f } else { Motion.setFrame(s.view, f) }
                setShown(s.view, true)
                s.sendSize(width: f.width, shown: true, behind: f.width + ul + ur)
                x += f.width + Self.between
            } else {
                setShown(s.view, false)
                s.sendSize(width: 0, shown: false)
            }
        }
        // a plugin with no region of its own (one that only takes the bar over now and then) is hidden again
        for s in PluginHost.shared.sessions where s.greeted && s.region == nil {
            setShown(s.view, false)
            s.sendSize(width: 0, shown: false)
        }
        MediaBridge.shared.levelsInterestChanged()
    }

    /// The widest region that is shown (toasts take its place for a while).
    var mainRegion: RegionView? {
        PluginHost.shared.sessions.filter { $0.greeted && !$0.view.isHidden && !$0.view.fading && $0.view.superview != nil }
            .max { $0.view.frame.width < $1.view.frame.width }?.view
    }
    private var underToast: [RegionView] = []
    /// A toast from a plugin without a region of its own (a notification's, GoobLink's "Sent") is up: it has the
    /// whole bar, as its banner would, and the strip is hidden meanwhile.
    private(set) var wideToast = false

    /// `wide`: across the whole bar, edge to edge, over the strip (which is hidden for the while) and every region;
    /// otherwise over the main region. During a takeover a toast is never wide: it goes over the holder's region,
    /// beside the host's guard. `from`: a third-party plugin's toast, named by its signature before the text (trustLine:
    /// the signer's mark whole, the identifier shortened, then the text).
    func toast(_ text: String, symbol: String?, seconds: Double, wide: Bool = false, from: TrustName? = nil) {
        let wide = wide && Takeover.shared.holder == nil
        // the toast takes the main region's place (or the whole bar's: every region and the strip): what it
        // covers fades out under it, and back afterwards
        let region = mainRegion
        let under = wide ? PluginHost.shared.sessions.map(\.view).filter { $0.superview != nil && !$0.isHidden } : region.map { [$0] } ?? []
        for u in underToast where !under.contains(where: { $0 === u }) { u.alphaValue = 1 }
        underToast = under
        var whole = NSRect(x: Self.edge, y: 0, width: content.bounds.width - 2 * Self.edge, height: content.bounds.height)
        if takeoverGuard.superview != nil {                     // (no region shown: still beside the guard)
            let gx = takeoverGuard.frame.maxX + Self.between
            whole = NSRect(x: gx, y: 0, width: max(0, whole.maxX - gx), height: whole.height)
        }
        let f = wide ? whole : region.map(\.frame) ?? whole
        if wide != wideToast {
            wideToast = wide
            Motion.animating { layoutRegions() }
        }
        toastView.frame = f
        toastView.isHidden = false
        let a = NSMutableAttributedString()
        var room = f.width - 16
        if let symbol, let img = bakedSymbol(symbol, 13) {
            let att = NSTextAttachment(); att.image = img
            att.bounds = NSRect(x: 0, y: -2, width: img.size.width, height: img.size.height)
            a.append(NSAttributedString(attachment: att)); a.append(NSAttributedString(string: "  "))
            room -= ceil(a.size().width)
        }
        a.append(trustLine(from, rest: text.replacingOccurrences(of: "\n", with: " "), font: .systemFont(ofSize: 15, weight: .semibold),
                           color: .white, width: room, alignment: .center))
        let p = NSMutableParagraphStyle(); p.alignment = .center; p.lineBreakMode = .byTruncatingTail
        a.addAttribute(.paragraphStyle, value: p, range: NSRange(location: 0, length: a.length))
        toastLabel.attributedStringValue = a
        let h = ceil(toastLabel.intrinsicContentSize.height)
        // centred on the bar itself, not on the region it covers (which ends where the strip's buttons begin, so a
        // short toast such as "Volume 40%" sat left of the middle); kept inside the region when it is long
        let tw = min(f.width - 16, ceil(a.size().width) + 4)
        let cx = content.bounds.midX - f.minX
        let tx = max(8, min(f.width - 8 - tw, cx - tw / 2))
        toastLabel.frame = NSRect(x: tx.rounded(), y: ((f.height - h) / 2).rounded(), width: tw, height: h)
        NSAnimationContext.runAnimationGroup { c in
            c.duration = 0.2
            toastView.animator().alphaValue = 1
            for u in under { u.animator().alphaValue = 0 }
        }
        toastTimer?.invalidate()
        toastTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            guard let self else { return }
            if self.wideToast {
                self.wideToast = false
                Motion.animating { self.layoutRegions() }          // the strip comes back
            }
            NSAnimationContext.runAnimationGroup({ c in
                c.duration = 0.3
                self.toastView.animator().alphaValue = 0
                for u in self.underToast { u.animator().alphaValue = 1 }
            }, completionHandler: { [weak self] in
                guard let self, self.toastTimer?.isValid != true else { return }     // not when a newer toast is up
                self.toastView.isHidden = true
            })
        }
    }

    #if GOOB_DEBUG_HOOKS
    /// For the dump: the toast up now (or last), where it is, and whether the takeover guard is drawn over it.
    var debugToast: String {
        let i = content.subviews.firstIndex { $0 === toastView } ?? -1, g = content.subviews.firstIndex { $0 === takeoverGuard }
        return "toast=\"\(toastLabel.stringValue)\" toastShown=\(!toastView.isHidden && toastTimer?.isValid == true) wide=\(wideToast) toastFrame=\(toastView.frame) guardFrame=\(takeoverGuard.superview != nil ? takeoverGuard.frame : .zero) guardAbove=\(g.map { $0 > i } ?? true)"
    }
    #endif

    /// A plugin's question (`ask`), across the whole bar above everything: the host's own view (Ask.swift), with
    /// the question, or the reply being typed.
    let askView = AskBarView(frame: .zero)
    func showAsk(_ on: Bool) {
        guard on else { askView.removeFromSuperview(); return }
        let f = NSRect(x: Self.edge, y: 0, width: bounds.width - 2 * Self.edge, height: bounds.height)
        let g = content.convert(f, to: self)
        if askView.frame != g { askView.frame = g }
        if askView.superview == nil { addSubview(askView, positioned: .above, relativeTo: nil) }
    }
    var askShown: Bool { askView.superview != nil }

    /// The system modal window is a few points wider than this view: move the content so its middle is the glass's.
    func centreOnGlass() {
        guard let w = window else { return }
        let c = (w.frame.width / 2 - convert(bounds, to: nil).midX).rounded()
        let f = NSRect(x: c, y: 0, width: bounds.width, height: bounds.height)
        if content.frame != f { content.frame = f }
    }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); centreOnGlass() }
}

/// Drawn by the host at the left edge while a plugin holds the whole bar: ✕ gives the bar back (and keeps that
/// plugin from taking it again for two minutes); a third-party plugin's name, from its signature, beside it: the
/// signer's mark first and whole, the identifier after it shortened in the middle when long (trustLine).
final class TakeoverGuard: NSView {
    let close = NSButton()
    let label = NSTextField(labelWithString: "")
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        bareButton(close, symbol: "xmark")
        close.target = Takeover.shared
        close.action = #selector(Takeover.closeByUser)
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.textColor = NSColor.white.withAlphaComponent(0.75)
        label.lineBreakMode = .byTruncatingTail
        addSubview(close); addSubview(label)
    }
    required init?(coder: NSCoder) { fatalError() }
    /// The most the name may take; the mark always fits in it whole, and the identifier is shortened to fit.
    static let labelWidth: CGFloat = 280
    /// Sets it up for `s` and returns the width it needs.
    func show(for s: PluginSession) -> CGFloat {
        let third = !isFirstParty(s.pluginId)
        label.attributedStringValue = trustLine(third ? s.trustName : nil, rest: "", font: .systemFont(ofSize: 12, weight: .medium),
                                                color: NSColor.white.withAlphaComponent(0.75), width: Self.labelWidth)
        label.isHidden = !third
        let lw = third ? min(Self.labelWidth, ceil(label.attributedStringValue.size().width) + 2) : 0
        close.frame = NSRect(x: 0, y: 0, width: 32, height: 30)
        label.frame = NSRect(x: 30, y: (30 - 16) / 2, width: lw, height: 16)
        return 32 + (third ? lw + 8 : 0)
    }
}

// MARK: - App

final class App: NSObject, NSApplicationDelegate, NSTouchBarDelegate, NSMenuDelegate {
    let mainId = NSTouchBarItem.Identifier("dev.goob.bar.main")
    let trayId = NSTouchBarItem.Identifier("dev.goob.bar.tray")
    let bar = NSTouchBar()
    let view = BarView(frame: NSRect(origin: .zero, size: barSize))
    var tray: NSCustomTouchBarItem!
    var statusItem: NSStatusItem?
    var signalSources: [DispatchSourceSignal] = []
    var wallpaperKey = ""
    /// LyricsBar is running: GoobBar leaves the Touch Bar to it unless the user takes it from the menu.
    var yieldToLyricsBar = true
    var presented = false
    var trayAdded = false
    /// GOOBBAR_PREVIEW=1 (in every build, a supported way to run without the Touch Bar): the bar in a window on
    /// screen instead of on the Touch Bar, which is never touched. Touches can't reach it; use the debug hooks.
    var previewWindow: NSWindow?

    var lyricsBarRunning: Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: lyricsBarId).isEmpty }
    var mayPresent: Bool { !cfg.barHidden && !(yieldToLyricsBar && lyricsBarRunning) }

    func applicationDidFinishLaunching(_ n: Notification) {
        signal(SIGPIPE, SIG_IGN)
        guard PluginHost.shared.start() else {
            NSLog("GoobBar: another copy is already running")
            exit(0)
        }
        PluginHost.shared.bar = view
        PluginHost.shared.changed = { [weak self] in self?.updateStatusItem(); SettingsWindow.shared.push() }
        MediaBridge.shared.changed = { [weak self] in self?.updateStatusItem(); SettingsWindow.shared.push() }
        Launcher.shared.changed = { [weak self] in self?.updateStatusItem(); SettingsWindow.shared.push() }
        SettingsWindow.shared.app = self
        installMainMenu()

        if ProcessInfo.processInfo.environment["GOOBBAR_PREVIEW"] == "1" {
            let w = NSWindow(contentRect: NSRect(x: 200, y: 200, width: barSize.width, height: barSize.height),
                             styleMask: [.borderless], backing: .buffered, defer: false)
            w.contentView = view
            w.level = .floating
            w.title = "GoobBar preview"
            previewWindow = w
        }
        #if GOOB_DEBUG_HOOKS
        DebugHooks.install(view)
        #endif
        bar.delegate = self
        bar.defaultItemIdentifiers = [mainId]
        tray = NSCustomTouchBarItem(identifier: trayId)
        let b = NSButton(image: bakedSymbol("g.circle.fill", 15) ?? NSImage(), target: self, action: #selector(showOnBar))
        b.isBordered = false
        b.wantsLayer = true
        b.layer?.backgroundColor = NSColor(srgbRed: 69 / 255, green: 69 / 255, blue: 71 / 255, alpha: 1).cgColor
        b.translatesAutoresizingMaskIntoConstraints = false
        b.widthAnchor.constraint(equalToConstant: 54).isActive = true
        b.heightAnchor.constraint(equalToConstant: 30).isActive = true
        tray.view = b
        let missing = TouchBarSystem.missing
        if !missing.isEmpty { NSLog("GoobBar: private Touch Bar calls missing: %@", missing.joined(separator: ", ")) }

        present()
        refreshBackground()
        updateStatusItem()
        MediaBridge.shared.start()
        Launcher.shared.startAll()
        PluginHost.shared.backgroundChanged = { [weak self] v in
            self?.pluginBackground = v.map { (key: $0.0, image: $0.1) }; self?.refreshBackground()
        }
        ThemeWatcher.shared.changed = { t in
            for s in PluginHost.shared.sessions where s.greeted { s.conn.send(t.json) }
            SettingsWindow.shared.push()
        }
        ThemeWatcher.shared.pageChanged = { SettingsWindow.shared.push() }
        ThemeWatcher.shared.start()

        NotificationCenter.default.addObserver(forName: ConfigStore.changed, object: nil, queue: .main) { [weak self] _ in
            self?.wallpaperKey = ""; self?.refreshBackground(); self?.updateStatusItem(); self?.view.layoutRegions(); SettingsWindow.shared.push()
        }
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(self, selector: #selector(present), name: NSWorkspace.didActivateApplicationNotification, object: nil)
        nc.addObserver(self, selector: #selector(present), name: NSWorkspace.didWakeNotification, object: nil)
        nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in MediaBridge.shared.refreshStates("woke from sleep") }
        // the display going dark (display sleep, the lid, the screen saver's lock): plugins are told they aren't
        // seen, so clocks and the visualiser stop; when it comes back, and again when the screen is unlocked
        // (the system's own bar shows over the lock screen), the bar is presented again and the states refreshed
        nc.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.screensSlept()
        }
        nc.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in self?.screensWoke("display woke") }
        // nothing of the plugins' on a locked Mac (a banner, a message): the bar goes when the screen locks
        // and comes back once it is unlocked; the display waking behind the lock screen doesn't bring it back
        DistributedNotificationCenter.default().addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            self?.screenLocked()
        }
        DistributedNotificationCenter.default().addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            self?.screenUnlocked()
        }
        nc.addObserver(self, selector: #selector(appsChanged), name: NSWorkspace.didLaunchApplicationNotification, object: nil)
        nc.addObserver(self, selector: #selector(appsChanged), name: NSWorkspace.didTerminateApplicationNotification, object: nil)
        nc.addObserver(self, selector: #selector(wallpaperChanged), name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.refreshBackground() }
        // the volume's symbol follows changes made elsewhere (the keyboard's keys), told by Core Audio, not polled
        Sys.audioChanged = { [weak self] in self?.view.strip.refresh() }
        Sys.watchAudio()

        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let s = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            s.setEventHandler { NSApp.terminate(nil) }
            s.resume(); signalSources.append(s)
        }
    }

    /// An accessory app has no menu bar of its own, but the settings window still wants the usual keys
    /// (Close, Quit, Copy and Paste in its fields), so a minimal main menu holds them.
    func installMainMenu() {
        let main = NSMenu()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",").target = self
        appMenu.addItem(withTitle: "Quit GoobBar", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        main.addItem(withTitle: "GoobBar", action: nil, keyEquivalent: "").submenu = appMenu
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        main.addItem(withTitle: "Edit", action: nil, keyEquivalent: "").submenu = edit
        let win = NSMenu(title: "Window")
        win.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        main.addItem(withTitle: "Window", action: nil, keyEquivalent: "").submenu = win
        NSApp.mainMenu = main
    }

    func applicationWillTerminate(_ n: Notification) {
        if trayAdded {
            TouchBarSystem.dismiss(bar)
            TouchBarSystem.setControlStripPresence(trayId.rawValue, false)
            TouchBarSystem.removeTrayItem(tray)
        }
        Launcher.shared.stopAll()
        PluginHost.shared.stop()
    }

    func touchBar(_ tb: NSTouchBar, makeItemForIdentifier id: NSTouchBarItem.Identifier) -> NSTouchBarItem? {
        guard id == mainId else { return nil }
        let item = NSCustomTouchBarItem(identifier: id)
        item.view = view
        return item
    }

    /// Shows the bar again (the system can push it aside); does nothing while it is handed back or yielded.
    @objc func present() {
        if Self.isScreenLocked { if presented { lockAway() }; return }
        if let w = previewWindow { presented = true; w.orderFrontRegardless(); sendVisible(true); return }
        guard mayPresent else { return }
        // the tray item goes into the Control Strip only once GoobBar takes the bar (not while it yields to LyricsBar)
        if !trayAdded {
            trayAdded = true
            TouchBarSystem.addTrayItem(tray)
            TouchBarSystem.showCloseBox(false)
        }
        TouchBarSystem.setControlStripPresence(trayId.rawValue, true)
        TouchBarSystem.present(bar, trayId: trayId.rawValue)
        presented = true
        for d in [0.05, 0.4] {
            DispatchQueue.main.asyncAfter(deadline: .now() + d) { [weak self] in
                self?.view.centreOnGlass(); self?.view.layoutRegions()
                for s in PluginHost.shared.sessions { s.view.relayout() }
            }
        }
        sendVisible(true)
    }

    func handBack() {
        Ask.shared.barGone()                  // a reply being typed can't be seen any more: it ends
        guard presented else { return }
        if let w = previewWindow { w.orderOut(nil); presented = false; sendVisible(false); return }
        TouchBarSystem.minimize(bar)
        TouchBarSystem.setControlStripPresence(trayId.rawValue, true)
        presented = false
        sendVisible(false)
    }

    /// The display is asleep (screensDidSleep until screensDidWake).
    var screensAsleep = false
    func screensSlept() { screensAsleep = true; Ask.shared.barGone(); sendVisible(false) }
    func screensWoke(_ why: String) {
        screensAsleep = false
        if (presented || previewWindow != nil) && !Self.isScreenLocked { present() }
        MediaBridge.shared.refreshStates(why)
    }

    /// Whether the session's screen is locked now (the lock screen is up), from the window server.
    static var isScreenLocked: Bool {
        #if GOOB_DEBUG_HOOKS
        if let d = debugLocked { return d }
        #endif
        let d = CGSessionCopyCurrentDictionary() as? [String: Any]
        return (d?["CGSSessionScreenIsLocked"] as? Bool) ?? ((d?["CGSSessionScreenIsLocked"] as? NSNumber)?.boolValue ?? false)
    }
    #if GOOB_DEBUG_HOOKS
    /// The `screens lock|unlock` hook pretends the screen is locked or not (nil: ask the window server).
    static var debugLocked: Bool?
    #endif
    /// The bar was taken down because the screen locked; it comes back on unlock.
    private(set) var lockedAway = false
    private func lockAway() {
        guard presented else { return }
        handBack()
        lockedAway = true
    }
    func screenLocked() { Ask.shared.screenLocked(); lockAway() }
    func screenUnlocked() {
        guard !Self.isScreenLocked else { return }
        if lockedAway { lockedAway = false; present() }
        Ask.shared.screenUnlocked()
        MediaBridge.shared.refreshStates("screen unlocked")
    }

    func sendVisible(_ v: Bool) {
        for s in PluginHost.shared.sessions where s.greeted { s.conn.send(["type": "visible", "visible": v && !screensAsleep && !s.view.isHidden]) }
        MediaBridge.shared.levelsInterestChanged()
    }

    @objc func showOnBar() { yieldToLyricsBar = false; setBarHidden(false) }
    @objc func toggleBarHidden() { setBarHidden(!cfg.barHidden && presented) }
    func setBarHidden(_ hidden: Bool) {
        if cfg.barHidden != hidden { ConfigStore.shared.c.barHidden = hidden }
        if hidden { handBack() } else { present() }
        updateStatusItem()
    }

    @objc func appsChanged() {
        guard previewWindow == nil else { return }
        if yieldToLyricsBar && lyricsBarRunning { handBack() } else { present() }
        updateStatusItem()
    }
    @objc func takeFromLyricsBar() { yieldToLyricsBar = false; setBarHidden(false) }

    // MARK: background

    @objc func wallpaperChanged() { wallpaperKey = ""; refreshBackground() }
    /// The cover a first-party plugin offers as the background (`background`), for "Album Art".
    var pluginBackground: (key: String, image: NSImage)?
    func refreshBackground() {
        if cfg.background == "artwork", let pb = pluginBackground {
            let key = "art|" + pb.key
            guard key != wallpaperKey else { return }
            wallpaperKey = key
            guard let cg = pb.image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
            DispatchQueue.global(qos: .utility).async {
                let img = blurredStrip(CIImage(cgImage: cg))
                DispatchQueue.main.async { if self.wallpaperKey == key { self.view.setBackground(img) } }
            }
            return
        }
        if cfg.background == "black" {
            guard wallpaperKey != "black" else { return }
            wallpaperKey = "black"; view.setBackground(nil); return
        }
        let screen = NSScreen.screens.first(where: { $0.frame.origin == .zero }) ?? NSScreen.main
        guard let s = screen, let u = NSWorkspace.shared.desktopImageURL(for: s) else { return }
        let mtime = (try? FileManager.default.attributesOfItem(atPath: u.path)[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let key = "\(u.path)|\(mtime)"
        guard key != wallpaperKey else { return }
        wallpaperKey = key
        DispatchQueue.global(qos: .utility).async {
            let img = blurredWallpaper()          // nil for a rotating folder: black, not a stale picture
            DispatchQueue.main.async { if self.wallpaperKey == key { self.view.setBackground(img) } }
        }
    }

    // MARK: menu bar

    func updateStatusItem() {
        if !cfg.showMenuBarIcon { if let s = statusItem { NSStatusBar.system.removeStatusItem(s) }; statusItem = nil; return }
        guard statusItem == nil else { return }
        let s = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        // GoobBar's own mark (the bar with a :3, GoobKit's tools/icons/make.py); the symbol if it is missing
        let mark = Bundle.main.url(forResource: "MenuBarIcon", withExtension: "png").flatMap { NSImage(contentsOf: $0) }
        mark?.size = NSSize(width: 18, height: 18)
        mark?.accessibilityDescription = "GoobBar"
        s.button?.image = mark ?? NSImage(systemSymbolName: "g.circle", accessibilityDescription: "GoobBar")
        s.button?.image?.isTemplate = true
        let m = NSMenu(); m.delegate = self
        s.menu = m
        statusItem = s
    }

    func menuNeedsUpdate(_ m: NSMenu) {
        m.removeAllItems()
        if yieldToLyricsBar && lyricsBarRunning && !cfg.barHidden {
            m.addItem(withTitle: "LyricsBar has the Touch Bar", action: nil, keyEquivalent: "").isEnabled = false
            m.addItem(withTitle: "Take the Touch Bar", action: #selector(takeFromLyricsBar), keyEquivalent: "").target = self
        } else {
            m.addItem(withTitle: presented ? "Use the Regular Touch Bar" : "Show GoobBar on the Touch Bar",
                      action: #selector(toggleBarHidden), keyEquivalent: "").target = self
        }
        m.addItem(.separator())
        // everything else is in the settings window (plugins, their settings, sources, background, login)
        let waiting = PluginHost.shared.waiting.count
        if waiting > 0 {
            m.addItem(withTitle: "\(waiting) plugin\(waiting == 1 ? "" : "s") waiting to be allowed", action: nil, keyEquivalent: "").isEnabled = false
        }
        let st = m.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        st.target = self
        m.addItem(.separator())
        m.addItem(withTitle: "Quit GoobBar", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    /// One plugin's submenu: on/off, its status, "Start Again" after repeated crashes, its grants, and for an
    /// approved third-party plugin "Revoke Approval".
    func pluginMenu(_ id: String, status: String) -> NSMenu {
        let sub = NSMenu()
        let on = sub.addItem(withTitle: "On", action: #selector(togglePlugin(_:)), keyEquivalent: "")
        on.target = self; on.representedObject = id; on.state = cfg.pluginsOff.contains(id) ? .off : .on
        sub.addItem(withTitle: status, action: nil, keyEquivalent: "").isEnabled = false
        if Launcher.shared.status(id) == .stoppedAfterCrashes {
            let again = sub.addItem(withTitle: "Start Again", action: #selector(startAgain(_:)), keyEquivalent: "")
            again.target = self; again.representedObject = id
        }
        sub.addItem(.separator())
        sub.addItem(withTitle: "Allowed to", action: nil, keyEquivalent: "").isEnabled = false
        let have = grantsFor(id)
        for (g, title) in [("toast", "Show messages"), ("topic:media", "Read what is playing"),
                           ("topic:media:command", "Control playback"), ("takeover", "Take the whole bar"),
                           ("surface", "Draw its own pictures")] {
            let i = sub.addItem(withTitle: title, action: #selector(toggleGrant(_:)), keyEquivalent: "")
            i.target = self; i.representedObject = [id, g]; i.state = have.contains(g) ? .on : .off
        }
        if cfg.approved[id] != nil {
            sub.addItem(.separator())
            let r = sub.addItem(withTitle: "Revoke Approval", action: #selector(revokePlugin(_:)), keyEquivalent: "")
            r.target = self; r.representedObject = id
        }
        return sub
    }

    /// A plugin's declared settings: switches as ticked items, choices as submenus, in the order declared, with a
    /// heading wherever the plugin starts a new section.
    func settingsMenu(_ sess: PluginSession) -> NSMenu {
        let sub = NSMenu()
        let values = sess.settingValues
        var section: String?
        for st in sess.settings {
            guard let key = st.str("key"), let title = st.str("title") else { continue }
            if let sec = st.str("section"), sec != section {
                if sub.numberOfItems > 0 { sub.addItem(.separator()) }
                sub.addItem(withTitle: sec, action: nil, keyEquivalent: "").isEnabled = false
                section = sec
            }
            if st.str("kind") == "switch" {
                let i = sub.addItem(withTitle: title, action: #selector(toggleSetting(_:)), keyEquivalent: "")
                i.target = self; i.representedObject = [sess.pluginId, key]
                i.state = (values[key] as? Bool ?? false) ? .on : .off
            } else {
                let choices = NSMenu()
                for op in st.objs("options") {
                    guard let v = op.str("value"), let t = op.str("title") else { continue }
                    let i = choices.addItem(withTitle: t, action: #selector(chooseSetting(_:)), keyEquivalent: "")
                    i.target = self; i.representedObject = [sess.pluginId, key, v]
                    i.state = (values[key] as? String) == v ? .on : .off
                }
                let current = st.objs("options").first { $0.str("value") == values[key] as? String }?.str("title") ?? ""
                sub.addItem(withTitle: "\(title): \(current)", action: nil, keyEquivalent: "").submenu = choices
            }
        }
        return sub
    }
    @objc func toggleSetting(_ i: NSMenuItem) {
        guard let p = i.representedObject as? [String], p.count == 2 else { return }
        setPluginSetting(p[0], p[1], .bool(i.state != .on))
    }
    @objc func chooseSetting(_ i: NSMenuItem) {
        guard let p = i.representedObject as? [String], p.count == 3 else { return }
        setPluginSetting(p[0], p[1], .string(p[2]))
    }

    @objc func openSettings() { SettingsWindow.shared.show() }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // opening the app again (Finder, Spotlight) shows the settings: the way back when the menu bar icon is off
        SettingsWindow.shared.show(); return false
    }
    func setPluginOn(_ id: String, _ on: Bool) {
        if on {
            ConfigStore.shared.c.pluginsOff.removeAll { $0 == id }
            Launcher.shared.startAgain(id)
        } else if !cfg.pluginsOff.contains(id) {
            ConfigStore.shared.c.pluginsOff.append(id)
            Launcher.shared.stop(id)
            PluginHost.shared.disconnect(id)
        }
    }
    @objc func togglePlugin(_ i: NSMenuItem) {
        guard let id = i.representedObject as? String else { return }
        if cfg.pluginsOff.contains(id) {
            ConfigStore.shared.c.pluginsOff.removeAll { $0 == id }
            Launcher.shared.startAgain(id)
        } else {
            ConfigStore.shared.c.pluginsOff.append(id)
            Launcher.shared.stop(id)
            PluginHost.shared.disconnect(id)
        }
    }
    @objc func approvePlugin(_ i: NSMenuItem) { if let id = i.representedObject as? String { PluginHost.shared.approve(id) } }
    @objc func denyPlugin(_ i: NSMenuItem) { if let id = i.representedObject as? String { PluginHost.shared.deny(id) } }
    @objc func forgetDenied(_ i: NSMenuItem) { if let id = i.representedObject as? String { ConfigStore.shared.c.denied.removeAll { $0 == id } } }
    @objc func revokePlugin(_ i: NSMenuItem) { if let id = i.representedObject as? String { PluginHost.shared.revoke(id) } }
    @objc func startAgain(_ i: NSMenuItem) { if let id = i.representedObject as? String { Launcher.shared.startAgain(id) } }
    @objc func toggleGrant(_ i: NSMenuItem) {
        guard let p = i.representedObject as? [String], p.count == 2 else { return }
        PluginHost.shared.setGrant(p[0], p[1], i.state != .on)
    }
    @objc func toggleSource(_ i: NSMenuItem) {
        guard let id = i.representedObject as? String else { return }
        ConfigStore.shared.c.sourceChoices[id] = !cfg.sourceOn(id)
    }
    @objc func setBackgroundStyle(_ i: NSMenuItem) {
        guard let k = i.representedObject as? String else { return }
        ConfigStore.shared.c.background = k
    }
}

/// Stores a plugin setting the user changed and tells the plugin (also used by the debug hook `set`).
/// Stores a plugin setting the user changed, only when the connected plugin declared that key and the value fits
/// its kind (a switch takes a bool, a choice one of its options); returns whether it was stored.
@discardableResult
func setPluginSetting(_ id: String, _ key: String, _ value: SettingValue) -> Bool {
    let declared = PluginHost.shared.sessions.first(where: { $0.greeted && $0.pluginId == id })?.settings ?? PluginHost.shared.declaredSettings[id]
    guard let decl = declared?.first(where: { $0.str("key") == key }) else { return false }
    switch (decl.str("kind"), value) {
    case ("switch", .bool): break
    case ("choice", .string(let v)) where decl.objs("options").contains(where: { $0.str("value") == v }): break
    default: return false
    }
    var all = cfg.pluginSettings[id] ?? [:]
    all[key] = value
    ConfigStore.shared.c.pluginSettings[id] = all
    for s in PluginHost.shared.sessions where s.greeted && s.pluginId == id { s.sendSettings() }
    return true
}

let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
