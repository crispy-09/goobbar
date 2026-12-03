// Plugins.swift: the host's side of the plugin protocol: the socket, the trust checks, one session per plugin,
// and starting the bundled and installed plugins (docs/plugin-protocol.md).
import AppKit

/// First-party plugins, signed by the same team as the host.
let firstPartyPlugins = ["dev.goob.bar.media", "dev.goob.bar.visualizer", "dev.gooblink.mac"]
let allGrants = ["region", "toast", "takeover", "topic:media", "topic:media:command", "surface"]

final class PluginSession {
    let conn: LineConnection
    let identity: Trust.Identity
    let firstParty: Bool
    var greeted = false
    var pluginId = "", name = "", version = ""
    var grants: Set<String> = []
    var region: (min: Double, ideal: Double, max: Double, priority: Double)?
    var lastDeclare = Date.distantPast
    var topics: Set<String> = []
    var lastHeard = Date()
    var connectedAt = Date()
    var sentSize: (CGFloat, Bool)?
    weak var host: PluginHost?
    lazy var view = RegionView(emit: { [weak self] m in self?.conn.send(m) }, images: { [weak self] id in self?.image(id) })

    // images (LRU by bytes, 16 MB per plugin)
    private var images: [String: (img: NSImage, bytes: Int, used: Date)] = [:]
    private func image(_ id: String) -> NSImage? {
        guard var e = images[id] else { return nil }
        e.used = Date(); images[id] = e
        return e.img
    }

    // render coalescing: at most 30 a second, the last one wins
    private var pendingRender: [JSON]?
    private var pendingUpdates: [JSON] = []
    private var lastApplied = Date.distantPast
    private var flushScheduled = false

    init(conn: LineConnection, identity: Trust.Identity, firstParty: Bool) {
        self.conn = conn; self.identity = identity; self.firstParty = firstParty
    }

    func reply(_ m: JSON, _ body: JSON) {
        guard let id = m["id"] else { return }
        var b = body; b["re"] = id; conn.send(b)
    }
    func error(_ m: JSON, _ code: String, _ message: String) { reply(m, ["type": "error", "code": code, "message": message]) }

    func handle(_ m: JSON) {
        lastHeard = Date()
        let type = m.str("type") ?? ""
        if !greeted {
            guard type == "hello" else { error(m, "protocol", "Say hello first"); conn.hangUp(); return }
            hello(m); return
        }
        switch type {
        case "hello": error(m, "protocol", "Already said hello")
        case "declare": declare(m)
        case "render":
            guard grants.contains("region") else { return }
            pendingRender = Array(m.objs("items").prefix(64)); pendingUpdates = []; flush()
        case "update":
            guard grants.contains("region") else { return }
            pendingUpdates.append(contentsOf: m.objs("items")); flush()
        case "putImage": putImage(m)
        case "toast":
            guard grants.contains("toast") else { error(m, "denied", "Not allowed to show messages"); return }
            guard let text = m.str("text") else { error(m, "invalid", "text is missing"); return }
            host?.bar?.toast(capped(text, 300), symbol: m.str("symbol"), seconds: max(1, min(15, m.num("seconds") ?? 3)))
            reply(m, ["type": "ok"])
        case "subscribe":
            guard let list = m.list("topics") as? [String] else { error(m, "invalid", "topics must be a list of names"); return }
            if let t = list.first(where: { !grants.contains("topic:\($0)") }) { error(m, "denied", "Not allowed to read \(t)"); return }
            if let t = list.first(where: { $0 != "media" }) { error(m, "unsupported", "No topic \(t)"); return }
            let new = Set(list).subtracting(topics)
            topics = Set(list)
            reply(m, ["type": "ok"])
            if new.contains("media") { MediaBridge.shared.snapshot(to: self) }
        case "topicRequest":
            guard let topic = m.str("topic"), let to = m.str("to"), let msg = m.obj("msg") else { error(m, "invalid", "topic, to and msg are needed"); return }
            guard grants.contains("topic:\(topic):command") else { error(m, "denied", "Not allowed to send commands on \(topic)"); return }
            guard topic == "media" else { error(m, "unsupported", "No topic \(topic)"); return }
            guard !["hello", "subscribe", "ping"].contains(msg.str("type") ?? "") else { error(m, "invalid", "That is the host's to send"); return }
            MediaBridge.shared.request(to: to, msg) { [weak self] r in self?.reply(m, ["type": "topicReply", "msg": r]) }
        case "takeover", "createSurface": error(m, "unsupported", "Not in this version of GoobBar yet")
        case "release", "frame": break
        case "ping": reply(m, ["type": "ok"])
        case "ok", "error": break                         // replies to the host's pings
        case "bye": conn.hangUp()
        default: if m["id"] != nil { error(m, "unsupported", "Unknown request") }
        }
    }

