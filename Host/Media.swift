// Media.swift: the host as a consumer of GoobKit's media source contract, carrying what the sources say to the
// plugins subscribed to the `media` topic (docs/plugin-protocol.md, "The media topic").
//
// Discovery is a rescan of the Goob runtime folder every 2 s (the contract allows that instead of FSEvents).
// Trust: same user, then the source's running code must be one of `sourceApps`, signed by the host's own team,
// and the source must call itself by the id its descriptor file has.
// Everything a source sends is cleaned (SourceCleaner, Limits.swift) before it is kept or passed on.
// Staleness: after the Mac wakes or the clock jumps, the host asks every source for `getState` once.
import Foundation

#if GOOB_TEST_SOURCE
let sourceApps = ["dev.goob.music", "dev.goob.testsource"]
#else
let sourceApps = ["dev.goob.music"]
#endif

final class SourceLink {
    let id: String
    var name: String, kind: String
    let socketPath: String
    var conn: LineConnection?
    var welcomed = false
    var capabilities: [String] = []
    var last: [String: JSON] = [:]           // state, queue, lyrics: the last of each, for new subscribers
    var nextId = 1
    var waiting: [Int: (reply: (JSON) -> Void, timer: DispatchWorkItem)] = [:]
    var timeoutsInRow = 0
    var lastHeard = Date()
    var pingOut: Date?
    var attempts = 0
    var retryAt = Date.distantPast
    var connecting = false
    var lastGetState = Date.distantPast

    init(id: String, name: String, kind: String, socketPath: String) {
        self.id = id; self.name = name; self.kind = kind; self.socketPath = socketPath
    }

    var publisher: JSON { ["id": id, "name": name, "kind": kind, "connected": welcomed, "capabilities": capabilities] }
}

final class MediaBridge {
    static let shared = MediaBridge()
    private(set) var links: [String: SourceLink] = [:]
    /// Descriptors seen but not usable, for the menu (id → why).
    private(set) var problems: [String: String] = [:]
    var changed: (() -> Void)?
    private var folder: URL?

