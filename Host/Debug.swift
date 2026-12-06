// Debug.swift: testing without a finger, the way LyricsBar does it. Write a command to
// ~/Library/Application Support/GoobBar/debug.cmd, then `pkill -HUP -x GoobBar`; output goes to debug.out there.
// Nothing here appears in the UI. Compiled only into development builds (build.sh passes GOOB_DEBUG_HOOKS unless
// RELEASE=1); a release build has none of it and ignores SIGHUP.
//
//   tap <plugin> <item>          a tap (or a button press) on an item, as if touched
//   hold <plugin> <item>         a hold
//   drag <plugin> <item> <dx>    a drag by dx points, then release
//   seek <plugin> <item> <f>     a seek bar let go at fraction f
//   dump                         the regions, their frames and items, to debug.out
//   toast <text>                 a toast
//   stamp                        the host's clock in ms, written from the main thread (for measuring how long
//                                the main thread takes to get to it)
//   approve|deny|revoke <id>     what the menu's "Allow", "Deny" and "Revoke Approval" do
//   grant <id> <grant> on|off    what a grant's switch in the menu does
//   startagain <id>              the menu's "Start Again"
//   clockjump                    what a wake or a clock jump does: getState to every source
//   set <plugin> <key> <value>   what a plugin setting's item in the menu does (true/false for a switch)
//   theme                        the suite theme as read, to debug.out
//   settings                     opens the settings window
//   screens sleep|wake|lock|unlock  runs what the display sleeping and waking, or the screen locking and
//                                unlocking, runs (lock: the host then believes the screen is locked until unlock)
//   askopen | askdismiss | asksend   Reply or ✕ on a question shown on the bar; the send button while typing
//   type <text>                  types text into the reply line: key presses sent through the application to the
//                                window that has the keyboard (not the window server: that the hardware keyboard
//                                reaches that window is what `key=true front=true` in the dump says)
//   key return|escape|delete|left|right|selectall|optreturn|cmdq|cmdcomma|cmdw   one such key press
//   askleave                     the user going to another app while a reply is typed (Finder is brought forward)
//   front                        the bundle id of the app in front
//   brightdry on|off             the strip's brightness is kept by the host instead of set on the display (the
//                                dump's brightness= is then that value)
//   bar hide|show                the strip's Regular Touch Bar button (the bar handed back), and Show on the Touch Bar
//   answer [text]                answers the open question with text outright (none: cancels it)
//   takeoverclose                ✕ on the bar during a takeover (as the user would)
//   finger <x> [look]            a finger tap at x points from the bar's left edge, found the way a real touch is
//                                (the bar's hit test, then up to the item that takes touches): taps that item and
//                                answers "<plugin> <item>", or "nothing (<what was hit>)" when no item gets it;
//                                with `look` it only answers
//   strip tap <id>               a tap on one of the strip's buttons as shown now (more, brightness, volume, keyboard,
//                                siri, screenshot, regular, a plugin's button; with the slider open: close, icon)
//   strip slide <id> <d>         a finger slid across a level's button, d as a fraction of the range (0.1, -0.1)
//   strip set <f>                the open slider moved to f (0–1)
//   strip place <id> <place>     what the settings do: bar, more or off
//   askquiet <id> [clear]        a plugin's strikes (questions turned down or timed out) and its wait before it may
//                                ask again, in s; clear ends the wait (not the strikes)
//   takeoverforget | askforget   forgets the pauses plugins must take between takeovers, or between questions
//                                (for the checks)
//   settingsjs <script>          runs a line of script in the settings page, its result to debug.out
//   touch <plugin> <item> <x1> <x2> <holdMs> <moveMs>
//                                a finger on a strip: down at x1, still for holdMs, then to x2 over moveMs, and up
//                                (a tap: x1 x1 0 0; a hold and drag: x1 x2 700 600; a fling: x1 x2 0 80)
//
// <plugin> is a plugin id, or `media` for dev.goob.bar.media.
import AppKit

