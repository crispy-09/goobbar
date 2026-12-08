// GoobBarPlugin.swift: the Swift side of GoobBar's plugin protocol (docs/plugin-protocol.md), for plugins written
// in Swift. Compile it together with Shared/Lines.swift, Shared/Trust.swift and the host pin, GoobBarPin.swift
// (`let goobBarHostTeam: String? = "<Team ID>"` and `let goobBarHostCertificate: String? = "<SHA-1>"`, one of them
// set: build.sh writes it into build/ from the identity the host is signed with). A plugin in another language
// speaks the same JSON lines itself.
//
// Before a single message is sent the plugin checks that the socket's listener is GoobBar: code signed as
// `dev.goob.bar` by the pinned team, or, for a GoobBar signed with a certificate without a Team ID (the builder's
// own), with exactly the pinned certificate (`hostRequirement`). That check doesn't depend on the plugin's own
// signature, so it works the same for a plugin of another developer or an ad hoc build. A fork of GoobBar sets
// `GoobBarPlugin.hostTeam` or `hostCertificate` (or, for a host with another identifier, `hostRequirementOverride`)
// before `start()`.
//
//   let p = GoobBarPlugin(id: "dev.example.clock", name: "Clock", version: "1.0")
//   p.region = ["min": 80, "ideal": 120, "max": 160, "priority": 20]
//   p.onSize = { width, shown in … p.render([...]) }
//   p.start()
import Foundation

final class GoobBarPlugin {
    let id: String, name: String, version: String
    /// The region to declare once welcomed (`min`, `ideal`, `max`, `priority`).
    /// nil: no region of its own (a plugin that only takes the bar over now and then, `takeover`).
    var region: JSON? = ["min": 100, "ideal": 200, "max": 400, "priority": 50]
    /// Topics to subscribe to once welcomed.
    var topics: [String] = []

    var onWelcome: ((_ grants: Set<String>) -> Void)?
    /// From the last `size`: how wide a `place: "behind"` surface is drawn (the region's width, or for GoobBar's
    /// own plugins beside the strip, the bar's whole width: the picture reaches under the strip). Set before onSize.
    private(set) var behindWidth: Double = 0
    var onSize: ((_ width: Double, _ shown: Bool) -> Void)?
    var onGesture: ((_ item: String, _ kind: String, _ dx: Double) -> Void)?
    var onPress: ((_ item: String) -> Void)?
    /// A `strip` item's events: `action` is tap, move, remove, clear or interact; the whole event is passed.
    var onStrip: ((_ item: String, _ action: String, _ event: JSON) -> Void)?
    var onSeek: ((_ item: String, _ fraction: Double, _ phase: String) -> Void)?
    var onTouch: ((_ item: String, _ phase: String, _ x: Double) -> Void)?
    var onVisible: ((Bool) -> Void)?
    var onPublishers: ((_ topic: String, _ publishers: [JSON]) -> Void)?
    var onTopic: ((_ topic: String, _ from: String, _ msg: JSON) -> Void)?
    var onDisconnect: (() -> Void)?
    /// The host refused `hello` (`denied`: waiting for the user, switched off or turned down; `busy`: another copy
    /// is connected). The message is the host's, for the user.
    var onRefused: ((_ code: String, _ message: String) -> Void)?
    /// The user changed what this plugin may do while it is connected.
    var onGrants: ((Set<String>) -> Void)?
    /// The values of the settings the plugin declared (`settings`), at once and on every change the user makes.
    var onSettings: ((JSON) -> Void)?
    /// The suite theme: `accent` (`#rrggbb`, the colour for marks on the dark bar), `seed`, `source`.
    var onTheme: ((JSON) -> Void)?
    /// Settings to declare once welcomed (see `settings` in docs/plugin-protocol.md).
    var settings: [JSON] = []
    /// The bar was given back after `takeover`: `released`, `timeout` or `preempted` (a higher priority took it).
    var onTakeoverEnded: ((_ reason: String) -> Void)?
    /// The host gave a fast-path buffer back.
    var onReleased: ((_ item: String, _ buffer: Int) -> Void)?