    func start() {
        folder = GoobRuntime.folder()
        scan()
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.scan(); self?.keepAlive(); self?.watchClock() }
        NotificationCenter.default.addObserver(forName: .NSSystemClockDidChange, object: nil, queue: .main) { [weak self] _ in
            self?.refreshStates("the clock was changed")
        }
    }

    /// The wall clock against the monotonic one: a difference means the clock jumped, or the Mac slept (the
    /// monotonic clock stops during sleep), and positions computed from `positionAt` can't be trusted.
    private var lastWall = Date().timeIntervalSince1970
    private var lastMono = Double(DispatchTime.now().uptimeNanoseconds) / 1e9
    private func watchClock() {
        let wall = Date().timeIntervalSince1970, mono = Double(DispatchTime.now().uptimeNanoseconds) / 1e9
        let drift = (wall - lastWall) - (mono - lastMono)
        lastWall = wall; lastMono = mono
        if abs(drift) > 2 { refreshStates(String(format: "the clock moved %.0f s", drift)) }
    }

    /// The contract's staleness rule: after a wake or a clock jump, ask each source for its state once.
    func refreshStates(_ why: String) {
        for l in links.values where l.welcomed && Date().timeIntervalSince(l.lastGetState) > 1 {
            l.lastGetState = Date()
            NSLog("GoobBar: asking %@ for its state (%@)", l.id, why)
            send(l, ["type": "getState"]) { [weak self] r in
                guard r.str("type") == "state" else { return }
                var m = r; m["re"] = nil
                self?.received(l, m)
            }
        }
    }

    /// All descriptors in the folder (switched on or not), for the menu.
    private(set) var found: [String: (name: String, kind: String)] = [:]

    private func scan() {
        guard let folder else { return }
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        var seen: [String: (name: String, kind: String, socket: String)] = [:]
        for f in files where f.pathExtension == "json" {
            guard let d = try? Data(contentsOf: f), d.count < 64 * 1024,
                  let j = try? JSONSerialization.jsonObject(with: d) as? JSON,
                  j.str("contract") == "goob.media-source", let id = j.str("id"), let sock = j.str("socket"),
                  !sock.contains("/"), id.range(of: "^[A-Za-z0-9.-]{1,128}$", options: .regularExpression) != nil else { continue }
            let protos: [Int] = (j["protocol"] as? NSNumber).map { [$0.intValue] } ?? ((j["protocol"] as? [NSNumber])?.map(\.intValue) ?? [])
            guard protos.contains(1) else { problems[id] = "Speaks a newer protocol"; continue }
            seen[id] = (capped(j.str("name") ?? id, 100), j.str("kind") ?? "", sock)
        }
        let oldFound = found.keys.sorted()
        found = seen.mapValues { ($0.name, $0.kind) }
        // gone, or switched off: disconnect
        for (id, l) in links where seen[id] == nil || !cfg.sourcesOn.contains(id) {
            l.conn?.hangUp()
            if l.conn == nil { links[id] = nil }
        }
        for (id, s) in seen where cfg.sourcesOn.contains(id) {
            let path = folder.appendingPathComponent(s.socket).path
            let l: SourceLink
            if let have = links[id], have.socketPath == path { l = have; l.name = s.name; l.kind = s.kind }
            else { links[id]?.conn?.hangUp(); l = SourceLink(id: id, name: s.name, kind: s.kind, socketPath: path); links[id] = l }
            if l.conn == nil, !l.connecting, Date() >= l.retryAt { connect(l) }
        }
        if found.keys.sorted() != oldFound { changed?() }
    }

    private func connect(_ l: SourceLink) {
        l.connecting = true
        DispatchQueue.global(qos: .utility).async { [self] in
            var conn: LineConnection?
            var problem: String?
            if let fd = UnixSocket.connect(l.socketPath) {
                if Trust.peer(of: fd, among: sourceApps) != nil { conn = LineConnection(fd: fd) }
                else {
                    problem = Trust.strict ? "Not one of the Goob apps signed by this developer" : "GoobBar isn't signed by a developer"
                    close(fd)
                }
            }
            DispatchQueue.main.async {
                l.connecting = false
                self.problems[l.id] = problem
                guard let conn, self.links[l.id] === l else { self.backOff(l); return }
                l.conn = conn
                l.lastHeard = Date()
                conn.start({ m in self.handle(l, m) }, ended: { self.ended(l) })
                self.send(l, ["type": "hello", "protocols": [1], "consumer": ["id": "dev.goob.bar", "name": "GoobBar"]]) { r in
                    guard r.str("type") == "welcome" else { self.problems[l.id] = r.str("message").map { capped($0, 200) }; l.conn?.hangUp(); return }
                    // the source must be the one its descriptor names (the user's switch is keyed by that id)
                    let said = r.obj("source")?.str("id")
                    guard said == l.id else {
                        self.problems[l.id] = "Calls itself \(capped(said ?? "nothing", 128)), not \(l.id)"
                        NSLog("GoobBar: source %@ said its id is %@; disconnected", l.id, said ?? "(none)")
                        l.conn?.hangUp(); return
                    }
                    l.capabilities = ((r.list("capabilities") as? [String]) ?? []).prefix(64).map { capped($0, 40) }
                    if let src = r.obj("source") { l.name = capped(src.str("name") ?? l.name, 100); l.kind = capped(src.str("kind") ?? l.kind, 40) }
                    l.welcomed = true
                    l.attempts = 0
                    let topics = ["state"] + ["queue", "lyrics"].filter { l.capabilities.contains($0) }
                    self.send(l, ["type": "subscribe", "topics": topics])
                    self.publishers()
                }
            }
        }
    }

    /// The contract's back-off: 1 s, 2 s, 5 s, then every 10 s.
    private func backOff(_ l: SourceLink) {
        let delays: [Double] = [1, 2, 5, 10]
        l.retryAt = Date().addingTimeInterval(delays[min(l.attempts, delays.count - 1)])
        l.attempts += 1
    }

    private func ended(_ l: SourceLink) {
        let was = l.welcomed
        l.conn = nil; l.welcomed = false; l.last = [:]; l.pingOut = nil
        for (_, w) in l.waiting { w.timer.cancel(); w.reply(["type": "error", "code": "busy", "message": "The source went away"]) }
        l.waiting = [:]
        backOff(l)
        if links[l.id] === l, !cfg.sourcesOn.contains(l.id) || found[l.id] == nil { links[l.id] = nil }
        if was { publishers() }
    }

    private func handle(_ l: SourceLink, _ m: JSON) {
        l.lastHeard = Date(); l.pingOut = nil
        if let re = (m["re"] as? NSNumber)?.intValue {
            if let w = l.waiting.removeValue(forKey: re) { w.timer.cancel(); l.timeoutsInRow = 0; w.reply(m) }
            return                                         // a late reply: ignored
        }
        guard l.welcomed, let type = m.str("type"), ["state", "queue", "lyrics"].contains(type) else { return }
        received(l, m)
    }

    /// A `state`, `queue` or `lyrics` from a source (an event, or the reply to `getState`): cleaned, kept, passed on.
    private func received(_ l: SourceLink, _ raw: JSON) {
        let m = SourceCleaner.message(raw)
        guard let type = m.str("type") else { return }
        if type == "queue", let old = l.last["queue"]?.num("revision"), let new = m.num("revision"), new < old { return }
        l.last[type] = m
        broadcast(["type": "topic", "topic": "media", "from": l.id, "msg": m])
    }

    /// The contract's reply times, plus one second.
    private func timeout(for type: String) -> Double {
        switch type { case "getArtwork": return 11; case "playItems": return 16; default: return 6 }
    }

    private func send(_ l: SourceLink, _ m: JSON, _ reply: @escaping (JSON) -> Void = { _ in }) {
        guard let c = l.conn else { reply(["type": "error", "code": "busy", "message": "Not connected"]); return }
        let id = l.nextId; l.nextId += 1
        var body = m; body["id"] = id
        let t = DispatchWorkItem { [weak self, weak l] in
            guard let l, let w = l.waiting.removeValue(forKey: id) else { return }
            w.reply(["type": "error", "code": "busy", "message": "The source didn't answer in time"])
            l.timeoutsInRow += 1
            if l.timeoutsInRow >= 3 { l.timeoutsInRow = 0; l.conn?.hangUp() }
            _ = self
        }
        l.waiting[id] = (reply, t)
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout(for: m.str("type") ?? ""), execute: t)
        c.send(body)
    }

    /// A `ping` after 30 s without a message; no answer within 5 s ends the connection.
    private func keepAlive() {
        for l in links.values where l.welcomed {
            if let p = l.pingOut, Date().timeIntervalSince(p) > 5 { l.conn?.hangUp(); continue }
            if l.pingOut == nil, Date().timeIntervalSince(l.lastHeard) > 30 {
                l.pingOut = Date()
                send(l, ["type": "ping"])
            }
        }
    }

    // MARK: towards the plugins

    private func subscribers() -> [PluginSession] { PluginHost.shared.sessions.filter { $0.greeted && $0.topics.contains("media") } }

    private func broadcast(_ m: JSON) { for s in subscribers() { s.conn.send(m) } }

    private func publisherList() -> JSON {
        ["type": "publishers", "topic": "media",
         "publishers": links.values.filter(\.welcomed).sorted { $0.id < $1.id }.map(\.publisher)]
    }

    private func publishers() { broadcast(publisherList()); changed?() }

    /// A new subscriber gets the publishers and the last of everything they said.
    func snapshot(to s: PluginSession) {
        s.conn.send(publisherList())
        for l in links.values where l.welcomed {
            for t in ["state", "queue", "lyrics"] { if let m = l.last[t] { s.conn.send(["type": "topic", "topic": "media", "from": l.id, "msg": m]) } }
        }
    }

    /// A plugin's request to one source; `reply` gets the source's reply (its `re` taken out) or an error.
    func request(to id: String, _ msg: JSON, _ reply: @escaping (JSON) -> Void) {
        guard let l = links[id], l.welcomed else { reply(["type": "error", "code": "notFound", "message": "That source isn't connected"]); return }
        var m = msg; m["id"] = nil; m["re"] = nil
        send(l, m) { r in var r = SourceCleaner.message(r); r["re"] = nil; reply(r) }
    }
}