#if GOOB_DEBUG_HOOKS

enum DebugHooks {
    static let cmd = ConfigStore.dir.appendingPathComponent("debug.cmd").path
    static let out = ConfigStore.dir.appendingPathComponent("debug.out").path
    static var source: DispatchSourceSignal?
    static weak var bar: BarView?

    static func install(_ bar: BarView) {
        self.bar = bar
        signal(SIGHUP, SIG_IGN)
        let s = DispatchSource.makeSignalSource(signal: SIGHUP, queue: .main)
        s.setEventHandler { run() }
        s.resume(); source = s
    }

    static func write(_ s: String) { try? s.write(toFile: out, atomically: true, encoding: .utf8) }

    static func find(_ plugin: String, _ item: String) -> ItemView? {
        let pid = plugin == "media" ? "dev.goob.bar.media" : plugin
        guard let sess = PluginHost.shared.sessions.first(where: { $0.pluginId == pid }) else { return nil }
        func search(_ l: ItemList) -> ItemView? {
            for v in l.views {
                if v.id == item { return v }
                if let g = v as? GroupItem, let f = search(g.children) { return f }
            }
            return nil
        }
        return search(sess.view.list)
    }

    static func run() {
        guard let c = try? String(contentsOfFile: cmd, encoding: .utf8) else { return }
        let w = c.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ", maxSplits: 3).map(String.init)
        guard let verb = w.first else { return }
        switch verb {
        case "tap", "hold", "drag", "seek":
            guard w.count >= 3, let v = find(w[1], w[2]) else { write("no such item"); return }
            switch verb {
            case "tap": if v is ButtonItem { v.tapped() } else { v.send("tap") }
            case "hold": v.send("hold")
            case "drag":
                let dx = CGFloat(Double(w.count > 3 ? w[3] : "0") ?? 0)
                v.send("dragBegan"); v.dragBegan()
                for k in 1...10 { let d = dx * CGFloat(k) / 10
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.03 * Double(k)) { v.send("drag", dx: d); v.dragMoved(d) } }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { v.send("dragEnded", dx: dx); v.dragEnded(dx) }
            default:
                let f = Double(w.count > 3 ? w[3] : "0") ?? 0
                v.emit(["type": "seek", "item": v.id, "fraction": f, "phase": "ended"])
            }
            write("ok")
        case "touch":
            guard w.count >= 4, let v = find(w[1], w[2]) as? StripItem else { write("no such strip"); return }
            let n = w[3].split(separator: " ").compactMap { Double($0) }
            guard n.count == 4 else { write("touch <plugin> <item> <x1> <x2> <holdMs> <moveMs>"); return }
            let (x1, x2, hold, move) = (CGFloat(n[0]), CGFloat(n[1]), n[2] / 1000, n[3] / 1000)
            v.began(x1)
            let steps = max(1, Int(move * 60))
            for k in 1...steps {
                DispatchQueue.main.asyncAfter(deadline: .now() + hold + move * Double(k) / Double(steps)) {
                    v.moved(x1 + (x2 - x1) * CGFloat(k) / CGFloat(steps))
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + hold + move + 0.02) { v.ended(cancelled: false) }
            write("ok")
        case "finger":
            guard w.count >= 2, let x = Double(w[1]), let bar else { write("finger <x>"); return }
            let p = bar.content.convert(NSPoint(x: x, y: Double(barSize.height) / 2), to: bar.superview)
            let hit = bar.hitTest(p)
            var v = hit
            if let b = hit as? StripButton {
                if !(w.count > 2 && w[2] == "look") { b.onTap?() }
                write("strip \(b.id)"); return
            }
            var up = hit
            while let c = up { if let l = c as? ItemView, l.leaving { write("leaving \(l.id)"); return }; up = c.superview }
            while let c = v, !(c is ItemView) { v = c.superview }
            guard let item = v as? ItemView, item.allowedTouchTypes.contains(.direct) else {
                write("nothing (\(hit.map { String(describing: type(of: $0)) } ?? "no view"))"); return
            }
            var r: NSView? = item
            while let c = r, !(c is RegionView) { r = c.superview }
            let owner = PluginHost.shared.sessions.first { $0.view === r }?.pluginId ?? "?"
            if !(w.count > 2 && w[2] == "look") { if item is ButtonItem { item.tapped() } else { item.send("tap") } }
            write("\(owner) \(item.id)")
        case "strip":
            guard let strip = bar?.strip, w.count >= 3 else { write("strip tap|slide|set|place …"); return }
            let rest = w.dropFirst(2).joined(separator: " ").split(separator: " ").map(String.init)
            switch w[1] {
            case "tap": if let b = strip.debugButton(rest[0]) { b.onTap?(); write("ok") } else { write("no such button") }
            case "slide":
                if rest.count > 1, let d = Float(rest[1]), let b = strip.debugButton(rest[0]), let f = b.onSlide { f(d); write("ok") } else { write("no such level") }
            case "set": write(Double(rest[0]).map { strip.debugSlider($0) } == true ? "ok" : "no slider")
            case "place":
                if rest.count > 1, SystemStrip.order.contains(rest[0]), ["bar", "more", "off"].contains(rest[1]) { ConfigStore.shared.c.strip[rest[0]] = rest[1]; write("ok") } else { write("refused") }
            default: write("strip tap|slide|set|place …")
            }
        case "settings": SettingsWindow.shared.show(); write("ok")
        case "addplugin":
            // what "Add Plugin…" and a drop do with the chosen bundle (the file chooser itself needs a pointer)
            guard w.count >= 2 else { write("addplugin <path>"); return }
            PluginInstaller.add(URL(fileURLWithPath: w.dropFirst().joined(separator: " "))) { r in
                switch r { case .success(let (id, _)): write("added \(id)"); case .failure(let e): write("refused: \(e.text)") }
            }
        case "removeplugin":
            guard w.count >= 2 else { write("removeplugin <id>"); return }
            write(PluginInstaller.remove(w[1]) ? "removed" : "refused")
        case "pagetheme": write(String(data: (try? JSONSerialization.data(withJSONObject: ThemeWatcher.shared.pageState(), options: [.sortedKeys])) ?? Data(), encoding: .utf8) ?? "")
        case "screens":
            // what the display sleeping and waking does, without sleeping it (display sleep locks this Mac)
            let app = NSApp.delegate as? App
            switch w.count > 1 ? w[1] : "" {
            case "sleep": app?.screensSlept()
            case "lock": App.debugLocked = true; app?.screenLocked()
            case "unlock": App.debugLocked = false; app?.screenUnlocked(); App.debugLocked = nil
            default: app?.screensWoke("debug")
            }
            write("ok")
        case "askopen": Ask.shared.reply(); write("ok")
        case "askleave":
            // the user going to another app while a reply is typed (as a click on it or ⌘Tab would): Finder comes forward
            let c = NSWorkspace.OpenConfiguration(); c.activates = true
            NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app"), configuration: c) { _, _ in }
            write("ok")
        case "brightdry":
            Sys.debugDry = w.count > 1 && w[1] == "on"; Sys.debugSent = nil; write("ok")
        case "front": write(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "none")
        case "bar":
            // what the strip's Regular Touch Bar button and the menu's Show on the Touch Bar do
            let app = NSApp.delegate as? App
            if w.count > 1, w[1] == "hide" { app?.setBarHidden(true) } else { app?.showOnBar() }
            write("ok")
        case "askdismiss": Ask.shared.dismiss(); write("ok")
        case "asksend": Ask.shared.send(); write("ok")
        case "type":
            let text = c.trimmingCharacters(in: .newlines).dropFirst(5)
            var ok = !text.isEmpty
            for ch in text { ok = Ask.shared.debugKey(String(ch), code: ch == " " ? 49 : 0) && ok }
            write(ok ? "ok" : "not typing")
        case "key":
            let fn: NSEvent.ModifierFlags = [.numericPad, .function]
            let keys: [String: (String, UInt16, NSEvent.ModifierFlags)] = [
                "return": ("\r", 36, []), "escape": ("\u{1b}", 53, []), "delete": ("\u{7f}", 51, []),
                "left": (String(UnicodeScalar(NSLeftArrowFunctionKey)!), 123, fn), "right": (String(UnicodeScalar(NSRightArrowFunctionKey)!), 124, fn),
                "selectall": ("a", 0, .command), "optreturn": ("\r", 36, .option),
                "cmdq": ("q", 12, .command), "cmdcomma": (",", 43, .command), "cmdw": ("w", 13, .command)]
            guard w.count > 1, let k = keys[w[1]] else { write("key return|escape|delete|left|right|selectall|optreturn|cmdq|cmdcomma|cmdw"); return }
            write(Ask.shared.debugKey(k.0, code: k.1, flags: k.2) ? "ok" : "not typing")
        case "takeoverclose": Takeover.shared.closeByUser(); write("ok")
        case "takeoverforget": Takeover.shared.debugForget(); write("ok")
        case "askforget": Ask.shared.debugForget(); write("ok")
        case "askquiet": write(Ask.shared.debugQuiet(w.count > 1 ? w[1] : "dev.goob.probe", clear: w.count > 2 && w[2] == "clear"))
        case "answer": Ask.shared.debugAnswer(w.count > 1 ? w.dropFirst().joined(separator: " ") : nil); write("ok")
        case "settingsjs":
            // runs a line of script in the settings page (to click its controls without a pointer)
            SettingsWindow.shared.run(w.dropFirst().joined(separator: " ")) { r in write(r) }
        case "toast": bar?.toast(w.dropFirst().joined(separator: " "), symbol: nil, seconds: 3); write("ok")
        case "stamp": write(String(format: "%.0f", Date().timeIntervalSince1970 * 1000))
        case "approve", "deny", "revoke", "startagain":
            guard w.count >= 2 else { write("which plugin?"); return }
            let id = w[1] == "media" ? "dev.goob.bar.media" : w[1]
            switch verb {
            case "approve": PluginHost.shared.approve(id)
            case "deny": PluginHost.shared.deny(id)
            case "revoke": PluginHost.shared.revoke(id)
            default: Launcher.shared.startAgain(id)
            }
            write("ok")
        case "grant":
            guard w.count >= 4 else { write("grant <id> <grant> on|off"); return }
            PluginHost.shared.setGrant(w[1], w[2], w[3] == "on"); write("ok")
        case "clockjump": MediaBridge.shared.refreshStates("debug hook"); write("ok")
        case "set":
            guard w.count >= 4 else { write("set <plugin> <key> <value>"); return }
            let id = w[1] == "media" ? "dev.goob.bar.media" : w[1]
            write(setPluginSetting(id, w[2], w[3] == "true" ? .bool(true) : w[3] == "false" ? .bool(false) : .string(w[3])) ? "ok" : "refused")
        case "theme": ThemeWatcher.shared.checkNow(); write("\(ThemeWatcher.shared.current.json)")
        case "dump": write(dump())
        default: write("unknown command")
        }
    }

