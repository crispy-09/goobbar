// SettingsWindow.swift: GoobBar's settings window. A thin native window holding the shared web UI (GoobKit's
// components, built from Settings/ into one page in the app's Resources), so it looks like every other Goob app's
// settings while GoobBar stays one native process. The page asks for everything through one message handler and
// is sent the whole state whenever something changes; it never reads files itself.
import AppKit
import ServiceManagement
import WebKit

/// The page's web view: nothing can be dropped on it (a dropped file or link would otherwise be opened in it).
final class SettingsWebView: WKWebView {
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { [] }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { [] }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { false }
}

final class SettingsWindow: NSObject, WKScriptMessageHandler, NSWindowDelegate, WKNavigationDelegate, WKUIDelegate {
    static let shared = SettingsWindow()
    private var window: NSWindow?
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

    func state() -> JSON {
        let connected = PluginHost.shared.sessions.filter(\.greeted)
        var ids: [String] = []
        for e in Launcher.shared.available() where !ids.contains(e.id) { ids.append(e.id) }
        for s in connected where !ids.contains(s.pluginId) { ids.append(s.pluginId) }
        for id in cfg.approved.keys.sorted() where !ids.contains(id) { ids.append(id) }
        let plugins: [JSON] = ids.map { id in
            let sess = connected.first { $0.pluginId == id }
            let name = sess?.name ?? Launcher.shared.available().first { $0.id == id }?.name ?? id
            let have = grantsFor(id)
            return ["id": id, "name": name, "status": Launcher.shared.statusText(id), "on": !cfg.pluginsOff.contains(id),
                    "stopped": Launcher.shared.status(id) == .stoppedAfterCrashes, "approved": cfg.approved[id] != nil,
                    "grants": ["toast", "takeover", "ask", "topic:media", "topic:media:command", "surface"].map { ["id": $0, "on": have.contains($0)] },
                    "settings": sess?.settings ?? [], "values": sess?.settingValues ?? [:]]
        }
        let waiting: [JSON] = PluginHost.shared.waiting.map { r in
            ["id": r.identifier, "signer": r.signer, "canAllow": r.requirement != nil,
             "replaces": cfg.approved[r.identifier] != nil && cfg.approved[r.identifier] != r.requirement]
        }
        let denied: [JSON] = cfg.denied.sorted().map { ["id": $0, "canAllow": PluginHost.shared.refused[$0]?.requirement != nil] }
        let found = MediaBridge.shared.found
        let sources: [JSON] = found.keys.sorted().map { id in
            var o: JSON = ["id": id, "name": found[id]?.name ?? id, "on": cfg.sourceOn(id),
                           "connected": MediaBridge.shared.links[id]?.welcomed ?? false]
            if let p = MediaBridge.shared.problems[id] { o["problem"] = p }
            return o
        }
        var bar: JSON = ["shown": app?.presented ?? false, "hidden": cfg.barHidden]
        if let a = app, a.yieldToLyricsBar && a.lyricsBarRunning && !cfg.barHidden { bar["lyricsBar"] = true }
        return ["bar": bar, "background": cfg.background, "menuBarIcon": cfg.showMenuBarIcon, "login": Self.loginStatus, "loginError": loginError ?? NSNull(),
                "plugins": plugins, "waiting": waiting, "denied": denied, "sources": sources,
                "folderProblem": MediaBridge.shared.folderProblem ?? NSNull(), "theme": ThemeWatcher.shared.pageState()]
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
        case "background": if let v = m["value"] as? String, ["wallpaper", "black"].contains(v) { ConfigStore.shared.c.background = v }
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
