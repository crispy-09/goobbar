// Ask.swift: `ask`, a line of text from the user for a plugin (a quick reply to a message), typed on the Touch Bar
// itself. The host shows the question on the bar, marked as the host's and naming the plugin from its signature;
// once the user has touched the bar for it (Reply on the question, or, for GoobBar's own plugins, the touch on
// the plugin's button that led to the `ask`, named in its `after`), the bar becomes a text line: the prompt, what is typed with a caret,
// a send button and ✕. The keyboard is taken by a window of the host's that shows nothing on screen (`KeyCatcher`:
// one clear point, no shadow), holding an ordinary text view, so the input methods, paste and the editing keys
// all work as in any field; the bar only mirrors that text view. Return (or the send button) sends the text back;
// Escape, ✕, another window taking the keyboard, the screen locking or the time running out cancels. One question
// at a time, at most one per plugin every 10 s, and 30 s of quiet after one is turned down (for a third-party plugin
// doubling with each one turned down or timed out, and its untouched question gone after 20 s); the text view is the
// host's, so a plugin never gets keystrokes it wasn't given (docs/plugin-protocol.md, "Asking for text").
import AppKit

/// The window that has the keyboard while a reply is typed. Nothing of it shows: borderless, clear, one point.
final class KeyCatcher: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    /// While a reply is typed the only key equivalents are the text view's editing ones (⌘A/C/V/X/Z, CatcherText);
    /// every other one with ⌘ or ⌃ is swallowed here, so none reaches GoobBar's main menu (⌘Q would quit it, ⌘,
    /// open the settings, ⌘W close a window) whatever has the focus in the window.
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        if super.performKeyEquivalent(with: e) { return true }
        return !e.modifierFlags.intersection([.command, .control]).isEmpty
    }
}

/// The text view in it: what is typed lives here (and is drawn on the bar, never on screen).
final class CatcherText: NSTextView {
    /// Where an input method puts its candidates: by the catcher window (bottom middle of the screen, just above
    /// the Touch Bar), since the text itself isn't on screen.
    override func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        actualRange?.pointee = range
        return window?.frame ?? .zero
    }
    override func makeTouchBar() -> NSTouchBar? { nil }
    /// The editing keys, here rather than through the main menu so they work whichever app's menu bar is up.
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        let mods = e.modifierFlags.intersection([.command, .shift, .option, .control])
        guard mods == .command || mods == [.command, .shift], let k = e.charactersIgnoringModifiers?.lowercased() else { return super.performKeyEquivalent(with: e) }
        switch (k, mods.contains(.shift)) {
        case ("v", _): pasteAsPlainText(nil)
        case ("c", false): copy(nil)
        case ("x", false): cut(nil)
        case ("a", false): selectAll(nil)
        case ("z", false): undoManager?.undo()
        case ("z", true): undoManager?.redo()
        default: return true            // any other ⌘ key (⌘Q, ⌘W, ⌘,) is swallowed: it would reach GoobBar's menu
        }
        return true
    }
}

