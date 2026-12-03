// GoobBar: owns the Touch Bar and shows plugins on it. The bar itself, the tray item that brings it back, the
// background, laying the plugins' regions out, toasts, and the menu bar item. See README.md and docs/.
import AppKit
import CoreImage

let barSize = NSSize(width: 1000, height: 30)
let lyricsBarId = "com.crispy.lyricsbar"

// MARK: - Background

/// The wallpaper squashed into the bar's shape and heavily blurred, lifted when dark (LyricsBar's look, its defaults).
func blurredWallpaper() -> NSImage? {
    let screen = NSScreen.screens.first(where: { $0.frame.origin == .zero }) ?? NSScreen.main
    guard let s = screen, let url = NSWorkspace.shared.desktopImageURL(for: s) else { return nil }
    var isDir: ObjCBool = false
    guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue,
          var img = CIImage(contentsOf: url) else { return nil }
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
    let toastView = NSView()
    let toastLabel = NSTextField(labelWithString: "")
    private var toastTimer: Timer?
    private var regions: [RegionView] = []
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
        toastView.wantsLayer = true
                toastView.layer?.cornerRadius = 7
        toastView.alphaValue = 0
        toastLabel.lineBreakMode = .byTruncatingTail
        toastLabel.alignment = .center
        toastView.addSubview(toastLabel)
        addSubview(toastView)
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
        content.addSubview(r)
    }

    /// Shares the width among the plugins (docs/plugin-protocol.md, "How the width is shared").
    func layoutRegions() {
        regions.removeAll { $0.superview == nil }
        let live = PluginHost.shared.sessions.filter { $0.greeted && $0.region != nil }
        // the user's order first, then the order they connected in
        let ordered = live.sorted { a, b in
            let ia = cfg.order.firstIndex(of: a.pluginId) ?? Int.max, ib = cfg.order.firstIndex(of: b.pluginId) ?? Int.max
            return ia != ib ? ia < ib : a.connectedAt < b.connectedAt
        }
        let avail = barSize.width - 2 * Self.edge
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
        var x = Self.edge
        for s in ordered {
            if let w = width[ObjectIdentifier(s)] {
                let f = NSRect(x: x, y: 0, width: CGFloat(w).rounded(), height: barSize.height)
                if s.view.frame != f { s.view.frame = f }
                s.view.isHidden = false
                s.sendSize(width: f.width, shown: true)
                x += f.width + Self.between
            } else {
                s.view.isHidden = true
                s.sendSize(width: 0, shown: false)
            }
        }
    }

    /// The widest region that is shown (toasts take its place for a while).
    var mainRegion: RegionView? {
        PluginHost.shared.sessions.filter { $0.greeted && !$0.view.isHidden && $0.view.superview != nil }
            .max { $0.view.frame.width < $1.view.frame.width }?.view
    }
    private weak var underToast: RegionView?

    func toast(_ text: String, symbol: String?, seconds: Double) {
        let a = NSMutableAttributedString()
        if let symbol, let img = bakedSymbol(symbol, 13) {
            let att = NSTextAttachment(); att.image = img
            att.bounds = NSRect(x: 0, y: -2, width: img.size.width, height: img.size.height)
            a.append(NSAttributedString(attachment: att)); a.append(NSAttributedString(string: "  "))
        }
        a.append(NSAttributedString(string: text.replacingOccurrences(of: "\n", with: " "), attributes: [
            .font: NSFont.systemFont(ofSize: 15, weight: .semibold), .foregroundColor: NSColor.white]))
        let p = NSMutableParagraphStyle(); p.alignment = .center; p.lineBreakMode = .byTruncatingTail
        a.addAttribute(.paragraphStyle, value: p, range: NSRange(location: 0, length: a.length))
        toastLabel.attributedStringValue = a
        // the toast takes the main region's place: that region fades out under it, and back afterwards
        let region = mainRegion
        if let u = underToast, u !== region { u.alphaValue = 1 }
        underToast = region
        let f = region.map { content.convert($0.frame, to: self) } ?? bounds.insetBy(dx: Self.edge, dy: 0)
        toastView.frame = f
        let h = ceil(toastLabel.intrinsicContentSize.height)
        toastLabel.frame = NSRect(x: 8, y: ((f.height - h) / 2).rounded(), width: f.width - 16, height: h)
        NSAnimationContext.runAnimationGroup { c in
            c.duration = 0.2
            toastView.animator().alphaValue = 1
            region?.animator().alphaValue = 0
        }
        toastTimer?.invalidate()
        toastTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            NSAnimationContext.runAnimationGroup { c in
                c.duration = 0.3
                self?.toastView.animator().alphaValue = 0
                self?.underToast?.animator().alphaValue = 1
            }
        }
    }

    /// The system modal window is a few points wider than this view: move the content so its middle is the glass's.
    func centreOnGlass() {
        guard let w = window else { return }
        let c = (w.frame.width / 2 - convert(bounds, to: nil).midX).rounded()
        let f = NSRect(x: c, y: 0, width: bounds.width, height: bounds.height)
        if content.frame != f { content.frame = f }
    }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); centreOnGlass() }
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
    /// Development only (GOOBBAR_PREVIEW=1): the bar in a window on screen instead of on the Touch Bar, to check
    /// drawing without taking the Touch Bar. Touches can't reach it; use the debug hooks.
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
        PluginHost.shared.changed = { [weak self] in self?.updateStatusItem() }
        MediaBridge.shared.changed = { [weak self] in self?.updateStatusItem() }

        if ProcessInfo.processInfo.environment["GOOBBAR_PREVIEW"] == "1" {
            let w = NSWindow(contentRect: NSRect(x: 200, y: 200, width: barSize.width, height: barSize.height),
                             styleMask: [.borderless], backing: .buffered, defer: false)
            w.contentView = view
            w.level = .floating
            w.title = "GoobBar preview"
            previewWindow = w
        }
        DebugHooks.install(view)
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

        NotificationCenter.default.addObserver(forName: ConfigStore.changed, object: nil, queue: .main) { [weak self] _ in
            self?.wallpaperKey = ""; self?.refreshBackground(); self?.updateStatusItem()
        }
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(self, selector: #selector(present), name: NSWorkspace.didActivateApplicationNotification, object: nil)
        nc.addObserver(self, selector: #selector(present), name: NSWorkspace.didWakeNotification, object: nil)
        nc.addObserver(self, selector: #selector(appsChanged), name: NSWorkspace.didLaunchApplicationNotification, object: nil)
        nc.addObserver(self, selector: #selector(appsChanged), name: NSWorkspace.didTerminateApplicationNotification, object: nil)
        nc.addObserver(self, selector: #selector(wallpaperChanged), name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.refreshBackground() }

        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let s = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            s.setEventHandler { NSApp.terminate(nil) }
            s.resume(); signalSources.append(s)
        }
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
        guard presented else { return }
        if let w = previewWindow { w.orderOut(nil); presented = false; sendVisible(false); return }
        TouchBarSystem.minimize(bar)
        TouchBarSystem.setControlStripPresence(trayId.rawValue, true)
        presented = false
        sendVisible(false)
    }

    private func sendVisible(_ v: Bool) {
        for s in PluginHost.shared.sessions where s.greeted { s.conn.send(["type": "visible", "visible": v && !s.view.isHidden]) }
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
    func refreshBackground() {
        if cfg.background != "wallpaper" {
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
        s.button?.image = NSImage(systemSymbolName: "g.circle", accessibilityDescription: "GoobBar")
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

        let plugins = NSMenu()
        let connected = PluginHost.shared.sessions.filter(\.greeted)
        var ids: [String] = []
        for e in Launcher.shared.available() where !ids.contains(e.id) { ids.append(e.id) }
        for s in connected where !ids.contains(s.pluginId) { ids.append(s.pluginId) }
        for id in ids {
            let name = connected.first { $0.pluginId == id }?.name ?? Launcher.shared.available().first { $0.id == id }?.name ?? id
            let i = plugins.addItem(withTitle: name, action: #selector(togglePlugin(_:)), keyEquivalent: "")
            i.target = self; i.representedObject = id
            i.state = cfg.pluginsOff.contains(id) ? .off : .on
        }
        if ids.isEmpty { plugins.addItem(withTitle: "None", action: nil, keyEquivalent: "").isEnabled = false }
        if !PluginHost.shared.refused.isEmpty {
            plugins.addItem(.separator())
            plugins.addItem(withTitle: "Other plugins", action: nil, keyEquivalent: "").isEnabled = false
            for r in PluginHost.shared.refused.values.sorted(by: { $0.identifier < $1.identifier }) {
                let who = r.developer ?? (r.team == nil ? "not signed by a developer" : "team \(r.team!)")
                let i = plugins.addItem(withTitle: "Allow \(r.identifier) (\(who))", action: #selector(approvePlugin(_:)), keyEquivalent: "")
                i.target = self; i.representedObject = r.identifier
                i.isEnabled = r.requirement != nil
            }
        }
        m.addItem(withTitle: "Plugins", action: nil, keyEquivalent: "").submenu = plugins

        let sources = NSMenu()
        let found = MediaBridge.shared.found
        for id in Set(found.keys).union(cfg.sourcesOn.filter { found[$0] != nil }).sorted() {
            let link = MediaBridge.shared.links[id]
            var title = found[id]?.name ?? id
            if let p = MediaBridge.shared.problems[id] { title += " (\(p))" }
            let i = sources.addItem(withTitle: title, action: #selector(toggleSource(_:)), keyEquivalent: "")
            i.target = self; i.representedObject = id
            i.state = cfg.sourcesOn.contains(id) ? .on : .off
            if cfg.sourcesOn.contains(id) && !(link?.welcomed ?? false) { i.state = .mixed }
        }
        if found.isEmpty { sources.addItem(withTitle: "None found", action: nil, keyEquivalent: "").isEnabled = false }
        m.addItem(withTitle: "Music Sources", action: nil, keyEquivalent: "").submenu = sources

        let bgMenu = NSMenu()
        for (key, title) in [("wallpaper", "Blurred Wallpaper"), ("black", "Black")] {
            let i = bgMenu.addItem(withTitle: title, action: #selector(setBackgroundStyle(_:)), keyEquivalent: "")
            i.target = self; i.representedObject = key; i.state = cfg.background == key ? .on : .off
        }
        m.addItem(withTitle: "Background", action: nil, keyEquivalent: "").submenu = bgMenu
        m.addItem(.separator())
        m.addItem(withTitle: "Quit GoobBar", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    @objc func togglePlugin(_ i: NSMenuItem) {
        guard let id = i.representedObject as? String else { return }
        if cfg.pluginsOff.contains(id) {
            ConfigStore.shared.c.pluginsOff.removeAll { $0 == id }
            Launcher.shared.reset(id)
        } else {
            ConfigStore.shared.c.pluginsOff.append(id)
            Launcher.shared.stop(id)
            PluginHost.shared.disconnect(id)
        }
    }
    @objc func approvePlugin(_ i: NSMenuItem) {
        guard let id = i.representedObject as? String, let r = PluginHost.shared.refused[id] else { return }
        PluginHost.shared.approve(r)
    }
    @objc func toggleSource(_ i: NSMenuItem) {
        guard let id = i.representedObject as? String else { return }
        if cfg.sourcesOn.contains(id) { ConfigStore.shared.c.sourcesOn.removeAll { $0 == id } }
        else { ConfigStore.shared.c.sourcesOn.append(id) }
    }
    @objc func setBackgroundStyle(_ i: NSMenuItem) {
        guard let k = i.representedObject as? String else { return }
        ConfigStore.shared.c.background = k
    }
}

let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