    private func hello(_ m: JSON) {
        let protos = (m.list("protocols") ?? []).compactMap { ($0 as? NSNumber)?.intValue }
        guard protos.contains(1) else {
            var e: JSON = ["type": "error", "code": "protocol", "message": "GoobBar speaks protocol 1", "supported": [1]]
            if let id = m["id"] { e["re"] = id }
            conn.send(e); conn.hangUp(); return
        }
        let p = m.obj("plugin") ?? [:]
        guard p.str("id") == identity.identifier else {
            error(m, "denied", "The plugin id must be the identifier it is signed with"); conn.hangUp(); return
        }
        guard !cfg.pluginsOff.contains(identity.identifier) else {
            error(m, "denied", "Switched off in GoobBar's settings"); conn.hangUp(); return
        }
        pluginId = identity.identifier
        name = capped(p.str("name") ?? pluginId, 100)
        version = capped(p.str("version") ?? "", 40)
        let off = Set(cfg.grantsOff[pluginId] ?? [])
        grants = Set(firstParty ? allGrants : ["region", "surface"]).subtracting(off).union(["region"])
        greeted = true
        reply(m, ["type": "welcome", "protocol": 1, "host": ["id": "dev.goob.bar", "version": hostVersion],
                  "bar": ["height": 30, "scale": 2], "grants": Array(grants).sorted()])
        host?.joined(self)
    }

    private func declare(_ m: JSON) {
        guard Date().timeIntervalSince(lastDeclare) >= 0.5 else { error(m, "busy", "At most twice a second"); return }
        guard let r = m.obj("region"), let mn = r.num("min") else { error(m, "invalid", "region.min is needed"); return }
        let lo = max(30, min(1000, mn))
        let hi = max(lo, min(1000, r.num("max") ?? lo))
        let ideal = max(lo, min(hi, r.num("ideal") ?? lo))
        lastDeclare = Date()
        region = (lo, ideal, hi, max(0, min(100, r.num("priority") ?? 50)))
        reply(m, ["type": "ok"])
        host?.bar?.layoutRegions()
    }

    private func putImage(_ m: JSON) {
        guard let id = m.str("imageId"), let b64 = m.str("data"), ["image/png", "image/jpeg"].contains(m.str("mime") ?? "") else {
            error(m, "invalid", "imageId, mime (image/png or image/jpeg) and data are needed"); return
        }
        guard let data = Data(base64Encoded: b64), data.count <= 512 * 1024, let img = NSImage(data: data) else {
            error(m, "invalid", "Not a PNG or JPEG of at most 512 KB"); return
        }
        images[capped(id, 200)] = (img, data.count, Date())
        var total = images.values.reduce(0) { $0 + $1.bytes }
        while total > 16 << 20, let oldest = images.min(by: { $0.value.used < $1.value.used }) {
            total -= oldest.value.bytes; images[oldest.key] = nil
        }
        reply(m, ["type": "ok"])
        // items already naming this image show it now
        for v in allViews(view.list) where (v as? ImageItem)?.spec.str("imageId") == id { v.apply(v.spec, old: v.spec) }
    }

    private func allViews(_ l: ItemList) -> [ItemView] {
        l.views.flatMap { v -> [ItemView] in [v] + ((v as? GroupItem).map { allViews($0.children) } ?? []) }
    }

    private func flush() {
        let wait = 1.0 / 30 - Date().timeIntervalSince(lastApplied)
        if wait > 0 {
            guard !flushScheduled else { return }
            flushScheduled = true
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in self?.flushScheduled = false; self?.flush() }
            return
        }
        lastApplied = Date()
        if let r = pendingRender { view.render(r); pendingRender = nil }
        if !pendingUpdates.isEmpty { view.update(pendingUpdates); pendingUpdates = [] }
    }

    func sendSize(width: CGFloat, shown: Bool) {
        if let s = sentSize, s.0 == width, s.1 == shown { return }
        sentSize = (width, shown)
        conn.send(["type": "size", "width": Double(width), "height": 30, "shown": shown])
    }
}

