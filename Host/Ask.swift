// Ask.swift: `ask`, a line of text from the user for a plugin (a quick reply to a message). The Touch Bar has no
// keyboard, so the host first shows the question on the bar, marked as the host's and naming the plugin from its
// signature; only when the user taps Reply does a small panel open (and take the keyboard) with the prompt and a
// text field. Return sends the text back; Escape, clicking elsewhere, ✕ on the bar or the time running out
// cancels. One question at a time, at most one per plugin every 10 s, and 30 s of quiet after one is turned down;
// the panel is the host's, so a plugin never gets keystrokes it wasn't given (docs/plugin-protocol.md,
// "Asking for text").
import AppKit

/// GoobKit's dark tokens (ui/src/tokens.css) for the panel: it is drawn natively, so the values are copied here.
private enum Dark {
    static let surface = NSColor(srgbRed: 0x26 / 255, green: 0x26 / 255, blue: 0x28 / 255, alpha: 1)
    static let field = NSColor(srgbRed: 0x2c / 255, green: 0x2c / 255, blue: 0x2e / 255, alpha: 1)
    static let separator = NSColor(srgbRed: 0x38 / 255, green: 0x38 / 255, blue: 0x3a / 255, alpha: 1)
    static let text = NSColor(srgbRed: 0xf5 / 255, green: 0xf5 / 255, blue: 0xf7 / 255, alpha: 1)
    static let text2 = NSColor(srgbRed: 0xaa / 255, green: 0xaa / 255, blue: 0xaf / 255, alpha: 1)
}

final class AskPanel: NSObject, NSTextFieldDelegate, NSWindowDelegate {
    static let shared = AskPanel()
    private var panel: NSPanel?
    private let prompt = NSTextField(labelWithString: "")
    /// "<plugin> asks", the name from the plugin's signature, under GoobBar's own mark.
    private let title = NSTextField(labelWithString: "")
    private let field = NSTextField()
    private weak var asker: PluginSession?
    private var request: JSON = [:]
    private var previousApp: NSRunningApplication?
    private var timer: Timer?

    static let minInterval = 10.0, cooldown = 30.0
    private var lastAsked: [String: Date] = [:]
    private var quietUntil: [String: Date] = [:]
    /// The question is on the bar, waiting for the user to tap Reply (the panel isn't open yet).
    private(set) var onBar = false

