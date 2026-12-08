// GoobProbe: a test plugin for GoobBar. A development tool, never shipped. Two uses:
//
//   GoobProbe trust [--pin TEAMID | --pin-cert SHA1]
//     A well-behaved plugin written with the Swift SDK, for the third-party path: it prints what the host tells
//     it (refused and why, welcome and its grants, grant changes), draws "probe" in a small region, and once it
//     has `toast` or `topic:media` uses them. Build it ad hoc (build.sh does: build/GoobProbe, identifier
//     dev.goob.probe) to play a plugin from another developer. --pin sets the Team ID the host must have, as a
//     fork of GoobBar would (a wrong one: the probe never connects); --pin-cert the certificate's SHA-1 instead.
//
//   GoobProbe banner [normal|high] [seconds] [ask]
//     A plugin without a region that takes the whole bar over for [seconds] (as a notification banner would),
//     optionally asks for a reply, and releases the bar after half the time.
//
//   GoobProbe abuse fastpath|fdflood|takeover|ask
//     The review's attacks, each printing PASS or FAIL lines (Tools/check.sh runs them against a second host):
//     a fast-path buffer truncated, lied about and rewritten during the copy, plus a frame flood; descriptors
//     flooded with SCM_RIGHTS; a takeover held for ever, at high priority, and after it ended; questions asked
//     over and over.
//
//   GoobProbe signer
//     The trust mode tests (Tools/Probe/Signer.swift): requirement strings and mode selection, PASS/FAIL per line;
//     then this copy's own trust mode and the runtime folder it would use.
//
//   GoobProbe leave
//     A region whose item `x` is dropped (on a tap on `y`) while `y` glides into its place: for the check that a
//     touch there reaches `y`, not the item fading out.
//
//   GoobProbe hostile <case> [seconds]
//     Speaks the protocol by hand (raw lines, so it can send what JSONSerialization won't) and sends what a broken
//     or hostile plugin might. Cases:
//       numbers   clocks at 1e300, -1e400 (parsed as -inf), huge sizes, gaps and widths
//       overdraw  a region that tries to draw over its neighbours (giant symbol, negative gap and width)
//       items     64 groups of 64 items
//       text      one 900 KB text item
//       runs      20,000 timed runs on a moving clock
//       depth     groups nested 200 deep (400 JSON levels; past about 512 the JSON parser itself refuses the line)
//       flood     `update` messages as fast as the socket takes them, for [seconds] (default 10)
//       zerogroup a group of width 0 holding items (its inset would be CGRect.null)
//       bomb      forty 20000 × 20000 PNGs of about 48 KB each (a decompression bomb), four a second, each shown
//       artwork   200 `getArtwork` topic requests a second to the test source, for [seconds]
//       all       each of the above but bomb and artwork in turn
//
//   GoobProbe connflood [seconds] [per-second]
//     Opens connections to GoobBar's socket as fast as it can (or per-second of them), each closed after 1 s, for
//     [seconds] (default 10), and says how many were accepted and how many the host closed at once. Needs no
//     signature (it plays an unsigned script).
//     It needs to be admitted: build.sh signs a copy as dev.goob.bar.visualizer with the team's identity
//     (build/GoobProbeFirstParty), a first-party id that nothing else uses yet.
//
//   GoobProbe consumer <case>
//     Plays a media source consumer against the test source (dev.goob.testsource), to check the source side of the
//     media source contract. It must be signed as a consumer the source allows (build.sh: build/GoobProbeConsumer,
//     identifier dev.goob.bar with the App Group entitlement). Cases:
//       noprotocols   hello without `protocols`         (expect invalid, closed)
//       noconsumer    hello without `consumer`          (expect invalid, closed)
//       wrongid       consumer.id another allowed app's (expect denied, closed)
//       queue         a proper hello, then getQueue pages, playQueueItem (right; stale for another id; stale past the end), playItems
//
// Output goes to stdout, one line per event, with the time in ms.
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)
signal(SIGPIPE, SIG_IGN)
func say(_ s: String) { print(String(format: "%.0f ", Date().timeIntervalSince1970 * 1000) + s) }
let args = CommandLine.arguments
let mode = args.count > 1 ? args[1] : "trust"

// MARK: - trust: an ordinary plugin built with the SDK