/// A connection that failed the signature check but is signed by someone (or ad hoc): answers `hello` with
/// `denied` and closes, so the plugin can tell the user; the host lists it under "Other plugins".
struct RefusedPlugin { let identifier: String; let team: String?; let developer: String?; let requirement: String?; let at: Date }

let hostVersion = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0"

final class PluginHost {
    static let shared = PluginHost()
    static let socketPath = ConfigStore.dir.appendingPathComponent("plugins.sock").path
    weak var bar: BarView?
    private(set) var sessions: [PluginSession] = []
    private(set) var refused: [String: RefusedPlugin] = [:]
    var changed: (() -> Void)?
    private var listener: Int32 = -1

    /// Starts listening. False when another GoobBar already answers on the socket.
    func start() -> Bool {
        _ = ConfigStore.shared
        if let fd = UnixSocket.connect(Self.socketPath) { close(fd); return false }
        guard let s = UnixSocket.listen(Self.socketPath) else { return false }
        listener = s
        configChanged()
        NotificationCenter.default.addObserver(forName: ConfigStore.changed, object: nil, queue: .main) { [weak self] _ in self?.configChanged() }
        UnixSocket.acceptLoop(s) { [weak self] fd in self?.accepted(fd) }
        Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.checkAlive() }
        return true
    }

    func stop() {
        guard listener >= 0 else { return }
        close(listener); listener = -1
        unlink(Self.socketPath)
        sessions.forEach { $0.conn.send(["type": "bye"]); $0.conn.hangUp() }
    }

    /// The approved third-party requirements, copied on the main thread for the accepting thread to read.
    private let approvedLock = NSLock()
    private var approvedCopy: [String: String] = [:]
    func configChanged() { approvedLock.lock(); approvedCopy = cfg.approved; approvedLock.unlock() }

    /// Runs on the accepting thread: the checks come before a single message is read.
    private func accepted(_ fd: Int32) {
        guard Trust.sameUser(fd) else { close(fd); return }
        approvedLock.lock(); let approvedById = approvedCopy; approvedLock.unlock()
        if let who = Trust.peer(of: fd, among: firstPartyPlugins, approved: Array(approvedById.values)) {
            let first = firstPartyPlugins.contains(who.identifier) && approvedById[who.identifier] == nil
            let conn = LineConnection(fd: fd)
            DispatchQueue.main.async { self.open(conn, who, firstParty: first) }
            return
        }
        let d = Trust.describePeer(fd)
        let conn = LineConnection(fd: fd)
        DispatchQueue.main.async {
            let id = d?.identifier ?? "?"
            // listed for approval: signed code that isn't posing as one of the first-party plugins
            if Trust.strict, d != nil, !firstPartyPlugins.contains(id) {
                self.refused[id] = RefusedPlugin(identifier: id, team: d?.team, developer: d?.developer, requirement: d?.requirement, at: Date())
                self.changed?()
            }
            conn.start({ m in
                guard m.str("type") == "hello" else { conn.hangUp(); return }
                var e: JSON = ["type": "error", "code": "denied",
                               "message": Trust.strict ? "Waiting for you to allow this plugin in GoobBar's settings"
                                                       : "This copy of GoobBar isn't signed by a developer, so it admits no plugins"]
                if let i = m["id"] { e["re"] = i }
                conn.send(e); conn.hangUp()
            }, ended: {})
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { conn.hangUp() }
        }
    }

    private func open(_ conn: LineConnection, _ who: Trust.Identity, firstParty: Bool) {
        let s = PluginSession(conn: conn, identity: who, firstParty: firstParty)
        s.host = self
        sessions.append(s)
        conn.start({ [weak s] m in s?.handle(m) }, ended: { [weak self, weak s] in
            guard let self, let s else { return }
            self.sessions.removeAll { $0 === s }
            s.view.stop()
            s.view.removeFromSuperview()
            self.bar?.layoutRegions()
            self.changed?()
        })
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak s] in
            if let s, !s.greeted { s.conn.hangUp() }            // no hello in time
        }
    }

    func joined(_ s: PluginSession) {
        bar?.addRegion(s.view)
        bar?.layoutRegions()
        changed?()
    }

    /// A plugin that has been quiet is pinged; one that doesn't answer within 5 s is dropped (and, if the host
    /// started it, stopped and started again by the launcher).
    private var pingSent: [ObjectIdentifier: Date] = [:]
    private func checkAlive() {
        for s in sessions where s.greeted {
            let k = ObjectIdentifier(s)
            if let sent = pingSent[k] {
                if s.lastHeard > sent { pingSent[k] = nil }
                else if Date().timeIntervalSince(sent) > 5 { pingSent[k] = nil; s.conn.hangUp(); Launcher.shared.hung(s.pluginId) }
            } else if Date().timeIntervalSince(s.lastHeard) > 15 {
                pingSent[k] = Date()
                s.conn.send(["type": "ping", "id": "host-ping"])
            }
        }
    }

    func disconnect(_ pluginId: String) { sessions.filter { $0.pluginId == pluginId }.forEach { $0.conn.hangUp() } }

    func approve(_ r: RefusedPlugin) {
        guard let req = r.requirement else { return }
        ConfigStore.shared.c.approved[r.identifier] = req
        refused[r.identifier] = nil
        Launcher.shared.startAll()
        changed?()
    }
}