/// The typed text as the bar shows it: one line with a caret, scrolled so the caret stays in view; the selection
/// highlighted, an input method's unfinished text underlined, the placeholder while it is empty.
final class TypedLine: NSView {
    private let caret = CALayer()
    private var shown = NSAttributedString()
    private var caretX: CGFloat = 0
    private(set) var scroll: CGFloat = 0
    private var hasCaret = true
    var accent = NSColor.white { didSet { caret.backgroundColor = accent.cgColor } }
    static let font = NSFont.systemFont(ofSize: 15, weight: .medium)

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        caret.backgroundColor = NSColor.white.cgColor
        caret.cornerRadius = 0.75
        layer?.addSublayer(caret)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ p: NSPoint) -> NSView? { nil }

    func set(text: String, selection: NSRange, marked: NSRange, placeholder: String) {
        // a pasted line break is shown as ⏎ (one UTF-16 unit for one, so the ranges still fit)
        let line = text.replacingOccurrences(of: "\r\n", with: " ⏎").replacingOccurrences(of: "\n", with: "⏎").replacingOccurrences(of: "\r", with: "⏎")
        let ns = line as NSString
        let a = NSMutableAttributedString(string: line.isEmpty ? placeholder : line, attributes: [
            .font: Self.font, .foregroundColor: NSColor.white.withAlphaComponent(line.isEmpty ? 0.4 : 1)])
        func fits(_ r: NSRange) -> Bool { r.location != NSNotFound && r.length > 0 && r.location + r.length <= ns.length }
        if !line.isEmpty {
            if fits(marked) { a.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: marked) }
            if fits(selection) { a.addAttribute(.backgroundColor, value: accent.withAlphaComponent(0.45), range: selection) }
        }
        shown = a
        let end = line.isEmpty || selection.location == NSNotFound ? 0 : min(ns.length, selection.location + selection.length)
        caretX = end == 0 ? 0 : ceil(a.attributedSubstring(from: NSRange(location: 0, length: end)).size().width)
        hasCaret = selection.length == 0 || line.isEmpty
        place()
    }

    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); place() }
    private func place() {
        let w = bounds.width, textW = ceil(shown.size().width)
        // the caret stays inside, a little away from the edges while there is more text that way
        let margin = min(24, w / 4)
        if caretX - scroll > w - margin { scroll = caretX - (w - margin) }
        if caretX - scroll < margin { scroll = caretX - margin }
        scroll = max(0, min(scroll, max(0, textW + 2 - w)))
        CATransaction.begin(); CATransaction.setDisableActions(true)
        caret.frame = CGRect(x: max(0, min(w - 1.5, caretX - scroll)), y: ((bounds.height - 18) / 2).rounded(), width: 1.5, height: 18)
        caret.isHidden = !hasCaret
        CATransaction.commit()
        if caret.animation(forKey: "blink") == nil {
            let b = CAKeyframeAnimation(keyPath: "opacity")
            b.values = [1, 1, 0, 0]; b.keyTimes = [0, 0.5, 0.5, 1]; b.duration = 1.1; b.repeatCount = .infinity
            b.calculationMode = .discrete
            caret.add(b, forKey: "blink")
        }
        needsDisplay = true
    }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); caret.removeAnimation(forKey: "blink"); place() }
    override func draw(_ r: NSRect) {
        let h = ceil(shown.size().height)
        shown.draw(at: NSPoint(x: -scroll, y: ((bounds.height - h) / 2).rounded()))
    }
    /// For the debug dump: where the caret is drawn and how far the line is scrolled.
    var state: String { "caretX=\(Int(caretX - scroll)) scroll=\(Int(scroll)) width=\(Int(bounds.width))" }
}

