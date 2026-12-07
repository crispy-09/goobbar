// SettingsWindow.swift: GoobBar's settings window. A thin native window holding the shared web UI (GoobKit's
// components, built from Settings/ into one page in the app's Resources), so it looks like every other Goob app's
// settings while GoobBar stays one native process. The page asks for everything through one message handler and
// is sent the whole state whenever something changes; it never reads files itself.
import AppKit
import ServiceManagement
import WebKit

/// The page's web view: nothing can be dropped on it but a plugin bundle (`.goobplugin`), which is added as
/// "Add Plugin…" adds one; anything else dropped (a file, a link) is refused rather than opened in the page.
final class SettingsWebView: WKWebView {
    var dropped: ((URL) -> Void)?
    private func bundle(_ s: NSDraggingInfo) -> URL? {
        let urls = s.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard urls.count == 1, let u = urls.first, u.pathExtension == "goobplugin" else { return nil }
        return u
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { bundle(sender) != nil ? .copy : [] }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { bundle(sender) != nil ? .copy : [] }
    override func draggingExited(_ sender: NSDraggingInfo?) {}
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { bundle(sender) != nil }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let u = bundle(sender) else { return false }
        dropped?(u); return true
    }
    override func concludeDragOperation(_ sender: NSDraggingInfo?) {}
}

final class SettingsWindow: NSObject, WKScriptMessageHandler, NSWindowDelegate, WKNavigationDelegate, WKUIDelegate {
    static let shared = SettingsWindow()
    private var window: NSWindow?
    private var pressMonitor: Any?
    private var lastPress: NSEvent?
    private var web: WKWebView?
    private var loaded = false
    /// Why the last Open at Login change failed (shown under the switch), or nil.
    private var loginError: String?
    weak var app: App?

    func show() {
        if window == nil { make() }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        push()
    }
    var isOpen: Bool { window?.isVisible ?? false }