func runTrust() {
    let p = GoobBarPlugin(id: ProcessInfo.processInfo.environment["GOOBPROBE_ID"] ?? (Trust.own?.identifier ?? "dev.goob.probe"),
                          name: "Probe", version: "1")
    p.region = ["min": 100, "ideal": 160, "max": 160, "priority": 10]
    // two settings of its own, for the settings window's plugin page
    p.settings = [["key": "grants", "title": "Show Its Permissions", "kind": "switch", "default": true],
                  ["key": "symbol", "title": "Symbol", "kind": "choice", "default": "ladybug",
                   "options": [["value": "ladybug", "title": "Ladybug"], ["value": "star", "title": "Star"]]]]
    p.onSettings = { v in say("settings: \(v.keys.sorted().map { "\($0)=\(v[$0]!)" }.joined(separator: " "))") }
    if let i = args.firstIndex(of: "--pin"), i + 1 < args.count { GoobBarPlugin.hostTeam = args[i + 1] }   // as a fork would
    if let i = args.firstIndex(of: "--pin-cert"), i + 1 < args.count { GoobBarPlugin.hostTeam = nil; GoobBarPlugin.hostCertificate = args[i + 1] }
    say("own signature: identifier \(Trust.own?.identifier ?? "?") team \(Trust.own?.team ?? "none") trust mode \(Trust.signer.mode)")
    say("host requirement: \(GoobBarPlugin.hostRequirement ?? "none: no host is trusted")")
    func use(_ g: Set<String>) {
        p.render([["kind": "symbol", "id": "s", "name": "ladybug", "size": 14],
                  ["kind": "text", "id": "t", "text": "probe " + g.sorted().joined(separator: " "), "size": 12, "gap": 4]])
        if g.contains("toast") { p.request(["type": "toast", "text": "Probe can show messages", "seconds": 2]) { say("toast reply: \($0.str("type") ?? "?") \($0.str("code") ?? "")") } }
        else { p.request(["type": "toast", "text": "Probe without the grant"]) { say("toast without grant: \($0.str("type") ?? "?") \($0.str("code") ?? "")") } }
        p.request(["type": "subscribe", "topics": g.contains("topic:media") ? ["media"] : []]) { say("subscribe reply: \($0.str("type") ?? "?") \($0.str("code") ?? "")") }
    }
    p.onRefused = { code, msg in say("refused: \(code): \(msg)") }
    p.onWelcome = { g in say("welcome, grants \(g.sorted())"); use(g) }
    p.onGrants = { g in say("grants changed: \(g.sorted())"); use(g) }
    p.onPublishers = { _, list in say("publishers: \(list.compactMap { $0.str("id") })") }
    var topicCount = 0
    p.onTopic = { _, from, msg in
        topicCount += 1
        guard topicCount <= 4 else { return }
        var detail = ""
        switch msg.str("type") {
        case "state":
            let t = msg.obj("track")
            detail = "title \(t?.str("title")?.utf8.count ?? 0) bytes, duration \(t?["duration"] is NSNull ? "null" : t?["duration"] == nil ? "missing" : String(t?.num("duration") ?? -1)), position \(msg.num("position") ?? -1), rate \(msg.num("rate") ?? -1), outputLatency \(msg.num("outputLatency") ?? -1)"
        case "lyrics":
            let lines = msg.objs("lines")
            let longest = lines.map { ($0.str("text") ?? "").utf8.count }.max() ?? 0
            let wordsOK = lines.allSatisfy { l in l["words"] == nil || l.objs("words").compactMap { $0.str("text") }.joined() == l.str("text") }
            let withWords = lines.prefix(2).map { $0["words"] == nil ? "no words" : "\($0.objs("words").count) words" }
            detail = "\(lines.count) lines, longest \(longest) bytes, words add up: \(wordsOK), first two lines: \(withWords), credit \(msg.str("credit")?.utf8.count ?? 0) bytes"
        case "queue":
            detail = "current \(msg["current"] is NSNull ? "null" : msg["current"] == nil ? "missing" : "\(msg["current"]!)"), \(msg.objs("items").count) items"
        default: break
        }
        say("topic from \(from): \(msg.str("type") ?? "?") \(detail)")
    }
    p.onDisconnect = { say("disconnected") }
    p.onSize = { w, shown in say("size \(w) shown \(shown)") }
    p.start()
}

