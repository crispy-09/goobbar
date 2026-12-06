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

    /// The topics the host subscribed to at this source.
    var subscribed: [String] = []
    var publisher: JSON { ["id": id, "name": name, "kind": kind, "connected": welcomed, "capabilities": capabilities] }
}

final class MediaBridge {
    static let shared = MediaBridge()
    private(set) var links: [String: SourceLink] = [:]
    /// Descriptors seen but not usable, for the menu (id → why).
    private(set) var problems: [String: String] = [:]
    var changed: (() -> Void)?
    private var folder: URL?
    /// Why no source can be used at all (an ad hoc copy, no usable runtime folder), for the menu.
    private(set) var folderProblem: String?
    /// The protocol versions GoobBar speaks.
    static let protocols = [1]
    /// Sources that refused `hello` with `protocol`: not tried again until their descriptor changes (id → descriptor).
    private var protocolRefused: [String: Data] = [:]

    func start() {
        let f = GoobRuntime.folderOrProblem()
        folder = f.url
        folderProblem = f.problem
        if let p = f.problem { NSLog("GoobBar: no media sources: %@", p) }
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
        guard let folder else {
            // keep trying: the folder can become usable (fixed permissions) while GoobBar runs
            let f = GoobRuntime.folderOrProblem()
            if f.problem != folderProblem { folderProblem = f.problem; changed?() }
            if let u = f.url { self.folder = u; scan() }
            return
        }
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
            guard UnixSocket.address(path) != nil else {
                problems[id] = "Can't be reached: the path to the Goob runtime folder is too long (a user name over 29 bytes)"
                continue
            }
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
        let name = l.name, path = l.socketPath               // read here, on the main thread
        DispatchQueue.global(qos: .utility).async { [self] in
            var conn: LineConnection?
            var problem: String?
            var signer: String?
            if let fd = UnixSocket.connect(path) {
                if let who = Trust.peer(of: fd, among: sourceApps) { conn = Self.sourceConnection(fd); signer = who.identifier }
                else {
                    if !Trust.strict { problem = "GoobBar isn't signed by a developer" }
                    else if Trust.updatedWhileRunning(fd, among: sourceApps) != nil { problem = "\(name) was updated while it was running; quit and reopen it" }
                    else { problem = "Not one of the Goob apps signed by this developer" }
                    close(fd)
                }
            } else {
                problem = "Not answering"                       // descriptor there, socket refused: tried again later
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
                        if r.str("code") == "protocol" {
                            self.protocolRefused[l.id] = l.descriptor                                  // until the descriptor changes
                            // which side needs updating, from the versions the source says it speaks
                            let theirs = (r.list("supported") ?? []).compactMap { ($0 as? NSNumber)?.intValue }
                            refuse((theirs.max() ?? 0) > Self.protocols.max()! ? "GoobBar needs updating to use \(l.name)" : "\(l.name) needs updating")
                            return
                        }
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
                    l.subscribed = self.topics(for: l)
                    self.send(l, ["type": "subscribe", "topics": l.subscribed])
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
        guard l.welcomed, let type = m.str("type"), ["state", "queue", "lyrics", "levels"].contains(type) else { return }
        if type == "levels" {
            guard m.list("bands") != nil else { return }
            // not kept (it is stale in a moment), and only for plugins that asked for `media.levels`
            for s in PluginHost.shared.sessions where s.greeted && s.topics.contains("media.levels") {
                s.conn.sendLatest("media/\(l.id)/levels", ["type": "topic", "topic": "media", "from": l.id, "msg": m])
            }
            return
        }
        received(l, m)
    }

    /// A `state`, `queue` or `lyrics` from a source (an event, or the reply to `getState`): cleaned, kept, passed on.
    private func received(_ l: SourceLink, _ m: JSON) {
        guard let type = m.str("type") else { return }
        if type == "queue", let old = l.last["queue"]?.num("revision"), let new = m.num("revision"), new < old { return }
        l.last[type] = m
        // to each plugin, only the latest of each kind waits to be written: a plugin that reads slowly (or a
        // source that sends too much) can't build a backlog
        for s in subscribers() { s.conn.sendLatest("media/\(l.id)/\(type)", ["type": "topic", "topic": "media", "from": l.id, "msg": m]) }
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

    /// What the host subscribes to at a source: `state`, `queue` and `lyrics` as far as its capabilities go, and
    /// `levels` (the contract's "Sound levels") only while some plugin reads `media.levels`, so a
    /// source works out sound levels only while something shows them.
    private func topics(for l: SourceLink) -> [String] {
        var t = ["state"] + ["queue", "lyrics"].filter { l.capabilities.contains($0) }
        let wanted = PluginHost.shared.sessions.contains { $0.greeted && $0.topics.contains("media.levels") }
        if wanted && l.capabilities.contains("levels") { t.append("levels") }
        return t
    }
    /// A plugin started or stopped reading `media.levels`: subscribe again where that changes what is asked for.
    func levelsInterestChanged() {
        for l in links.values where l.welcomed {
            let t = topics(for: l)
            if t != l.subscribed { l.subscribed = t; send(l, ["type": "subscribe", "topics": t]) }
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
            for t in ["state", "queue", "lyrics"] { if let m = l.last[t] { s.conn.sendLatest("media/\(l.id)/\(t)", ["type": "topic", "topic": "media", "from": l.id, "msg": m]) } }
        }
    }

    /// A plugin's request to one source; `reply` gets the source's reply (its `re` taken out) or an error.
    func request(to id: String, _ msg: JSON, _ reply: @escaping (JSON) -> Void) {
        guard let l = links[id], l.welcomed else { reply(["type": "error", "code": "notFound", "message": "That source isn't connected"]); return }
        var m = msg; m["id"] = nil; m["re"] = nil
        // artwork: from the host's cache when it has it, and one request to the source for any number of askers
        if m.str("type") == "getArtwork", let art = m.str("artworkId") {
            let key = "\(id)\n\(art)\n\(m.num("maxSize").map { String(Int($0)) } ?? "")"
            if let hit = artCache[key] { artCache[key]?.used = Date(); reply(hit.reply); return }
            if artWaiting[key] != nil { artWaiting[key]!.append(reply); return }
            artWaiting[key] = [reply]
            send(l, m) { [weak self] r in
                var r = r; r["re"] = nil; r["timedOut"] = nil
                guard let self else { return }
                if r.str("type") == "artwork", let d = r.str("data") { self.cacheArt(key, r, d.utf8.count) }
                for w in self.artWaiting.removeValue(forKey: key) ?? [] { w(r) }
            }
            return
        }
        send(l, m) { r in var r = r; r["re"] = nil; r["timedOut"] = nil; reply(r) }
    }

    // artwork replies, 8 MB of them, least recently used out first
    private var artCache: [String: (reply: JSON, bytes: Int, used: Date)] = [:]
    private var artWaiting: [String: [(JSON) -> Void]] = [:]
    private func cacheArt(_ key: String, _ r: JSON, _ bytes: Int) {
        guard bytes <= 1 << 20 else { return }
        artCache[key] = (r, bytes, Date())
        var total = artCache.values.reduce(0) { $0 + $1.bytes }
        while total > 8 << 20, let old = artCache.min(by: { $0.value.used < $1.value.used }) { total -= old.value.bytes; artCache[old.key] = nil }
    }

    /// A connection to a source, with what protects the host from it on the reading thread: everything is
    /// cleaned there (SourceCleaner); `state`, `queue` and `lyrics` events are coalesced to the latest of each
    /// (at most 10 states and one of each of the others a second reach the main thread); other messages queue up to
    /// 64 at a time, then reading pauses; past 400 messages or 8 MB a second lines are dropped unread, and 10 s of
    /// that ends the connection.
    static func sourceConnection(_ fd: Int32) -> LineConnection {
        let c = LineConnection(fd: fd)
        c.transform = SourceCleaner.message
        c.coalesce = { m in
            guard m["re"] == nil, let t = m.str("type"), ["state", "queue", "lyrics", "levels"].contains(t) else { return nil }
            return (t, t == "state" ? 0.1 : t == "levels" ? 1.0 / 30 : 1)
        }
        c.rateLimit = .init(perSecond: 400, burst: 800, bytesPerSecond: 8_388_608, byteBurst: 16_777_216, disconnectAfter: 10)
        c.backlog = 64
        return c
    }
}