/// Starts bundled and installed plugins (`*.goobplugin`), keeps them running, and stops them.
final class Launcher {
    static let shared = Launcher()
    struct Entry { let id: String; let name: String; let exe: URL; let bundled: Bool }
    private var running: [String: Process] = [:]
    private var restarts: [String: Int] = [:]
    private var stopping: Set<String> = []

    static var installedDir: URL { ConfigStore.dir.appendingPathComponent("Plugins", isDirectory: true) }

    func available() -> [Entry] {
        var out: [Entry] = []
        let dirs: [(URL?, Bool)] = [(Bundle.main.builtInPlugInsURL, true), (Self.installedDir, false)]
        for (dir, bundled) in dirs {
            guard let dir, let list = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { continue }
            for u in list where u.pathExtension == "goobplugin" {
                guard let b = Bundle(url: u), let id = b.bundleIdentifier, let exe = b.executableURL else { continue }
                out.append(Entry(id: id, name: (b.infoDictionary?["CFBundleName"] as? String) ?? id, exe: exe, bundled: bundled))
            }
        }
        return out
    }

    func startAll() {
        for e in available() where !cfg.pluginsOff.contains(e.id) && running[e.id] == nil {
            // third-party plugins only once the user has approved them
            if !e.bundled && !firstPartyPlugins.contains(e.id) && cfg.approved[e.id] == nil { continue }
            start(e)
        }
    }

    private func start(_ e: Entry) {
        let p = Process()
        p.executableURL = e.exe
        var env = ProcessInfo.processInfo.environment
        env["GOOBBAR_SOCKET"] = PluginHost.socketPath
        p.environment = env
        p.standardInput = FileHandle.nullDevice
        p.terminationHandler = { [weak self] _ in DispatchQueue.main.async { self?.ended(e) } }
        do { try p.run(); running[e.id] = p } catch { NSLog("GoobBar: couldn't start plugin %@", e.id) }
    }

    private func ended(_ e: Entry) {
        running[e.id] = nil
        if stopping.remove(e.id) != nil { return }
        guard !cfg.pluginsOff.contains(e.id) else { return }
        let n = restarts[e.id, default: 0]
        let delays: [Double] = [1, 5, 30]
        guard n < delays.count else { return }                // given up: the user switches it off and on again
        restarts[e.id] = n + 1
        DispatchQueue.main.asyncAfter(deadline: .now() + delays[n]) { [weak self] in
            guard let self, self.running[e.id] == nil, !cfg.pluginsOff.contains(e.id) else { return }
            self.start(e)
        }
    }

    /// A plugin that stopped answering: end it; `ended` starts it again.
    func hung(_ id: String) {
        guard let p = running[id] else { return }
        p.terminate()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { if p.isRunning { kill(p.processIdentifier, SIGKILL) } }
    }

    func stop(_ id: String) {
        guard let p = running[id] else { return }
        stopping.insert(id)
        PluginHost.shared.disconnect(id)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { if p.isRunning { p.terminate() } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { if p.isRunning { kill(p.processIdentifier, SIGKILL) } }
    }

    /// Switched on again: a fresh start, with the restart count reset.
    func reset(_ id: String) { restarts[id] = 0; startAll() }

    func stopAll() { for id in running.keys { stop(id) } }
}