/// The host's own strip across the whole bar for a question: either the question with Reply and ✕, or the line
/// being typed with a send button and ✕.
final class AskBarView: NSView {
    private let mark = NSImageView(image: bakedSymbol("text.bubble", 13) ?? NSImage())
    private let label = NSTextField(labelWithString: "")
    private let reply = NSButton(title: "Reply", target: Ask.shared, action: #selector(Ask.reply))
    private let no = NSButton()
    private let send = NSButton()
    private let field = NSView()
    let line = TypedLine(frame: .zero)
    private(set) var typing = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 0.16, alpha: 1).cgColor
        layer?.cornerRadius = 7
        label.lineBreakMode = .byTruncatingTail
        bareButton(reply, title: "Reply")
        bareButton(no, symbol: "xmark")
        no.target = Ask.shared; no.action = #selector(Ask.dismiss)
        bareButton(send, symbol: "paperplane.fill", size: 15)
        send.target = Ask.shared; send.action = #selector(Ask.send)
        field.wantsLayer = true
        field.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.1).cgColor
        field.layer?.cornerRadius = 6
        field.addSubview(line)
        for x in [mark, label, reply, field, send, no] { addSubview(x) }
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Who asks (from its signature) and what; the label is made from them for the width it has (trustLine: a
    /// third-party plugin's signer mark first and whole, its identifier shortened, the prompt cut at its end).
    private var who: TrustName?, prompt = ""
    /// "<plugin>: <prompt>" with Reply and ✕.
    func showQuestion(_ who: TrustName, _ prompt: String) {
        typing = false
        self.who = who; self.prompt = prompt
        place()
    }
    /// "<plugin> · <prompt>", the line being typed, send and ✕.
    func showTyping(_ who: TrustName, _ prompt: String, accent: NSColor) {
        typing = true
        self.who = who; self.prompt = prompt
        line.accent = accent
        bareButton(send, symbol: "paperplane.fill", size: 15, color: accent)
        place()
    }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); place() }
    private func place() {
        let w = bounds.width
        reply.isHidden = typing; field.isHidden = !typing; send.isHidden = !typing
        mark.frame = NSRect(x: 8, y: 7, width: 18, height: 16)
        no.frame = NSRect(x: w - 34, y: 0, width: 32, height: 30)
        if typing {
            let font = NSFont.systemFont(ofSize: 12, weight: .medium), color = NSColor.white.withAlphaComponent(0.7)
            // the label may take 42 % of the bar, and always room for the signer's mark and a little of the identifier
            let markRoom = who?.mark.map { ceil(($0 + " · ab…yz" as NSString).size(withAttributes: [.font: font]).width) + 8 } ?? 60
            let most = max(markRoom, w * 0.42)
            label.attributedStringValue = trustLine(who, joiner: " · ", rest: prompt, font: font, color: color, width: most - 8)
            let lw = min(ceil(label.attributedStringValue.size().width) + 8, most)
            label.frame = NSRect(x: 32, y: 7, width: lw, height: 16)
            send.frame = NSRect(x: w - 34 - 44, y: 0, width: 44, height: 30)
            field.frame = NSRect(x: 32 + lw + 8, y: 2, width: max(0, w - 34 - 44 - 4 - (32 + lw + 8)), height: 26)
            line.frame = field.bounds.insetBy(dx: 8, dy: 0)
        } else {
            reply.frame = NSRect(x: w - 34 - 86, y: 0, width: 80, height: 30)
            label.attributedStringValue = trustLine(who, rest: prompt, font: .systemFont(ofSize: 14, weight: .semibold), color: .white,
                                                    width: max(0, w - 32 - 128))
            label.frame = NSRect(x: 32, y: 6, width: max(0, w - 32 - 128), height: 18)
        }
    }
    var labelText: String { label.stringValue }
}

final class Ask: NSObject, NSTextViewDelegate, NSWindowDelegate {
    static let shared = Ask()
    enum Phase: String { case idle, onBar, typing }
    private(set) var phase = Phase.idle
    private weak var asker: PluginSession?
    private var request: JSON = [:]
    /// The plugin's name from its signature, and what it asks.
    private var who = TrustName(mark: nil, shortMark: nil, name: ""), prompt = "", placeholder = "", initial = ""
    private var catcher: KeyCatcher?
    private let input = CatcherText(frame: NSRect(x: 0, y: 0, width: 400, height: 24))
    private var previousApp: NSRunningApplication?
    private var timer: Timer?
    /// The catcher was seen to have the keyboard (windowDidBecomeKey); from then on losing it cancels.
    private var keyConfirmed = false
    /// The catcher lost the keyboard to another app or window the user chose: typing ends without bringing the app
    /// that was in front before back.
    private var leftByUser = false
    private var round = 0

    static let minInterval = 10.0, cooldown = 30.0
    /// A third-party plugin's question that nobody touched goes after this long (its `seconds` are for typing).
    static let untouchedWait = 20.0
    /// A third-party plugin whose questions keep being turned down (✕, Escape, going elsewhere) or left to time out
    /// waits longer each time: 30 s, 1, 2, 4, 8, then 16 min; an answer, or 30 min without another, starts it afresh.
    static let maxCooldown = 960.0, strikesForgotten = 1800.0
    private var strikes: [String: (count: Int, at: Date)] = [:]
    /// When the open question's time is up (its `seconds` from when it was asked).
    private var deadline = Date.distantFuture
    /// How long after the user's touch on the item named in its `after` a first-party plugin's `ask` goes straight
    /// to typing.
    static let touchWindow = 1.5
    private var lastAsked: [String: Date] = [:]
    private var quietUntil: [String: Date] = [:]

