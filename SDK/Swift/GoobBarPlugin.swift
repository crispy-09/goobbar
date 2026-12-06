// GoobBarPlugin.swift: the Swift side of GoobBar's plugin protocol (docs/plugin-protocol.md), for plugins written
// in Swift. Compile it together with Shared/Lines.swift, Shared/Trust.swift and the host pin, GoobBarPin.swift
// (`let goobBarHostTeam: String? = "<Team ID>"`: build.sh writes it into build/ from the identity the host is
// signed with). A plugin in another language speaks the same JSON lines itself.
//
// Before a single message is sent the plugin checks that the socket's listener is GoobBar: code signed as
// `dev.goob.bar` by the pinned team (`hostRequirement`). That check doesn't depend on the plugin's own signature,
// so it works the same for a plugin of another developer or an ad hoc build. A fork of GoobBar sets
// `GoobBarPlugin.hostTeam` (or, for a host with another identifier, `hostRequirementOverride`) before `start()`.
//
//   let p = GoobBarPlugin(id: "dev.example.clock", name: "Clock", version: "1.0")
//   p.region = ["min": 80, "ideal": 120, "max": 160, "priority": 20]
//   p.onSize = { width, shown in … p.render([...]) }
//   p.start()
import Foundation

final class GoobBarPlugin {
    let id: String, name: String, version: String
    /// The region to declare once welcomed (`min`, `ideal`, `max`, `priority`).
    var region: JSON = ["min": 100, "ideal": 200, "max": 400, "priority": 50]
    /// Topics to subscribe to once welcomed.
    var topics: [String] = []

    var onWelcome: ((_ grants: Set<String>) -> Void)?
    var onSize: ((_ width: Double, _ shown: Bool) -> Void)?
    var onGesture: ((_ item: String, _ kind: String, _ dx: Double) -> Void)?
    var onPress: ((_ item: String) -> Void)?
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

    private(set) var connected = false
    private(set) var grants: Set<String> = []
    private var conn: LineConnection?
    private var nextId = 1
    private var waiting: [Int: (JSON) -> Void] = [:]
    /// Started by GoobBar (it set GOOBBAR_SOCKET): end with the connection, the host starts us again.
    let launchedByHost = ProcessInfo.processInfo.environment["GOOBBAR_SOCKET"] != nil

    static let hostId = "dev.goob.bar"
    /// The Team ID GoobBar is signed with. Nil: no host is trusted, and the plugin never connects.
    static var hostTeam: String? = goobBarHostTeam
    /// A whole requirement instead of the one built from `hostId` and `hostTeam`.
    static var hostRequirementOverride: String?
    /// What the host's running code must satisfy.
    static var hostRequirement: String? {
        if let o = hostRequirementOverride { return o }
        guard let t = hostTeam, t.range(of: "^[A-Z0-9]{10}$", options: .regularExpression) != nil else { return nil }
        return "anchor apple generic and identifier \"\(hostId)\" and certificate leaf[subject.OU] = \"\(t)\""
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
                if let req = Self.hostRequirement, Trust.peer(of: fd, satisfies: req) { c = LineConnection(fd: fd) }
                else {
                    close(fd)
                    FileHandle.standardError.write("GoobBarPlugin: the listener isn't GoobBar signed by the pinned team\n".data(using: .utf8)!)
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
                    self.request(["type": "declare", "region": self.region])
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
        case "size": onSize?(m.num("width") ?? 0, m.bool("shown") ?? true)
        case "gesture": onGesture?(m.str("item") ?? "", m.str("kind") ?? "", m.num("dx") ?? 0)
        case "press": onPress?(m.str("item") ?? "")
        case "seek": onSeek?(m.str("item") ?? "", m.num("fraction") ?? 0, m.str("phase") ?? "ended")
        case "touch": onTouch?(m.str("item") ?? "", m.str("phase") ?? "", m.num("x") ?? 0)
        case "visible": onVisible?(m.bool("visible") ?? true)
        case "grants": grants = Set((m.list("grants") as? [String]) ?? []); onGrants?(grants)
        case "publishers": onPublishers?(m.str("topic") ?? "", m.objs("publishers"))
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
    /// A request along a topic to one publisher (a media source); `reply` gets the source's reply message.
    func topicRequest(_ topic: String, to: String, _ msg: JSON, timeout: Double = 17, _ reply: ((JSON) -> Void)? = nil) {
        request(["type": "topicRequest", "topic": topic, "to": to, "msg": msg], timeout: timeout) { r in
            if r.str("type") == "topicReply", let msg = r.obj("msg") { reply?(msg) } else { reply?(r) }
        }
    }
}