// MARK: - banner: takeover and ask, as a notification plugin would use them

/// `GoobProbe banner [normal|high] [seconds] [ask] [hold] [strip] [noafter] [askontap] [short]`: no region of its own; takes the bar over with a
/// banner, releases it after half the time (with `hold`: never by itself), and with `ask` asks for a reply first.
/// A tap on the banner's text gives the bar back and shows a toast (what GoobLink's plugin does when a notification
/// is opened on the phone); its Clear button only gives the bar back, and its Reply button gives the bar back and asks for a reply.
/// With `strip` it also asks for a button in the host's strip (for GoobBar's own plugins only).
func runBanner() {
    let p = GoobBarPlugin(id: Trust.own?.identifier ?? "dev.goob.probe", name: "Probe Banner", version: "1")
    p.region = nil
    let pri = args.count > 2 ? args[2] : "normal", secs = args.count > 3 ? Double(args[3]) ?? 6 : 6
    // an answer is confirmed with a toast, as GoobLink's plugin does ("Sent")
    // (`noafter`: the ask doesn't name the Reply button, so it waits for the host's Reply even from a first-party probe)
    // (`short`: asks for 2 s, which the host holds for its least, 10 s; the SDK waits as long)
    func ask() { p.ask(prompt: "Reply to the probe", placeholder: "Message", seconds: args.contains("short") ? 2 : 120, after: args.contains("noafter") ? nil : "reply") { t in say("answer: \(t.map { "\($0.utf8.count) bytes" } ?? "none")"); if t != nil { p.toast("Sent", symbol: "checkmark", seconds: 2) } } }
    p.onWelcome = { g in
        say("welcome, grants \(g.sorted())")
        p.render([["kind": "symbol", "id": "s", "name": "bell.fill", "size": 14],
                  ["kind": "text", "id": "t", "text": "Probe banner (\(pri))", "size": 15, "gap": 6, "width": "flex", "gestures": ["tap"]],
                  ["kind": "button", "id": "reply", "title": "Reply", "style": "pill"],
                  ["kind": "button", "id": "clear", "title": "Clear", "style": "pill"]])
        if args.contains("strip") {
            p.request(["type": "stripButtons", "items": [["id": "probe", "symbol": "ladybug"]]]) { say("stripButtons: \($0.str("type") ?? "?") \($0.str("code") ?? "")") }
        }
        p.takeover(seconds: secs, priority: pri) { ok in
            say("takeover \(pri): \(ok)")
            guard ok else { return }
            if args.contains("ask") { ask() }
            if !args.contains("hold") { DispatchQueue.main.asyncAfter(deadline: .now() + secs / 2) { say("releasing"); p.release() } }
        }
    }
    p.onGesture = { item, kind, _ in
        guard item == "t", kind == "tap" else { return }
        // `askontap`: a tap on the text asks, naming the Reply button (which wasn't the item touched)
        if args.contains("askontap") { say("tapped, asking"); p.release(); ask(); return }
        say("tapped"); p.release(); p.toast("Opened", symbol: "checkmark", seconds: 2)
    }
    p.onPress = { item in
        if item == "clear" { say("cleared"); p.release() }
        if item == "reply" { say("reply pressed"); p.release(); ask() }      // as GoobLink's plugin does
    }
    p.onTakeoverEnded = { r in say("takeover ended: \(r)") }
    p.onSize = { w, shown in say("size \(w) shown \(shown)") }
    p.onRefused = { c, m in say("refused: \(c): \(m)") }
    p.start()
}

// MARK: - leave: an item dropped while another glides under it

/// `GoobProbe leave`: a region with an item `y` (created first), then `x` placed before it; a tap on `y` drops `x`,
/// and `y` glides back to the left under `x` fading out. A touch there meanwhile must reach `y`.
func runLeave() {
    let p = GoobBarPlugin(id: Trust.own?.identifier ?? "dev.goob.probe", name: "Probe", version: "1")
    p.region = ["min": 300, "ideal": 300, "max": 300, "priority": 90]
    let y: JSON = ["kind": "text", "id": "y", "text": "stays", "width": "flex", "gestures": ["tap"]]
    p.onWelcome = { _ in
        p.render([y])
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            p.render([["kind": "button", "id": "x", "title": "goes", "width": 150], y]); say("READY")
        }
    }
    p.onGesture = { item, kind, _ in if item == "y" && kind == "tap" { p.render([y]); say("x dropped") } }
    p.start()
}

