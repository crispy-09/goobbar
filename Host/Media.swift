// Media.swift: the host as a consumer of GoobKit's media source contract, carrying what the sources say to the
// plugins subscribed to the `media` topic (docs/plugin-protocol.md, "The media topic").
//
// Discovery is a rescan of the Goob runtime folder every 2 s (the contract allows that instead of FSEvents). A
// descriptor counts only when it follows the contract to the letter: named `<key>.json` after its id's key, socket
// `<key>.sock`, `protocols` a list, a valid id that is known (equal to or below an identifier on `sourceApps`).
// Trust: same user (check 1); the source's running code is one of `sourceApps`, signed by the host's own team
// (check 2); at `welcome`, the source calls itself by its descriptor's id, and that id is its signing identifier or
// below it (check 3).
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
    /// The signing identifier check 2 matched, for check 3.
    var signer: String?
    /// The descriptor as last read (to notice when it changes).
    var descriptor = Data()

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
    /// The protocol versions GoobBar speaks.
    static let protocols = [1]
    /// Sources that refused `hello` with `protocol`: not tried again until their descriptor changes (id → descriptor).
    private var protocolRefused: [String: Data] = [:]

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
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        var seen: [String: (name: String, kind: String, socket: String, protocols: [Int], data: Data)] = [:]
        for f in files where f.pathExtension == "json" {
            let base = f.deletingPathExtension().lastPathComponent
            guard let size = (try? f.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size <= 64 * 1024,
                  let d = try? Data(contentsOf: f), d.count <= 64 * 1024,
                  let j = try? JSONSerialization.jsonObject(with: d) as? JSON,
                  j.str("contract") == "goob.media-source", let id = j.str("id"), GoobRuntime.validId(id),
                  GoobRuntime.key(id) == base, j.str("socket") == base + ".sock",
                  GoobRuntime.fits(id, sourceApps),                         // only known sources in protocol 1
                  let list = j["protocols"] as? [Any], !list.isEmpty else { continue }
            let protos = list.compactMap { v -> Int? in
                guard let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite,
                      n.doubleValue >= 1, n.doubleValue == n.doubleValue.rounded(), n.doubleValue < 1e6 else { return nil }
                return n.intValue
            }
            guard protos.count == list.count else { continue }               // not a list of positive whole numbers
            seen[id] = (capped(j.str("name") ?? id, 100), capped(j.str("kind") ?? "", 40), base + ".sock", protos, d)
        }
        let oldFound = found.keys.sorted()
        found = seen.mapValues { ($0.name, $0.kind) }
        for id in problems.keys where seen[id] == nil { problems[id] = nil }      // its descriptor is gone
        for (id, s) in seen where Set(s.protocols).isDisjoint(with: Self.protocols) {
            // listed, not connected, with which side needs updating
            problems[id] = s.protocols.max()! > Self.protocols.max()! ? "GoobBar needs updating to use \(s.name)" : "\(s.name) needs updating"
        }
        for id in protocolRefused.keys where seen[id]?.data != protocolRefused[id] { protocolRefused[id] = nil }
        // gone, switched off, or not to be connected: disconnect
        for (id, l) in links where seen[id] == nil || !cfg.sourceOn(id) || Set(seen[id]!.protocols).isDisjoint(with: Self.protocols) {
            l.conn?.hangUp()
            if l.conn == nil { links[id] = nil }
        }
        for (id, s) in seen where cfg.sourceOn(id) && !Set(s.protocols).isDisjoint(with: Self.protocols) && protocolRefused[id] == nil {
            let path = folder.appendingPathComponent(s.socket).path
            let l: SourceLink
            if let have = links[id], have.socketPath == path { l = have; l.name = s.name; l.kind = s.kind }
            else { links[id]?.conn?.hangUp(); l = SourceLink(id: id, name: s.name, kind: s.kind, socketPath: path); links[id] = l }
            if l.descriptor != s.data { l.descriptor = s.data; l.retryAt = .distantPast }   // a new descriptor: try at once
            if l.conn == nil, !l.connecting, Date() >= l.retryAt { connect(l) }
        }
        if found.keys.sorted() != oldFound { changed?() }
    }

    private func connect(_ l: SourceLink) {
        l.connecting = true
        DispatchQueue.global(qos: .utility).async { [self] in
            var conn: LineConnection?
            var problem: String?
            var signer: String?
            if let fd = UnixSocket.connect(l.socketPath) {
                if let who = Trust.peer(of: fd, among: sourceApps) { conn = LineConnection(fd: fd); signer = who.identifier }
                else {
                    if !Trust.strict { problem = "GoobBar isn't signed by a developer" }
                    else if Trust.updatedWhileRunning(fd, among: sourceApps) != nil { problem = "\(l.name) was updated while it was running; quit and reopen it" }
                    else { problem = "Not one of the Goob apps signed by this developer" }
                    close(fd)
                }
            }
            DispatchQueue.main.async {
                l.connecting = false
                self.problems[l.id] = problem
                guard let conn, self.links[l.id] === l else { self.backOff(l); return }
                l.conn = conn
                l.signer = signer
                l.lastHeard = Date()
                conn.start({ m in self.handle(l, m) }, ended: { self.ended(l) })
                self.send(l, ["type": "hello", "protocols": Self.protocols, "consumer": ["id": "dev.goob.bar", "name": "GoobBar"]]) { r in
                    func refuse(_ why: String) {
                        self.problems[l.id] = why
                        NSLog("GoobBar: source %@ refused: %@", l.id, why)
                        l.conn?.hangUp()
                    }
                    guard r.str("type") == "welcome" else {
                        if r.str("code") == "protocol" { self.protocolRefused[l.id] = l.descriptor }   // until the descriptor changes
                        refuse(r.str("message").map { capped($0, 200) } ?? "Refused the connection"); return
                    }
                    guard let v = r.num("protocol"), Self.protocols.contains(Int(exactly: v) ?? -1) else {
                        refuse("Chose a protocol GoobBar doesn't speak"); return
                    }
                    // check 3: the source is the one its descriptor names, and its id fits its signing identifier
                    let said = r.obj("source")?.str("id")
                    guard said == l.id else { refuse("Calls itself \(capped(said ?? "nothing", 128)), not \(l.id)"); return }
                    guard let signer = l.signer, GoobRuntime.fits(l.id, [signer]) else { refuse("\(l.name) doesn't match its signature"); return }
                    self.problems[l.id] = nil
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
        if links[l.id] === l, !cfg.sourceOn(l.id) || found[l.id] == nil { links[l.id] = nil }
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
            w.reply(["type": "error", "code": "busy", "message": "The source didn't answer in time", "timedOut": true])
            l.timeoutsInRow += 1
            if l.timeoutsInRow >= 3 { l.timeoutsInRow = 0; l.conn?.hangUp() }
            _ = self
        }
        l.waiting[id] = (reply, t)
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout(for: m.str("type") ?? ""), execute: t)
        c.send(body)
    }

    /// A `ping` after 30 s without any message; a ping that times out (6 s) closes the connection at once.
    private func keepAlive() {
        for l in links.values where l.welcomed && l.pingOut == nil && Date().timeIntervalSince(l.lastHeard) > 30 {
            l.pingOut = Date()
            send(l, ["type": "ping"]) { [weak l] r in
                l?.pingOut = nil
                if r.bool("timedOut") == true { l?.conn?.hangUp() }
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
        send(l, m) { r in var r = SourceCleaner.message(r); r["re"] = nil; r["timedOut"] = nil; reply(r) }
    }
}