    static func dump() -> String {
        var s = "presented content=\(bar?.content.frame ?? .zero) window=\(bar?.window?.frame ?? .zero)\n"
        for sess in PluginHost.shared.sessions {
            s += "settings \(sess.settingValues) surfaces=\(sess.surfaces.keys.sorted()) frames=\(sess.framesShown)\n"
            s += "\(sess.pluginId) \(sess.greeted ? "greeted" : "-") grants=\(sess.grants.sorted()) dropped=\(sess.dropped) region=\(sess.region.map { "\($0)" } ?? "none") frame=\(sess.view.frame) hidden=\(sess.view.isHidden) topics=\(sess.topics.sorted()) framesShown=\(sess.framesShown) coalesced=\(sess.framesCoalesced) surfaceCount=\(sess.surfaces.count) fdsRefused=\(sess.conn.fdsRefused) levels=\(sess.showsLevels)\n"
            func items(_ l: ItemList, _ indent: String) {
                for v in l.views {
                    var line = "\(indent)\(v.kind) \(v.id) frame=\(v.frame) hidden=\(v.isHidden)"
                    if let t = v as? TextItem { line += " text=\"\(t.label.stringValue)\" dx=\(t.dragOffset) label=\(t.label.frame) \(t.swipeState)" }
                    if let t = v as? TimeItem { line += " time=\(t.label.stringValue)" }
                    if let p = v as? ProgressItem { line += String(format: " fraction=%.3f", p.fraction) }
                    if let i = v as? ImageItem { line += " image=\(i.image.image != nil)" }
                    if let st = v as? StripItem { line += String(format: " offset=%.0f pull=%.0f coast=%.0f lifted=\(st.lifted.map(String.init) ?? "-") cells=", st.offset, st.pull, st.coastV) + st.cells.map(\.title).joined(separator: "|") }
                    if let b = v as? ButtonItem { line += " symbol=\(b.spec.str("symbol") ?? "-") color=\(b.spec.str("color") ?? "-") title=\(b.spec.str("title") ?? "-") selected=\(b.spec.bool("selected") ?? false)" }
                    s += line + "\n"
                    if let g = v as? GroupItem { items(g.children, indent + "  ") }
                }
            }
            items(sess.view.list, "  ")
        }
        for l in MediaBridge.shared.links.values {
            s += "source \(l.id) welcomed=\(l.welcomed) caps=\(l.capabilities) last=\(l.last.keys.sorted()) subscribed=\(l.subscribed)\n"
        }
        for e in Launcher.shared.available() { s += "launcher \(e.id): \(Launcher.shared.statusText(e.id))\n" }
        s += "problems=\(MediaBridge.shared.problems) refused=\(PluginHost.shared.refused.keys.sorted()) approved=\(cfg.approved.keys.sorted()) denied=\(cfg.denied)\n"
        s += "presented=\((NSApp.delegate as? App)?.presented ?? false) lockedAway=\((NSApp.delegate as? App)?.lockedAway ?? false) background=\(((NSApp.delegate as? App)?.wallpaperKey ?? "").prefix(60))\n"
        s += "login=\(SettingsWindow.loginStatus) settingsOpen=\(SettingsWindow.shared.isOpen) \(SettingsWindow.shared.debugCounts)\n"
        s += "takeover=\(Takeover.shared.holder?.pluginId ?? "none") priority=\(Takeover.shared.priority) guard=\(bar?.takeoverGuard.superview != nil) guardLabel=\(bar?.takeoverGuard.label.stringValue ?? "") \(Ask.shared.debugState)\n"
        s += "\(bar?.strip.debugState ?? "") volume=\(String(format: "%.2f", Sys.volume)) muted=\(Sys.muted) audioOnMain=\(Sys.debugOnMain) brightness=\(String(format: "%.2f", Sys.brightness)) brightnessDisplay=\(CGDisplayIsBuiltin(Sys.display) != 0 ? "builtin" : "other") keyboard=\(KeyboardLight.available ? String(format: "%.2f", KeyboardLight.level) : "none")\n"
        s += "\(bar?.debugToast ?? "")\n"
        s += "folderProblem=\(MediaBridge.shared.folderProblem ?? "none") closedAtAccept=\(PluginHost.shared.closedAtAccept) sessions=\(PluginHost.shared.sessions.count)\n"
        for r in PluginHost.shared.waiting { s += "waiting \(r.signer): \(r.identifier)\(r.installed ? " (installed)" : "")\n" }
        for id in cfg.approved.keys.sorted() { s += "grants \(id)=\(grantsFor(id).sorted())\n" }
        for id in firstPartyPlugins { s += "defaults \(id)=\(defaultGrants(id))\n" }
        return s
    }
}
#endif