// MARK: - hostile: raw lines

final class Raw {
    let fd: Int32
    let conn: LineConnection
    private let lock = NSLock()
    private(set) var welcomed = false
    var replies: [String: JSON] = [:]
    /// While set, replies are counted by kind (on the main queue) instead of printed.
    var counting = false
    var counts: [String: Int] = [:]
    func report(_ what: String) { DispatchQueue.main.sync { say("\(what): \(counts.sorted { $0.key < $1.key }.map { "\($0.key) ×\($0.value)" }.joined(separator: ", "))"); counts = [:] } }

    init?() {
        let path = ProcessInfo.processInfo.environment["GOOBBAR_SOCKET"] ?? GoobBarPlugin.socketPath
        guard let fd = UnixSocket.connect(path) else { say("can't connect to \(path)"); return nil }
        guard let req = GoobBarPlugin.hostRequirement, Trust.peer(of: fd, satisfies: req) else { say("the listener isn't GoobBar"); close(fd); return nil }
        self.fd = fd
        conn = LineConnection(fd: fd)
        conn.receivesFds = true
    }
    /// Sees every message first (the `abuse` cases).
    var onMessage: ((JSON) -> Void)?

    /// Writes one line exactly as given. False once the host has closed the connection.
    @discardableResult
    func line(_ s: String) -> Bool {
        var d = Data(s.utf8); d.append(0x0A)
        lock.lock(); defer { lock.unlock() }
        var sent = 0
        while sent < d.count {
            let n = d.withUnsafeBytes { write(fd, $0.baseAddress! + sent, d.count - sent) }
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { return false }
            sent += n
        }
        return true
    }
    func json(_ o: JSON) { line(String(data: try! JSONSerialization.data(withJSONObject: o), encoding: .utf8)!) }

    func open(id: String, done: @escaping () -> Void) {
        conn.start(on: .main, { [self] m in
            onMessage?(m)
            if m.str("type") == "welcome" { welcomed = true; say("welcome, grants \((m.list("grants") as? [String]) ?? [])"); done() }
            else if counting {
                let k = m.str("type") == "topicReply" ? "topicReply/" + (m.obj("msg")?.str("type") ?? "?") + "/" + (m.obj("msg")?.str("code") ?? "")
                    : (m.str("type") ?? "?") + "/" + (m.str("code") ?? "") + (m.str("message").map { " " + $0 } ?? "")
                counts[k, default: 0] += 1
            }
            else if m.str("type") == "error" { say("error: \(m.str("code") ?? "") \(m.str("message") ?? "")") }
            else if m.str("type") == "ping", let id = m["id"] { json(["type": "ok", "re": id]) }
        }, ended: { say("the host closed the connection"); exit(0) })
        json(["type": "hello", "id": 1, "protocols": [1], "plugin": ["id": id, "name": "Hostile probe", "version": "1"]])
        json(["type": "declare", "id": 2, "region": ["min": 120, "ideal": 200, "max": 200, "priority": 10]])
    }
}

func render(_ items: String) -> String { "{\"type\":\"render\",\"items\":[\(items)]}" }