    private(set) var connected = false
    private(set) var grants: Set<String> = []
    private var conn: LineConnection?
    private var nextId = 1
    private var waiting: [Int: (JSON) -> Void] = [:]
    /// Started by GoobBar (it set GOOBBAR_SOCKET): end with the connection, the host starts us again.
    let launchedByHost = ProcessInfo.processInfo.environment["GOOBBAR_SOCKET"] != nil

    static let hostId = "dev.goob.bar"
    /// The Team ID GoobBar is signed with. Nil (and no `hostCertificate`): no host is trusted, and the plugin never
    /// connects.
    static var hostTeam: String? = goobBarHostTeam
    /// For a GoobBar signed with a certificate that has no Team ID: the SHA-1 of that certificate (lowercase hex).
    /// Used only when `hostTeam` is nil.
    static var hostCertificate: String? = goobBarHostCertificate
    /// A whole requirement instead of the one built from `hostId` and `hostTeam` or `hostCertificate`.
    static var hostRequirementOverride: String?
    /// What the host's running code must satisfy.
    static var hostRequirement: String? {
        if let o = hostRequirementOverride { return o }
        if let t = hostTeam { return Trust.Signer.team(t).requirement(hostId) }
        if let c = hostCertificate { return Trust.Signer.certificate(c).requirement(hostId) }
        return nil
    }
    private var retryDelay = 3.0
    /// Started by the host: failed attempts in a row (a host that is busy, or refusing connections for a moment,
    /// isn't given up on at once), and whether the host turned us down (then there is no point trying again).
    private var failures = 0, refusedByHost = false
    static var socketPath: String {
        if let p = ProcessInfo.processInfo.environment["GOOBBAR_SOCKET"] { return p }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("GoobBar/plugins.sock").path
    }

    init(id: String, name: String, version: String) { self.id = id; self.name = name; self.version = version }

    func start() { attempt() }