    func ask(from s: PluginSession, _ m: JSON) {
        let now = Date()
        if let a = asker, a !== s { s.error(m, "busy", "Another question is open"); return }
        if let q = quietUntil[s.pluginId], q > now { s.error(m, "busy", "Turned down a moment ago; ask again later"); return }
        if let l = lastAsked[s.pluginId], now.timeIntervalSince(l) < Self.minInterval { s.error(m, "busy", "At most one question every 10 s"); return }
        if asker != nil { finish(nil, reason: "replaced") }
        lastAsked[s.pluginId] = now
        asker = s; request = m
        if panel == nil { make() }
        let name = s.verifiedName
        title.stringValue = "\(name) asks"
        prompt.stringValue = capped(m.str("prompt") ?? "", 200)
        field.placeholderString = capped(m.str("placeholder") ?? "", 100)
        field.stringValue = capped(m.str("text") ?? "", 1000)
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: m.num("seconds", in: 10...300) ?? 120, repeats: false) { [weak self] _ in
            self?.finish(nil, reason: "timeout")
        }
        // on the bar first; the keyboard is taken only when the user asks for the panel
        onBar = true
        PluginHost.shared.bar?.showAsk("\(name): \(prompt.stringValue)")
    }

    /// The question back on the bar (after the screen was unlocked).
    func reshow() {
        guard let a = asker, onBar else { return }
        PluginHost.shared.bar?.showAsk("\(a.verifiedName): \(prompt.stringValue)")
    }

    /// The user tapped Reply on the bar: the panel opens and takes the keyboard.
    @objc func openPanel() {
        guard asker != nil, let p = panel, let screen = NSScreen.main else { return }
        onBar = false
        PluginHost.shared.bar?.showAsk(nil)
        let w: CGFloat = 520, h: CGFloat = 112
        p.setFrame(NSRect(x: screen.visibleFrame.midX - w / 2, y: screen.visibleFrame.maxY - h - 40, width: w, height: h), display: true)
        previousApp = NSWorkspace.shared.frontmostApplication
        NSApp.activate(ignoringOtherApps: true)
        p.makeKeyAndOrderFront(nil)
        p.makeFirstResponder(field)
    }
    /// ✕ on the bar: turned down without opening the panel.
    @objc func dismiss() { finish(nil, reason: "cancelled") }

    private func make() {
        let p = NSPanel(contentRect: .zero, styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: false)
        p.titlebarAppearsTransparent = true; p.titleVisibility = .hidden
        p.standardWindowButton(.closeButton)?.isHidden = true
        p.standardWindowButton(.miniaturizeButton)?.isHidden = true
        p.standardWindowButton(.zoomButton)?.isHidden = true
        p.level = .floating
        p.isMovableByWindowBackground = true
        p.appearance = NSAppearance(named: .darkAqua)
        p.backgroundColor = Dark.surface
        p.delegate = self
        p.isReleasedWhenClosed = false
        let v = NSView()
        prompt.font = .systemFont(ofSize: 13, weight: .semibold); prompt.textColor = Dark.text
        prompt.lineBreakMode = .byTruncatingTail
        field.font = .systemFont(ofSize: 13); field.textColor = Dark.text
        field.isBordered = false; field.drawsBackground = true; field.backgroundColor = Dark.field
        field.focusRingType = .none
        field.wantsLayer = true; field.layer?.cornerRadius = 6; field.layer?.borderWidth = 1; field.layer?.borderColor = Dark.separator.cgColor
        field.delegate = self
        let hint = NSTextField(labelWithString: "Return to send, Escape to cancel. GoobBar passes on only what you send.")
        hint.font = .systemFont(ofSize: 11); hint.textColor = Dark.text2
        let mark = NSImageView(image: bakedSymbol("menubar.rectangle", 12, Dark.text2) ?? NSImage())
        title.font = .systemFont(ofSize: 11, weight: .medium); title.textColor = Dark.text2
        title.lineBreakMode = .byTruncatingTail
        for x in [mark, title, prompt, field, hint] { x.translatesAutoresizingMaskIntoConstraints = false; v.addSubview(x) }
        NSLayoutConstraint.activate([
            mark.topAnchor.constraint(equalTo: v.topAnchor, constant: 12), mark.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 16),
            title.centerYAnchor.constraint(equalTo: mark.centerYAnchor), title.leadingAnchor.constraint(equalTo: mark.trailingAnchor, constant: 6),
            title.trailingAnchor.constraint(lessThanOrEqualTo: v.trailingAnchor, constant: -16),
            prompt.topAnchor.constraint(equalTo: mark.bottomAnchor, constant: 6), prompt.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 16),
            prompt.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -16),
            field.topAnchor.constraint(equalTo: prompt.bottomAnchor, constant: 8), field.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 16),
            field.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -16), field.heightAnchor.constraint(equalToConstant: 24),
            hint.topAnchor.constraint(equalTo: field.bottomAnchor, constant: 6), hint.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 16),
        ])
        p.contentView = v
        panel = p
    }

    func control(_ c: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(NSResponder.insertNewline(_:)) { finish(field.stringValue, reason: nil); return true }
        if sel == #selector(NSResponder.cancelOperation(_:)) { finish(nil, reason: "cancelled"); return true }
        return false
    }
    func windowDidResignKey(_ n: Notification) { if asker != nil { finish(nil, reason: "cancelled") } }

    /// The plugin went away, or lost the `ask` grant: its question goes too.
    func sessionEnded(_ s: PluginSession) {
        guard asker === s else { return }
        if s.greeted { s.error(request, "cancelled", "No longer allowed to ask") }
        asker = nil; timer?.invalidate(); close()
    }

    /// Sends the answer (or why there is none) to the plugin that asked, and closes the panel.
    private func finish(_ text: String?, reason: String?) {
        let s = asker, m = request
        asker = nil
        timer?.invalidate(); timer = nil
        if text == nil, reason != "replaced", let id = s?.pluginId { quietUntil[id] = Date() + Self.cooldown }
        close()
        guard let s else { return }
        if let text { s.reply(m, ["type": "answer", "text": capped(text, 1000)]) }
        else { s.error(m, reason == "timeout" ? "timeout" : "cancelled", reason == "replaced" ? "Asked again" : reason == "timeout" ? "No answer in time" : "Cancelled") }
    }
    private func close() {
        PluginHost.shared.bar?.showAsk(nil)
        let wasOpen = panel?.isVisible ?? false
        onBar = false
        panel?.orderOut(nil)
        guard wasOpen else { previousApp = nil; return }
        // back to whatever the user was in, unless GoobBar's own settings window is in front
        if !SettingsWindow.shared.isOpen { previousApp?.activate() }
        previousApp = nil
    }

    var isAsking: Bool { asker != nil }
    var panelOpen: Bool { panel?.isVisible ?? false }
    #if GOOB_DEBUG_HOOKS
    /// For the hooks: type into the open panel and send, or cancel.
    func debugOpen() { openPanel() }
    var debugTitle: String { title.stringValue }
    func debugAnswer(_ text: String?) {
        guard asker != nil else { return }
        if let text { field.stringValue = text; finish(text, reason: nil) } else { finish(nil, reason: "cancelled") }
    }
    #endif
}