func hostileCase(_ c: String, _ r: Raw, seconds: Double) {
    say("case \(c)")
    switch c {
    case "numbers":
        // one region holding every kind with broken numbers, then updates and requests with more; spaced out so
        // the host's 30-a-second coalescing doesn't skip any of them
        let lines = [
            render(#"{"kind":"time","id":"a","clock":{"position":1e300,"positionAt":1e300,"rate":1e300,"duration":1e300}},"# +
                   #"{"kind":"time","id":"b","show":"remaining","clock":{"position":-1e400,"positionAt":-1e400,"rate":-1e400,"duration":-1e400}},"# +
                   #"{"kind":"text","id":"c","text":"x","size":1e300,"alpha":-1e400,"gap":-1e300,"width":1e300,"clock":{"position":1e300,"rate":1e300},"runs":[{"text":"x","t":1e300}]},"# +
                   #"{"kind":"progress","id":"d","style":"bar","value":1e300,"clock":{"position":5,"duration":-1e400,"rate":1e300}},"# +
                   #"{"kind":"image","id":"e","size":1e300,"corner":-1e400},{"kind":"time","id":"f","clock":{"position":1e300}}"#),
            #"{"type":"update","items":[{"id":"a","clock":{"position":9e307,"rate":9e307}},{"id":"f","clock":{"position":1.7976931348623157e308,"rate":-1e400}}]}"#,
            #"{"type":"update","items":[{"id":"c","gap":-1e400,"width":-1e300,"size":-1e300}]}"#,
            #"{"type":"declare","id":3,"region":{"min":-1e400,"ideal":1e300,"max":1e300,"priority":-1e400}}"#,
            #"{"type":"toast","id":4,"text":"x","seconds":1e300}"#,
            #"{"type":"hello","id":1e300,"protocols":[1e300,-1e400]}"#,
            #"{"type":"topicRequest","id":5,"topic":"media","to":"dev.goob.testsource","msg":{"type":"seek","position":-1e400}}"#,
        ]
        for l in lines { r.line(l); Thread.sleep(forTimeInterval: 0.6) }
    case "overdraw":
        r.line(render(##"{"kind":"symbol","id":"big","name":"circle.fill","size":400,"color":"#ff2020","gap":-500},"## +
                      #"{"kind":"button","id":"btn","symbol":"square.fill","size":300,"gap":-300,"width":-1000},"# +
                      #"{"kind":"text","id":"wide","text":"OVERDRAW OVERDRAW OVERDRAW OVERDRAW OVERDRAW","width":-2000,"gap":-800},"# +
                      ##"{"kind":"group","id":"g","style":"pill","gap":-400,"width":3000,"items":[{"kind":"symbol","id":"gs","name":"star.fill","size":200,"color":"#20ff20"}]}"##))
    case "items":
        let inner = (0..<64).map { "{\"kind\":\"text\",\"id\":\"t\($0)\",\"text\":\"\($0)\"}" }.joined(separator: ",")
        let groups = (0..<64).map { "{\"kind\":\"group\",\"id\":\"g\($0)\",\"items\":[\(inner)]}" }.joined(separator: ",")
        r.line(render(groups))
    case "text":
        r.line(render("{\"kind\":\"text\",\"id\":\"big\",\"text\":\"\(String(repeating: "x", count: 900_000))\"}"))
    case "runs":
        let at = Int(Date().timeIntervalSince1970 * 1000)
        let runs = (0..<20_000).map { "{\"text\":\"w\",\"t\":\(Double($0) * 0.05)}" }.joined(separator: ",")
        r.line(render("{\"kind\":\"text\",\"id\":\"runs\",\"clock\":{\"position\":0,\"positionAt\":\(at),\"rate\":1,\"duration\":2000},\"runs\":[\(runs)]}"))
    case "depth":
        var g = "{\"kind\":\"text\",\"id\":\"leaf\",\"text\":\"deep\"}"
        for i in 0..<200 { g = "{\"kind\":\"group\",\"id\":\"d\(i)\",\"items\":[\(g)]}" }
        r.line(render(g))
    case "flood":
        r.line(render(#"{"kind":"text","id":"n","text":"0"}"#))
        let end = Date().addingTimeInterval(seconds)
        var n = 0
        while Date() < end {
            guard r.line("{\"type\":\"update\",\"items\":[{\"id\":\"n\",\"text\":\"\(n)\"}]}") else { say("flood: the host stopped reading after \(n) messages"); return }
            n += 1
        }
        say("flood: sent \(n) messages in \(seconds) s")
    case "zerogroup":
        r.line(render(#"{"kind":"group","id":"z","width":0,"items":[{"kind":"text","id":"zt","text":"inside"},{"kind":"symbol","id":"zs","name":"star.fill"}]}"#))
    case "bomb":
        let png = bombPNG(side: 20000)
        say("bomb: a \(png.count)-byte PNG of 20000 × 20000 pixels")
        let b64 = png.base64EncodedString()
        DispatchQueue.main.sync { r.counting = true }
        for i in 0..<40 {
            r.line("{\"type\":\"putImage\",\"id\":\(100 + i),\"imageId\":\"bomb\(i)\",\"mime\":\"image/png\",\"data\":\"\(b64)\"}")
            r.line(render("{\"kind\":\"image\",\"id\":\"img\",\"imageId\":\"bomb\(i)\",\"size\":26}"))
            Thread.sleep(forTimeInterval: 0.25)
        }
        Thread.sleep(forTimeInterval: 2)
        r.report("bomb replies")
    case "artwork":
        DispatchQueue.main.sync { r.counting = true }
        let end = Date().addingTimeInterval(seconds)
        var n = 0
        while Date() < end {
            r.line("{\"type\":\"topicRequest\",\"id\":\(1000 + n),\"topic\":\"media\",\"to\":\"dev.goob.testsource\",\"msg\":{\"type\":\"getArtwork\",\"artworkId\":\"art-\(n % 3 + 1)\",\"maxSize\":600}}")
            n += 1
            Thread.sleep(forTimeInterval: 0.005)
        }
        Thread.sleep(forTimeInterval: 3)
        r.report("artwork: \(n) requests sent; replies")
    default: say("unknown case \(c)")
    }
}

/// A PNG of side × side pixels, 1 bit, all zero: tiny compressed, side² / 8 bytes once decoded (more as RGBA).
func bombPNG(side: Int) -> Data {
    var crcTable = [UInt32](repeating: 0, count: 256)
    for n in 0..<256 { var c = UInt32(n); for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1 }; crcTable[n] = c }
    func crc(_ d: Data) -> UInt32 { var c: UInt32 = 0xFFFFFFFF; for b in d { c = crcTable[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }; return c ^ 0xFFFFFFFF }
    func be(_ v: UInt32) -> Data { Data([UInt8(v >> 24), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)]) }
    func chunk(_ type: String, _ body: Data) -> Data { let td = Data(type.utf8) + body; return be(UInt32(body.count)) + td + be(crc(td)) }
    let row = 1 + (side + 7) / 8
    let raw = Data(count: row * side)                          // filter byte 0 and zero pixels, every row
    // adler-32 of all zeros: a stays 1, b grows by 1 a byte
    let adler = UInt32(UInt64(raw.count) % 65521) << 16 | 1
    let deflated = ((try? (raw as NSData).compressed(using: .zlib)) as Data?) ?? Data()   // raw deflate
    let z = Data([0x78, 0x9C]) + deflated + be(adler)
    var ihdr = be(UInt32(side)) + be(UInt32(side)); ihdr.append(contentsOf: [1, 0, 0, 0, 0])
    return Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + chunk("IHDR", ihdr) + chunk("IDAT", z) + chunk("IEND", Data())
}

/// Connections as fast as they go (or `rate` a second), each held 1 s and closed.
func connFlood(seconds: Double, rate: Double?) {
    let path = ProcessInfo.processInfo.environment["GOOBBAR_SOCKET"] ?? GoobBarPlugin.socketPath
    let end = Date().addingTimeInterval(seconds)
    var opened = 0, failed = 0, closedAtOnce = 0
    var held: [(Int32, Date)] = []
    while Date() < end {
        if let fd = UnixSocket.connect(path) {
            opened += 1
            held.append((fd, Date()))
        } else { failed += 1 }
        // closed at once by the host: a read returns 0 straight away
        let now = Date()
        held.removeAll { fd, at in
            var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            if poll(&p, 1, 0) > 0 { var c: UInt8 = 0; if read(fd, &c, 1) == 0 { closedAtOnce += 1; close(fd); return true } }
            if now.timeIntervalSince(at) > 1 { close(fd); return true }
            return false
        }
        if let rate { Thread.sleep(forTimeInterval: 1 / rate) }
    }
    for (fd, _) in held { close(fd) }
    say("connflood: \(opened) connected, \(failed) refused (backlog full), \(closedAtOnce) closed by the host within 1 s, in \(seconds) s")
}

func runConsumer(_ c: String) {
    guard let run = GoobRuntime.folder() else { say("no runtime folder (signed with the entitlement?)"); exit(1) }
    let path = run.appendingPathComponent(GoobRuntime.key("dev.goob.testsource") + ".sock").path
    guard let fd = UnixSocket.connect(path) else { say("can't connect to \(path)"); exit(1) }
    guard Trust.peer(of: fd, among: ["dev.goob.testsource"]) != nil else { say("not the test source"); exit(1) }
    let conn = LineConnection(fd: fd)
    var waiting: [Int: (JSON) -> Void] = [:]
    var next = 1
    func req(_ m: JSON, _ then: @escaping (JSON) -> Void = { _ in }) {
        var b = m; b["id"] = next; waiting[next] = then; next += 1; conn.send(b)
    }
    func short(_ r: JSON) -> String {
        var o = r; if var items = o["items"] as? [Any] { o["items"] = "\(items.count) items"; items = [] }
        o["track"] = nil; o["can"] = nil
        return String(data: (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys])) ?? Data(), encoding: .utf8) ?? "?"
    }
    conn.start({ m in
        if let re = (m["re"] as? NSNumber)?.intValue, let cb = waiting.removeValue(forKey: re) { say("reply: \(short(m))"); cb(m) }
        else if m["re"] == nil, m.str("type") == "queue" { say("pushed queue: \(short(m))") }
    }, ended: { say("the source closed the connection"); exit(0) })
    let me = Trust.own?.identifier ?? "?"
    switch c {
    case "noprotocols": req(["type": "hello", "consumer": ["id": me, "name": "Probe"]])
    case "noconsumer": req(["type": "hello", "protocols": [1]])
    case "wrongid": req(["type": "hello", "protocols": [1], "consumer": ["id": "dev.gooblink.mac", "name": "Probe"]])
    case "queue":
        req(["type": "hello", "protocols": [1, 2], "consumer": ["id": me, "name": "Probe"]]) { _ in
            req(["type": "getQueue", "offset": 0, "limit": 5]) { _ in
            req(["type": "getQueue", "offset": 248, "limit": 200]) { q in
                let item = q.objs("items").first?.str("id") ?? ""
                req(["type": "playQueueItem", "index": 248, "itemId": item]) { _ in
                req(["type": "playQueueItem", "index": 248, "itemId": item == "t-1" ? "t-2" : "t-1"]) { _ in
                req(["type": "playQueueItem", "index": 9999, "itemId": item]) { _ in
                req(["type": "subscribe", "topics": ["queue"]]) { _ in
                req(["type": "playItems", "items": [["title": "Unknown Song", "artist": "Nobody"], ["title": "second sample"],
                                                    ["id": "t-3", "title": "renamed"], ["title": "Test Pattern"]],
                     "from": "dev.goob.testsource", "start": 0, "position": 12, "paused": true]) { _ in
                req(["type": "playItems", "items": [["title": "Nothing Like It"]], "start": 0]) { _ in
                req(["type": "getQueue", "offset": 0, "limit": 200]) { _ in
                req(["type": "getState"]) { s in say("state: \(s.str("playback") ?? "?") \(s.obj("track")?.str("title") ?? "?") at \(s.num("position") ?? -1)"); exit(0) }
                } } } } } } } } }
        }
    default: say("unknown case \(c)"); exit(2)
    }
}

if mode == "trust" {
    runTrust()
} else if mode == "abuse" {
    runAbuse(args.count > 2 ? args[2] : "")
} else if mode == "banner" {
    runBanner()
} else if mode == "leave" {
    runLeave()
} else if mode == "connflood" {
    connFlood(seconds: args.count > 2 ? Double(args[2]) ?? 10 : 10, rate: args.count > 3 ? Double(args[3]) : nil)
    exit(0)
} else if mode == "signer" {
    runSignerTests()
} else if mode == "consumer" {
    runConsumer(args.count > 2 ? args[2] : "queue")
} else if mode == "hostile" {
    let c = args.count > 2 ? args[2] : "all"
    let seconds = args.count > 3 ? Double(args[3]) ?? 10 : 10
    guard let r = Raw() else { exit(1) }
    r.open(id: Trust.own?.identifier ?? "dev.goob.probe") {
        DispatchQueue.global().async {
            let cases = c == "all" ? ["numbers", "overdraw", "items", "text", "runs", "depth", "flood"] : [c]
            for k in cases { hostileCase(k, r, seconds: seconds); Thread.sleep(forTimeInterval: 2) }
            say("done; staying connected (Ctrl-C to quit)")
        }
    }
} else {
    print("GoobProbe trust | signer | hostile <case> [seconds] | consumer <case>"); exit(2)
}
RunLoop.main.run()