    private func make() {
        let cfgW = WKWebViewConfiguration()
        cfgW.userContentController.add(self, name: "goobbar")
        let w = SettingsWebView(frame: NSRect(x: 0, y: 0, width: 780, height: 540), configuration: cfgW)
        w.unregisterDraggedTypes()
        w.registerForDraggedTypes([.fileURL])
        w.dropped = { [weak self] u in self?.add(u) }
        w.navigationDelegate = self
        w.uiDelegate = self
        w.setValue(false, forKey: "drawsBackground")       // the page paints its own background (no white flash)
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 780, height: 540),
                           styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        win.titlebarAppearsTransparent = true
        win.titleVisibility = .hidden
        win.title = "GoobBar Settings"
        win.minSize = NSSize(width: 640, height: 420)
        win.contentView = w
        win.isReleasedWhenClosed = false
        win.delegate = self
        // The page covers the title bar, so the window is dragged by the page's drag areas: the page says when a
        // press landed on one (`windowDrag`), and the press itself is kept here to start the drag with.
        if pressMonitor == nil {
            pressMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] e in
                if e.window === self?.window { self?.lastPress = e }
                return e
            }
        }
        win.center()
        win.setFrameAutosaveName("GoobBarSettings")
        window = win; web = w
        if let page = Self.page {
            w.loadFileURL(page, allowingReadAccessTo: page)
        }
    }
    /// The one page this window may show: the bundled settings page.
    static let page = Bundle.main.url(forResource: "settings", withExtension: "html")?.standardizedFileURL
    static func isPage(_ u: URL?) -> Bool {
        guard let u = u?.standardizedFileURL, let p = page, u.isFileURL else { return false }
        return u.path == p.path
    }

    // MARK: navigation: the bundled page only

    func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let ok = a.targetFrame?.isMainFrame == true && Self.isPage(a.request.url)
        if !ok { refusedNavigations += 1 }
        decisionHandler(ok ? .allow : .cancel)
    }
    func webView(_ w: WKWebView, createWebViewWith c: WKWebViewConfiguration, for a: WKNavigationAction, windowFeatures f: WKWindowFeatures) -> WKWebView? {
        refusedNavigations += 1; return nil
    }
    /// Navigations refused (for the dump and the checks).
    private(set) var refusedNavigations = 0
    private(set) var refusedMessages = 0
    func windowWillClose(_ n: Notification) {}

    #if GOOB_DEBUG_HOOKS
    var debugCounts: String { "refusedNavigations=\(refusedNavigations) refusedMessages=\(refusedMessages) url=\(web?.url?.lastPathComponent ?? "-")" }
    func run(_ js: String, _ done: @escaping (String) -> Void) {
        guard let web else { done("not open"); return }
        web.evaluateJavaScript(js) { r, e in done(e.map { "error: \($0)" } ?? "\(r ?? "ok")") }
    }
    #endif

    // MARK: state → page

    /// Sends the page everything it shows. Called on every change while the window is open (cheap: a few KB).
    func push() {
        guard let web, loaded, isOpen else { return }
        guard let d = try? JSONSerialization.data(withJSONObject: state()), let s = String(data: d, encoding: .utf8) else { return }
        web.evaluateJavaScript("window.goobbarUpdate && window.goobbarUpdate(\(s))")
    }

    static var loginStatus: String {
        switch SMAppService.mainApp.status {
        case .enabled: return "on"
        case .requiresApproval: return "approval"
        case .notFound: return "notFound"
        default: return "off"
        }
    }

    /// Who signed an installed plugin's bundle, read once per bundle and change.
    private var signerCache: [String: (Date, String)] = [:]
    private func signerOf(_ u: URL) -> String? {
        let mod = (try? u.appendingPathComponent("Contents/MacOS").resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
        if let c = signerCache[u.path], c.0 == mod { return c.1 }
        guard let d = Trust.describe(at: u) else { return nil }
        let text = RefusedPlugin(identifier: d.identifier ?? "", team: d.team, developer: d.developer, requirement: nil, at: Date()).signer
        signerCache[u.path] = (mod, text)
        return text
    }

    /// Every plugin GoobBar knows of, in one list: built in, installed, connected by itself, waiting, denied.
    private func pluginList() -> [JSON] {
        let connected = PluginHost.shared.sessions.filter(\.greeted)
        let entries = Launcher.shared.available()
        let waiting = PluginHost.shared.waiting
        var ids: [String] = []
        let placed = BarView.placed
        for id in placed where !ids.contains(id) { ids.append(id) }
        for e in entries where e.bundled && !ids.contains(e.id) { ids.append(e.id) }
        let rest = Set(entries.map(\.id) + connected.map(\.pluginId) + cfg.approved.keys + waiting.map(\.identifier) + cfg.denied).subtracting(ids)
        // a third-party plugin is always titled by its signing identifier, with who signed it beside it, never by its
        // own name for itself (it could call itself anything, "GoobLink" included); once allowed, that name is sent as
        // `ownName` and shown only beside the identifier and signer
        func ownName(_ id: String) -> String? {
            connected.first { $0.pluginId == id }?.name ?? entries.first { $0.id == id }?.name
        }
        func nameOf(_ id: String) -> String { isFirstParty(id) ? ownName(id) ?? id : id }
        ids += rest.sorted { nameOf($0).localizedCaseInsensitiveCompare(nameOf($1)) == .orderedAscending }
        return ids.map { id in
            let sess = connected.first { $0.pluginId == id }
            let entry = entries.first { $0.id == id }
            let waitingRec = waiting.first { $0.identifier == id }
            let first = isFirstParty(id)
            let denied = cfg.denied.contains(id) && cfg.approved[id] == nil
            let state: String
            if waitingRec != nil && !denied { state = "waiting" }
            else if denied { state = "denied" }
            else if cfg.pluginsOff.contains(id) { state = "off" }
            else if Launcher.shared.status(id) == .stoppedAfterCrashes { state = "stopped" }
            else if sess != nil { state = "running" }
            else { state = "other" }
            let status: String = switch state {
                case "waiting": "Waiting to be allowed"
                case "denied": "Denied"
                default: Launcher.shared.statusText(id)
            }
            var signer: String
            if first { signer = entry?.bundled == true ? "Goob, built in" : "Goob" }
            else if let r = waitingRec ?? PluginHost.shared.refused[id] { signer = r.signer }
            else if let sig = sess?.signature { signer = RefusedPlugin(identifier: id, team: sig.team, developer: sig.developer, requirement: nil, at: Date()).signer }
            else if let e = entry, let t = signerOf(e.bundle) { signer = t }
            else { signer = "Unknown developer" }
            let have = grantsFor(id)
            let declared = sess?.settings ?? PluginHost.shared.declaredSettings[id] ?? []
            var o: JSON = ["id": id, "name": nameOf(id), "signer": signer, "state": state, "status": status,
                           "on": !cfg.pluginsOff.contains(id), "firstParty": first, "builtIn": entry?.bundled == true,
                           "removable": entry?.bundled != true && !PluginInstaller.installedCopies(id).isEmpty,
                           "approved": cfg.approved[id] != nil,
                           "canAllow": (waitingRec ?? PluginHost.shared.refused[id])?.requirement != nil,
                           "replaces": waitingRec.map { cfg.approved[id] != nil && cfg.approved[id] != $0.requirement } ?? false,
                           "grants": ["toast", "takeover", "ask", "topic:media", "topic:media:command", "surface"].map { ["id": $0, "on": have.contains($0)] },
                           "settings": declared, "values": PluginSession.values(id, declared)]
            if !first, cfg.approved[id] != nil, let n = ownName(id), n != id { o["ownName"] = n }
            if let i = placed.firstIndex(of: id), placed.count > 1 { o["place"] = ["index": i, "count": placed.count] }
            return o
        }
    }

    func state() -> JSON {
        let found = MediaBridge.shared.found
        let sources: [JSON] = found.keys.sorted().map { id in
            var o: JSON = ["id": id, "name": found[id]?.name ?? id, "on": cfg.sourceOn(id),
                           "connected": MediaBridge.shared.links[id]?.welcomed ?? false]
            if let p = MediaBridge.shared.problems[id] { o["problem"] = p }
            return o
        }
        var bar: JSON = ["shown": app?.presented ?? false, "hidden": cfg.barHidden]
        if let a = app, a.yieldToLyricsBar && a.lyricsBarRunning && !cfg.barHidden { bar["lyricsBar"] = true }
        let strip: [JSON] = SystemStrip.order.reversed().map { id in
            ["id": id, "title": SystemStrip.titles[id] ?? id, "place": SystemStrip.place(id), "available": id != "keyboard" || KeyboardLight.available]
        }
        return ["bar": bar, "strip": strip, "background": cfg.background, "menuBarIcon": cfg.showMenuBarIcon, "login": Self.loginStatus, "loginError": loginError ?? NSNull(),
                "plugins": pluginList(), "added": added ?? NSNull(), "sources": sources,
                "folderProblem": MediaBridge.shared.folderProblem ?? NSNull(), "theme": ThemeWatcher.shared.pageState()]
    }

    // MARK: adding a plugin

    /// The outcome of the last "Add Plugin…" (shown on the Plugins page until dismissed or the next add).
    private var added: JSON?

    /// "Add Plugin…": a file chooser for a `.goobplugin`, as a sheet on this window.
    private func choose() {
        guard let window else { return }
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.allowsMultipleSelection = false
        p.treatsFilePackagesAsDirectories = false; p.resolvesAliases = true
        p.prompt = "Add"; p.message = "Choose a GoobBar plugin (a .goobplugin)."
        p.beginSheetModal(for: window) { [weak self] r in
            if r == .OK, let u = p.url { self?.add(u) }
        }
    }

    /// Adds a plugin bundle (chosen or dropped): checked, copied into Plugins/, then the usual trust path. A
    /// third-party plugin waits to be allowed; nothing is approved here.
    func add(_ u: URL) {
        added = ["tone": "info", "text": "Checking \(capped(u.lastPathComponent, 80))…"]
        push()
        PluginInstaller.add(u) { [weak self] r in
            guard let self else { return }
            switch r {
            case .success(let (id, name)):
                // a third-party plugin is named by its checked identifier, never by the name its bundle gives itself
                let first = isFirstParty(id), waits = !first && cfg.approved[id] == nil
                let shown = first ? name : id
                self.added = ["tone": "success", "id": id, "text": waits ? "Added \(shown). It runs once you allow it." : "Added \(shown)."]
            case .failure(let e):
                self.added = ["tone": "error", "text": e.text]
            }
            self.push()
        }
    }

    // MARK: page → host

    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        // only the bundled page itself, in the main frame, may ask for anything
        guard message.frameInfo.isMainFrame, Self.isPage(message.frameInfo.request.url), Self.isPage(web?.url),
              message.webView === web else { refusedMessages += 1; return }
        guard let m = message.body as? [String: Any], let type = m["type"] as? String else { return }
        let id = m["id"] as? String ?? ""
        switch type {
        case "ready": loaded = true
        case "windowDrag":
            // only while the button is still down, and only with a press made in this window a moment ago
            if let e = lastPress, NSEvent.pressedMouseButtons & 1 == 1, ProcessInfo.processInfo.systemUptime - e.timestamp < 1 {
                window?.performDrag(with: e)
            }
        case "windowZoom": window?.zoom(nil)
        case "background": if let v = m["value"] as? String, ["wallpaper", "black", "artwork"].contains(v) { ConfigStore.shared.c.background = v }
        case "stripButton":
            if let b = m["id"] as? String, SystemStrip.order.contains(b), let v = m["value"] as? String, ["bar", "more", "off"].contains(v) { ConfigStore.shared.c.strip[b] = v }
        case "menuBarIcon": if let v = m["value"] as? Bool { ConfigStore.shared.c.showMenuBarIcon = v }
        case "barShown":
            if let v = m["value"] as? Bool { if v { app?.takeFromLyricsBar() } else { app?.setBarHidden(true) } }
        case "login":
            if let v = m["value"] as? Bool {
                do { if v { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }; loginError = nil }
                catch { NSLog("GoobBar: open at login: %@", "\(error)"); loginError = error.localizedDescription }
            }
        case "openLoginItems": SMAppService.openSystemSettingsLoginItems()
        case "pluginOn": if let v = m["value"] as? Bool { app?.setPluginOn(id, v) }
        case "grant": if let g = m["grant"] as? String, let v = m["value"] as? Bool { PluginHost.shared.setGrant(id, g, v) }
        case "approve": PluginHost.shared.approve(id)
        case "deny": PluginHost.shared.deny(id)
        case "forget": ConfigStore.shared.c.denied.removeAll { $0 == id }
        case "revoke": PluginHost.shared.revoke(id)
        case "startAgain": Launcher.shared.startAgain(id)
        case "addPlugin": choose()
        case "removePlugin": PluginInstaller.remove(id)
        case "move": if let by = m["by"] as? Int, by == -1 || by == 1 { PluginHost.shared.bar?.move(id, by: by) }
        case "dismissAdded": added = nil
        case "setting":
            guard let key = m["key"] as? String else { return }
            var ok = false
            if let b = m["value"] as? Bool, CFGetTypeID(m["value"] as CFTypeRef) == CFBooleanGetTypeID() { ok = setPluginSetting(id, key, .bool(b)) }
            else if let s = m["value"] as? String { ok = setPluginSetting(id, key, .string(s)) }
            if !ok { refusedMessages += 1 }
        case "source": if let v = m["value"] as? Bool { ConfigStore.shared.c.sourceChoices[id] = v }
        default: break
        }
        DispatchQueue.main.async { self.push() }
    }
}
