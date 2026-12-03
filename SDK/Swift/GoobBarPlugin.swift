// GoobBarPlugin.swift: the Swift side of GoobBar's plugin protocol (docs/plugin-protocol.md), for plugins written
// in Swift. Compile it together with Shared/Lines.swift and Shared/Trust.swift. A plugin in another language
// speaks the same JSON lines itself.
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

    private(set) var connected = false
    private(set) var grants: Set<String> = []
    private var conn: LineConnection?
    private var nextId = 1
    private var waiting: [Int: (JSON) -> Void] = [:]
    /// Started by GoobBar (it set GOOBBAR_SOCKET): end with the connection, the host starts us again.
    let launchedByHost = ProcessInfo.processInfo.environment["GOOBBAR_SOCKET"] != nil

    static let hostId = "dev.goob.bar"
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
                if Trust.peer(of: fd, among: [Self.hostId]) != nil { c = LineConnection(fd: fd) } else { close(fd) }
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
                        return
                    }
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
        if launchedByHost { exit(0) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.attempt() }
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
        case "size": onSize?(m.num("width") ?? 0, m.bool("shown") ?? true)
        case "gesture": onGesture?(m.str("item") ?? "", m.str("kind") ?? "", m.num("dx") ?? 0)
        case "press": onPress?(m.str("item") ?? "")
        case "seek": onSeek?(m.str("item") ?? "", m.num("fraction") ?? 0, m.str("phase") ?? "ended")
        case "touch": onTouch?(m.str("item") ?? "", m.str("phase") ?? "", m.num("x") ?? 0)
        case "visible": onVisible?(m.bool("visible") ?? true)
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