    private func attempt() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            var c: LineConnection?
            if let fd = UnixSocket.connect(Self.socketPath) {
                // the listener must be GoobBar itself, not something that put a socket in its place
                if let req = Self.hostRequirement, Trust.peer(of: fd, satisfies: req) { c = LineConnection(fd: fd); c?.receivesFds = true }
                else {
                    close(fd)
                    FileHandle.standardError.write("GoobBarPlugin: the listener isn't GoobBar signed as pinned\n".data(using: .utf8)!)
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                guard let c else { self.retry(); return }
                self.conn = c
                c.start({ [weak self] m in self?.handle(m) }, ended: { [weak self] in self?.ended() })
                self.request(["type": "hello", "protocols": [1], "plugin": ["id": self.id, "name": self.name, "version": self.version]]) { [weak self] r in
                    guard let self else { return }
                    guard r.str("type") == "welcome" else {
                        FileHandle.standardError.write("GoobBar refused: \(r.str("message") ?? "?")\n".data(using: .utf8)!)
                        self.retryDelay = 10                    // waiting for the user: don't knock every 3 s
                        self.refusedByHost = true
                        self.onRefused?(r.str("code") ?? "", r.str("message") ?? "")
                        return
                    }
                    self.retryDelay = 3
                    self.failures = 0; self.refusedByHost = false
                    self.connected = true
                    self.grants = Set((r.list("grants") as? [String]) ?? [])
                    self.onWelcome?(self.grants)
                    if let r = self.region { self.request(["type": "declare", "region": r]) }
                    if !self.settings.isEmpty { self.request(["type": "settings", "items": self.settings]) }
                    if !self.topics.isEmpty { self.request(["type": "subscribe", "topics": self.topics]) }
                }
            }
        }
    }

    private func retry() {
        if launchedByHost {
            // the host starts us again if we exit; but a host that only couldn't take the connection just now (a
            // flood of connections, a busy moment) is tried a few more times first, over about 10 s
            let delays = [0.5, 1, 2, 3, 4]
            if refusedByHost || failures >= delays.count { exit(0) }
            failures += 1
            DispatchQueue.main.asyncAfter(deadline: .now() + delays[failures - 1]) { [weak self] in self?.attempt() }
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + retryDelay) { [weak self] in self?.attempt() }
    }

    private func ended() {
        conn = nil; connected = false; waiting = [:]
        onDisconnect?()
        retry()
    }

    private func handle(_ m: JSON) {
        if let re = (m["re"] as? NSNumber)?.intValue, let cb = waiting.removeValue(forKey: re) { cb(m); return }
        switch m.str("type") {
        case "ping": if let id = m["id"] { send(["type": "ok", "re": id]) }
        case "bye": if launchedByHost { exit(0) }          // the host is quitting: no point trying to reconnect
        case "takeoverEnded": onTakeoverEnded?(m.str("reason") ?? "")
        case "size":
            behindWidth = m.num("behindWidth") ?? m.num("width") ?? 0
            onSize?(m.num("width") ?? 0, m.bool("shown") ?? true)
        case "gesture": onGesture?(m.str("item") ?? "", m.str("kind") ?? "", m.num("dx") ?? 0)
        case "press": onPress?(m.str("item") ?? "")
        case "strip": onStrip?(m.str("item") ?? "", m.str("action") ?? "", m)
        case "seek": onSeek?(m.str("item") ?? "", m.num("fraction") ?? 0, m.str("phase") ?? "ended")
        case "touch": onTouch?(m.str("item") ?? "", m.str("phase") ?? "", m.num("x") ?? 0)
        case "visible": onVisible?(m.bool("visible") ?? true)
        case "grants": grants = Set((m.list("grants") as? [String]) ?? []); onGrants?(grants)
        case "publishers": onPublishers?(m.str("topic") ?? "", m.objs("publishers"))
        case "settings": onSettings?(m.obj("values") ?? [:])
        case "theme": onTheme?(m)
        case "released": onReleased?(m.str("item") ?? "", (m["buffer"] as? NSNumber)?.intValue ?? -1)
        case "topic": if let msg = m.obj("msg") { onTopic?(m.str("topic") ?? "", m.str("from") ?? "", msg) }
        default: break
        }
    }

    // MARK: sending

    func send(_ m: JSON) { conn?.send(m) }

    /// Sends a request; `reply` gets the reply (or an `error` with code `busy` if none came in time).
    func request(_ m: JSON, timeout: Double = 6, _ reply: ((JSON) -> Void)? = nil) {
        guard let conn else { reply?(["type": "error", "code": "busy", "message": "Not connected"]); return }
        let id = nextId; nextId += 1
        var body = m; body["id"] = id
        waiting[id] = reply ?? { _ in }
        conn.send(body)
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
            if let cb = self?.waiting.removeValue(forKey: id) { cb(["type": "error", "code": "busy", "message": "No reply"]) }
        }
    }

    /// The fast path: shared buffers for a `surface` item, mapped into this process. `done` gets nil when the host
    /// refused (no `surface` grant, too big) or passed no memory.
    final class Surface {
        let item: String, width: Int, height: Int, stride: Int, buffers: Int
        let base: UnsafeMutableRawPointer, bytes: Int
        /// Buffers this plugin may draw into now (the rest are the host's until `released`).
        var free: Set<Int>
        init(item: String, width: Int, height: Int, stride: Int, buffers: Int, base: UnsafeMutableRawPointer, bytes: Int) {
            self.item = item; self.width = width; self.height = height; self.stride = stride; self.buffers = buffers
            self.base = base; self.bytes = bytes; free = Set(0..<buffers)
        }
        deinit { munmap(base, bytes) }
        func buffer(_ i: Int) -> UnsafeMutableRawPointer { base + i * stride * height }
    }
    func createSurface(_ item: String, pixelWidth: Int, pixelHeight: Int, buffers: Int = 2, _ done: @escaping (Surface?) -> Void) {
        guard let conn else { done(nil); return }
        request(["type": "createSurface", "item": item, "pixelWidth": pixelWidth, "pixelHeight": pixelHeight, "buffers": buffers]) { r in
            guard r.str("type") == "surface", let fd = conn.takeFd() else { done(nil); return }
            defer { close(fd) }
            let w = (r["pixelWidth"] as? NSNumber)?.intValue ?? pixelWidth, h = (r["pixelHeight"] as? NSNumber)?.intValue ?? pixelHeight
            let stride = (r["stride"] as? NSNumber)?.intValue ?? w * 4, n = (r["buffers"] as? NSNumber)?.intValue ?? buffers
            let bytes = stride * h * n
            var st = stat()
            guard fstat(fd, &st) == 0, Int(st.st_size) >= bytes,
                  let p = mmap(nil, bytes, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0), p != MAP_FAILED else { done(nil); return }
            done(Surface(item: item, width: w, height: h, stride: stride, buffers: n, base: p, bytes: bytes))
        }
    }
    /// Hands a drawn buffer to the host; it is the host's until `onReleased`.
    func frame(_ s: Surface, buffer: Int) {
        s.free.remove(buffer)
        send(["type": "frame", "item": s.item, "buffer": buffer])
    }

    func render(_ items: [JSON]) { send(["type": "render", "items": items]) }
    func update(_ items: [JSON]) { send(["type": "update", "items": items]) }
    func putImage(_ imageId: String, mime: String, base64: String, _ done: ((Bool) -> Void)? = nil) {
        request(["type": "putImage", "imageId": imageId, "mime": mime, "data": base64]) { done?($0.str("type") == "ok") }
    }
    func toast(_ text: String, symbol: String? = nil, seconds: Double = 3) {
        var m: JSON = ["type": "toast", "text": text, "seconds": seconds]
        if let symbol { m["symbol"] = symbol }
        request(m)
    }
    /// The whole bar for up to `seconds` (`priority` "normal" up to 30 s, "high" up to 120 s); `done` gets whether
    /// it was given (false: not granted, or someone with the same or a higher priority has it).
    func takeover(seconds: Double, priority: String = "normal", _ done: ((Bool) -> Void)? = nil) {
        request(["type": "takeover", "seconds": seconds, "priority": priority]) { done?($0.str("type") == "ok") }
    }
    func release() { send(["type": "release"]) }
    /// Buttons in the host's strip at the right end of the bar (GoobBar's own plugins; at most two, a symbol each):
    /// `[["id": "library", "symbol": "books.vertical.fill"]]`. A touch arrives through `onPress` with the id.
    /// An empty list takes them away.
    func stripButtons(_ items: [JSON]) { request(["type": "stripButtons", "items": items]) }
    /// A line of text from the user (a quick reply): the host shows `prompt` on the bar and the reply is typed there. `done`
    /// gets the text, or nil when the user cancelled (or it timed out, or another plugin is asking). `after`: the id of
    /// the item whose press led to this question (the plugin's own Reply button); for GoobBar's own plugins an `ask`
    /// right after a press on that item goes straight to typing.
    func ask(prompt: String, placeholder: String = "", text: String = "", seconds: Double = 120, after: String? = nil, _ done: @escaping (String?) -> Void) {
        // the host holds a question for 10–300 s (a number outside that is clamped there): the answer is waited for
        // as long as the host can take, and a little more
        let held = seconds.isFinite ? min(300, max(10, seconds)) : 120
        var m: JSON = ["type": "ask", "prompt": prompt, "placeholder": placeholder, "text": text, "seconds": held]
        if let after { m["after"] = after }
        request(m, timeout: held + 5) { r in
            done(r.str("type") == "answer" ? r.str("text") : nil)
        }
    }
    /// A request along a topic to one publisher (a media source); `reply` gets the source's reply message.
    func topicRequest(_ topic: String, to: String, _ msg: JSON, timeout: Double = 17, _ reply: ((JSON) -> Void)? = nil) {
        request(["type": "topicRequest", "topic": topic, "to": to, "msg": msg], timeout: timeout) { r in
            if r.str("type") == "topicReply", let msg = r.obj("msg") { reply?(msg) } else { reply?(r) }
        }
    }
}