    private var app: App? { NSApp.delegate as? App }
    /// Nothing is typed into a bar that isn't there (locked, handed back, hidden).
    private var canType: Bool { !App.isScreenLocked && (app?.presented ?? false) }

    func ask(from s: PluginSession, _ m: JSON) {
        let now = Date()
        if let a = asker, a !== s { s.error(m, "busy", "Another question is open"); return }
        if let q = quietUntil[s.pluginId], q > now { s.error(m, "busy", "Turned down a moment ago; ask again later"); return }
        if let l = lastAsked[s.pluginId], now.timeIntervalSince(l) < Self.minInterval { s.error(m, "busy", "At most one question every 10 s"); return }
        if asker != nil { finish(nil, reason: "replaced") }
        lastAsked[s.pluginId] = now
        asker = s; request = m
        who = s.trustName
        prompt = oneLine(capped(m.str("prompt") ?? "", 200))
        placeholder = oneLine(capped(m.str("placeholder") ?? "", 100))
        initial = capped(m.str("text") ?? "", 1000)
        // the question has its `seconds` in all; a third-party one that waits untouched goes sooner, and once
        // Reply is touched the rest of its time is for typing (never past `seconds`: the plugin waits that long)
        deadline = now + (m.num("seconds", in: 10...300) ?? 120)
        arm(isFirstParty(s.pluginId) ? deadline : min(deadline, now + Self.untouchedWait))
        // The keyboard moves only after the user's own touch on the bar. For GoobBar's own plugins the touch on
        // the plugin's Reply button that led here counts: the `ask` names that item in `after`, and the host
        // delivered a tap or press on that very item a moment ago. Anything else (no `after`, a touch on another
        // item, a strip button, anyone else's question) waits on the bar for the host's Reply.
        phase = .onBar
        let after = m.str("after")
        if isFirstParty(s.pluginId), let after, !after.isEmpty, s.lastTouchItem == after,
           now.timeIntervalSince(s.lastTouch) < Self.touchWindow, canType { reply() } else { show() }
    }
    private func arm(_ until: Date) {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: max(0.1, until.timeIntervalSinceNow), repeats: false) { [weak self] _ in
            self?.finish(nil, reason: "timeout")
        }
    }
    private func oneLine(_ s: String) -> String { s.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ") }

    private func show() {
        guard let bar = PluginHost.shared.bar, phase != .idle else { return }
        if phase == .typing {
            bar.askView.showTyping(who, prompt, accent: NSColor(hex: ThemeWatcher.shared.current.accent) ?? .white)
            mirror()
        } else {
            bar.askView.showQuestion(who, prompt)
        }
        bar.showAsk(true)
    }

    /// The screen locked: nothing of a question stays up, and typing ends (cancelled).
    func screenLocked() {
        if phase == .typing { finish(nil, reason: "cancelled") }
        PluginHost.shared.bar?.showAsk(false)
    }
    /// The bar was handed back (LyricsBar started, the regular Touch Bar chosen) or the display went to sleep:
    /// nothing can be seen of the line, so typing ends (cancelled); a question still waiting stays for later.
    func barGone() { if phase == .typing { finish(nil, reason: "ended") } }
    /// A question that was waiting is back on the bar after the screen was unlocked.
    func screenUnlocked() { if phase == .onBar { show() } }

    /// Reply on the bar (or a first-party plugin's own button a moment ago): the bar becomes the text line and the
    /// catcher window takes the keyboard.
    @objc func reply() {
        guard asker != nil, phase == .onBar, canType else { return }
        phase = .typing
        arm(deadline)
        if catcher == nil { makeCatcher() }
        guard let c = catcher else { return }
        input.string = initial
        input.setSelectedRange(NSRange(location: (initial as NSString).length, length: 0))
        input.undoManager?.removeAllActions()
        let front = NSWorkspace.shared.frontmostApplication
        previousApp = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : front
        if let scr = NSScreen.main ?? NSScreen.screens.first {
            c.setFrame(NSRect(x: scr.frame.midX, y: scr.visibleFrame.minY + 8, width: 1, height: 1), display: false)
        }
        keyConfirmed = false
        leftByUser = false
        round += 1
        let r = round
        show()
        takeKeyboard()
        // seen to have the keyboard (windowDidBecomeKey, at the moment it does), or asked for once more; without it
        // nothing could be typed, so it ends. Only a catcher that never had the keyboard asks again: one that had it
        // and lost it was left by the user, and that cancelled already (windowDidResignKey).
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self, self.round == r, self.phase == .typing, !self.keyConfirmed else { return }
            self.takeKeyboard()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                guard let self, self.round == r, self.phase == .typing, !self.keyConfirmed else { return }
                NSLog("GoobBar: the reply line couldn't take the keyboard")
                self.finish(nil, reason: "cancelled")
                PluginHost.shared.bar?.toast("Couldn't take the keyboard", symbol: "keyboard", seconds: 3)
            }
        }
    }
    private func takeKeyboard() {
        guard let c = catcher else { return }
        NSApp.activate(ignoringOtherApps: true)
        c.makeKeyAndOrderFront(nil)
        c.makeFirstResponder(input)
    }
    /// ✕ on the bar: turned down.
    @objc func dismiss() { finish(nil, reason: "cancelled") }
    /// The send button on the bar, and Return.
    @objc func send() { if phase == .typing { finish(input.string, reason: nil) } }

    private func makeCatcher() {
        let p = KeyCatcher(contentRect: NSRect(x: 0, y: 0, width: 1, height: 1), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = .floating
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.ignoresMouseEvents = true
        p.isExcludedFromWindowsMenu = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        p.delegate = self
        input.delegate = self
        input.isRichText = false
        input.drawsBackground = false
        input.textColor = .clear
        input.insertionPointColor = .clear
        input.isContinuousSpellCheckingEnabled = false
        input.isGrammarCheckingEnabled = false
        input.isAutomaticSpellingCorrectionEnabled = false
        input.isAutomaticTextCompletionEnabled = false
        input.isAutomaticTextReplacementEnabled = false
        input.isAutomaticQuoteSubstitutionEnabled = false
        input.isAutomaticDashSubstitutionEnabled = false
        input.isAutomaticLinkDetectionEnabled = false
        input.isAutomaticDataDetectionEnabled = false
        input.allowsUndo = true
        let holder = NSView(frame: NSRect(x: 0, y: 0, width: 1, height: 1))
        holder.addSubview(input)
        p.contentView = holder
        catcher = p
    }

    /// The bar shows what the text view holds.
    private func mirror() {
        guard phase == .typing else { return }
        PluginHost.shared.bar?.askView.line.set(text: input.string, selection: input.selectedRange(), marked: input.markedRange(), placeholder: placeholder)
    }
    func textDidChange(_ n: Notification) { mirror() }
    func textViewDidChangeSelection(_ n: Notification) { mirror() }
    func textView(_ t: NSTextView, shouldChangeTextIn r: NSRange, replacementString s: String?) -> Bool {
        // the answer is at most 1000 bytes: no more than that is taken
        guard let s else { return true }
        let old = t.string as NSString
        let after = old.length - r.length + (s as NSString).length
        if after <= 250 { return true }                                   // (at most 4 bytes a unit)
        return old.replacingCharacters(in: r, with: s).utf8.count <= 1000
    }
    func textView(_ t: NSTextView, doCommandBy sel: Selector) -> Bool {
        switch sel {
        case #selector(NSResponder.insertNewline(_:)): send(); return true
        case #selector(NSResponder.cancelOperation(_:)): finish(nil, reason: "cancelled"); return true
        case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertBacktab(_:)): return true
        default: return false
        }
    }
    func windowDidBecomeKey(_ n: Notification) {
        if phase == .typing { keyConfirmed = true }
    }
    func windowDidResignKey(_ n: Notification) {
        // the user went to another window: what they type next isn't meant for this line, and the app they chose
        // keeps the keyboard (the one in front before isn't brought back over it)
        if phase == .typing, keyConfirmed { leftByUser = true; finish(nil, reason: "cancelled") }
    }

    /// The plugin went away, or lost the `ask` grant: its question goes too.
    func sessionEnded(_ s: PluginSession) {
        guard asker === s else { return }
        if s.greeted { s.error(request, "cancelled", "No longer allowed to ask") }
        asker = nil; timer?.invalidate(); close()
    }

    /// Sends the answer (or why there is none) to the plugin that asked, and gives the keyboard back.
    private func finish(_ text: String?, reason: String?) {
        let s = asker, m = request
        asker = nil
        timer?.invalidate(); timer = nil
        if let id = s?.pluginId {
            let now = Date()
            if text != nil { strikes[id] = nil }
            else if reason != "replaced" {
                // turned down or left to time out: a third-party plugin waits longer each time; anything else
                // (the screen locked, the bar handed back) is the usual pause
                var wait = Self.cooldown
                if (reason == "timeout" || reason == "cancelled") && !isFirstParty(id) {
                    let before = strikes[id].flatMap { now.timeIntervalSince($0.at) < Self.strikesForgotten ? $0.count : nil } ?? 0
                    strikes[id] = (before + 1, now)
                    wait = min(Self.maxCooldown, Self.cooldown * pow(2, Double(before)))
                }
                quietUntil[id] = now + wait
            }
        }
        close()
        guard let s else { return }
        if let text { s.reply(m, ["type": "answer", "text": capped(text, 1000)]) }
        else { s.error(m, reason == "timeout" ? "timeout" : "cancelled", reason == "replaced" ? "Asked again" : reason == "timeout" ? "No answer in time" : "Cancelled") }
    }
    private func close() {
        let wasTyping = phase == .typing
        phase = .idle
        round += 1
        PluginHost.shared.bar?.showAsk(false)
        guard wasTyping else { previousApp = nil; return }
        catcher?.orderOut(nil)
        input.string = ""                                  // nothing typed is kept
        input.undoManager?.removeAllActions()
        // back to whatever the user was in, unless the user went somewhere else themselves (a click on another
        // app, ⌘Tab: the catcher lost the keyboard) or GoobBar's own settings window is in front
        if !leftByUser && !SettingsWindow.shared.isOpen { previousApp?.activate() }
        previousApp = nil
        leftByUser = false
    }

    var isAsking: Bool { asker != nil }
    #if GOOB_DEBUG_HOOKS
    /// For the hooks: what the dump says, typing through the catcher window, and answering outright.
    var debugState: String {
        let line = PluginHost.shared.bar?.askView
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier
        return "asking=\(isAsking) askOnBar=\(phase == .onBar && (PluginHost.shared.bar?.askShown ?? false)) typing=\(phase == .typing) key=\(catcher?.isKeyWindow ?? false) front=\(front) askLabel=\"\(isAsking ? line?.labelText ?? "" : "")\" typed=\"\(input.string)\" sel=\(input.selectedRange().location)+\(input.selectedRange().length) \(line?.line.state ?? "") askLeft=\(isAsking ? Int((timer?.fireDate.timeIntervalSinceNow ?? 0).rounded()) : 0)"
    }
    /// A key press delivered the way the window server's are: through the application to the key window.
    func debugKey(_ chars: String, code: UInt16, flags: NSEvent.ModifierFlags = []) -> Bool {
        guard phase == .typing, let c = catcher, c.isKeyWindow,
              let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: c.windowNumber, context: nil, characters: chars, charactersIgnoringModifiers: chars,
                                       isARepeat: false, keyCode: code) else { return false }
        NSApp.sendEvent(e)
        return true
    }
    func debugForget() { lastAsked = [:]; quietUntil = [:]; strikes = [:] }
    /// `askquiet [clear]`: a plugin's strikes and how long it must still wait (clear: the wait and the 10 s, not the strikes).
    func debugQuiet(_ id: String, clear: Bool) -> String {
        let r = "strikes=\(strikes[id]?.count ?? 0) quiet=\(Int((quietUntil[id]?.timeIntervalSinceNow ?? 0).rounded()))"
        if clear { quietUntil[id] = nil; lastAsked[id] = nil }
        return r
    }
    func debugAnswer(_ text: String?) {
        guard asker != nil else { return }
        if let text { finish(text, reason: nil) } else { finish(nil, reason: "cancelled") }
    }
    #endif
}
