// GoobTestSource: a media source (GoobKit's media source contract, protocol 1) that plays back fixed data:
// three made-up songs with a position that advances, synced lyrics with word timings, a queue and generated
// artwork. Nothing makes a sound. It exists so GoobBar's media plugin can be built and tested before GoobMusic.
//
//   GoobTestSource [--paused] [--latency S] [--no-words] [--quiet] [--claim-id ID] [--hostile]
//
// --claim-id names another id in `welcome` than its descriptor has (the host must refuse it); --hostile sends
// out-of-range numbers and over-long text in `state` and `lyrics` (the host must clean them, not crash).
//
// It is a development tool: it isn't shipped inside GoobBar, and the host only knows its identifier in
// development builds.
import AppKit

let sourceId = "dev.goob.testsource"
let consumersAllowed = ["dev.goob.bar", "dev.gooblink.mac"]
let claimedId: String = { if let i = CommandLine.arguments.firstIndex(of: "--claim-id"), i + 1 < CommandLine.arguments.count { return CommandLine.arguments[i + 1] }; return sourceId }()
let hostile = CommandLine.arguments.contains("--hostile")
let args = CommandLine.arguments
let quiet = args.contains("--quiet")
func log(_ s: String) { if !quiet { FileHandle.standardError.write(("testsource: " + s + "\n").data(using: .utf8)!) } }

// MARK: - The fixed data

struct Word { let t: Double; let text: String }
struct Line { let t: Double; let end: Double?; let text: String; let words: [Word] }
struct Track { let id: String; let title: String; let artist: String; let album: String; let duration: Double
               let artId: String; let hue: CGFloat; let lines: [Line] }

/// Lines with word timings spread evenly over each line's sung time.
func lines(_ spec: [(Double, Double?, String)], until end: Double) -> [Line] {
    spec.enumerated().map { i, s in
        let next = i + 1 < spec.count ? spec[i + 1].0 : end
        let sungUntil = s.1 ?? next - 0.3
        let parts = s.2.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        let step = (sungUntil - s.0) / Double(max(1, parts.count))
        let words = parts.enumerated().map { j, w in
            Word(t: ((s.0 + Double(j) * step) * 100).rounded() / 100, text: j < parts.count - 1 ? w + " " : w)
        }
        return Line(t: s.0, end: s.1, text: s.2, words: words)
    }
}

let tracks: [Track] = [
    Track(id: "t-1", title: "Test Pattern", artist: "The Fixtures", album: "Sample Data", duration: 72,
          artId: "art-1", hue: 0.58, lines: lines([
            (2.0, nil, "This is the first line of the test song"),
            (6.5, nil, "Every word lights up when it is sung"),
            (11.0, nil, "The position moves on by itself"),
            (15.5, 19.0, "and then there is a short break"),
            (24.0, nil, "after the break the words come back"),
            (28.5, nil, "a longer line that goes on and on to see what happens when the text is wider than the space on the bar"),
            (36.0, nil, "short line"),
            (39.0, nil, "日本語の行もあります"),
            (43.0, nil, "the last line before the end"),
          ], until: 72)),
    Track(id: "t-2", title: "Second Sample", artist: "The Fixtures", album: "Sample Data", duration: 48,
          artId: "art-2", hue: 0.08, lines: lines([
            (1.0, nil, "The second song starts right away"),
            (5.0, nil, "with lines that change every four seconds"),
            (9.0, nil, "so you can watch them roll"),
            (13.0, 16.0, "one more before a long pause"),
            (30.0, nil, "and here it is again"),
            (34.0, nil, "to the end"),
          ], until: 48)),
    Track(id: "t-3", title: "No Lyrics Here", artist: "Instrumental Unit", album: "Sample Data", duration: 40,
          artId: "art-3", hue: 0.33, lines: []),
]

// MARK: - The pretend player

final class Player {
    var index = 0
    var playing = !args.contains("--paused")
    var anchorPos = 0.0          // position at anchorAt
    var anchorAt = nowMs()
    var lastActive = nowMs()
    var latency: Double = { if let i = args.firstIndex(of: "--latency"), i + 1 < args.count { return Double(args[i + 1]) ?? 0 }; return 0 }()
    var queueRevision = 1
    var onChange: ((Set<String>) -> Void)?

    var track: Track { tracks[index] }
    var position: Double {
        let p = playing ? anchorPos + (nowMs() - anchorAt) / 1000 : anchorPos
        return min(max(0, p), track.duration)
    }

    private func reanchor(_ pos: Double) { anchorPos = min(max(0, pos), track.duration); anchorAt = nowMs() }

    func play() { guard !playing else { return }; reanchor(position); playing = true; lastActive = nowMs(); onChange?(["state"]) }
    func pause() { guard playing else { return }; reanchor(position); playing = false; lastActive = nowMs(); onChange?(["state"]) }
    func seek(_ p: Double) { reanchor(p); lastActive = nowMs(); onChange?(["state"]) }
    func jump(_ i: Int) {
        index = (i + tracks.count) % tracks.count
        reanchor(0); lastActive = nowMs()
        onChange?(["state", "lyrics", "queue"])
    }
    func next() { jump(index + 1) }
    func previous() { if position > 3 { seek(0) } else { jump(index - 1) } }

    /// Called often: at the end of a song, go on to the next one.
    func tick() { if playing && position >= track.duration { jump(index + 1) } }
}

let player = Player()

// MARK: - Messages

func trackJSON(_ t: Track) -> JSON {
    ["id": t.id, "title": t.title, "artist": t.artist, "album": t.album, "albumArtist": t.artist,
     "duration": t.duration, "artwork": ["id": t.artId, "mime": "image/png"]]
}

func stateJSON() -> JSON {
    let p = player
    if hostile {
        // what a broken source might send: a clock that overflows, -inf (the parser's reading of -1e400 is sent as
        // a huge negative here), and a title far over the 300-byte cap
        var t = trackJSON(p.track)
        t["title"] = String(repeating: "Overlong title ", count: 2000)
        t["duration"] = 1e300
        return ["type": "state", "playback": "playing", "track": t, "position": 1e300, "positionAt": -1e300,
                "rate": 1e300, "outputLatency": 1e300, "positionCoarse": false,
                "can": ["play": false, "pause": true, "next": true, "previous": true, "seek": true], "lastActive": 1e300]
    }
    return ["type": "state", "playback": p.playing ? "playing" : "paused", "track": trackJSON(p.track),
            "position": (p.position * 1000).rounded() / 1000, "positionAt": nowMs(), "positionCoarse": false,
            "outputLatency": p.latency, "rate": 1.0,
            "can": ["play": !p.playing, "pause": p.playing, "next": true, "previous": true, "seek": true],
            "lastActive": p.lastActive]
}

func queueJSON(offset: Int = 0, limit: Int = 200) -> JSON {
    let items = tracks.enumerated().filter { $0.offset >= offset && $0.offset < offset + limit }.map { trackJSON($0.element) }
    return ["type": "queue", "revision": player.queueRevision, "total": tracks.count, "offset": offset,
            "current": player.index, "items": items]
}

let withWords = !args.contains("--no-words")
func lyricsJSON() -> JSON {
    let t = player.track
    let ls: [JSON] = t.lines.map { l in
        var o: JSON = ["t": l.t, "text": l.text]
        if let e = l.end { o["end"] = e }
        if withWords { o["words"] = l.words.map { ["t": $0.t, "text": $0.text] } }
        return o
    }
    if hostile {
        // a line far over the 300-byte cap, with words that add up to it, and times out of range
        let words = (0..<600).map { ["t": Double($0) * 0.01, "text": "word "] as JSON }
        let long: JSON = ["t": 0.0, "text": String(repeating: "word ", count: 600), "words": words, "end": 1e300]
        return ["type": "lyrics", "trackId": t.id, "synced": true, "lines": [long] + ls, "credit": String(repeating: "c", count: 5000)]
    }
    return ["type": "lyrics", "trackId": t.id, "synced": true, "lines": ls, "credit": "GoobBar test data"]
}

/// A square cover: a gradient in the song's hue with its initials.
func artwork(_ id: String, maxSize: Int) -> JSON? {
    guard let t = tracks.first(where: { $0.artId == id }) else { return nil }
    let px = max(32, min(600, maxSize))
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                                     hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let r = NSRect(x: 0, y: 0, width: px, height: px)
    NSGradient(starting: NSColor(hue: t.hue, saturation: 0.75, brightness: 0.95, alpha: 1),
               ending: NSColor(hue: t.hue + 0.12, saturation: 0.9, brightness: 0.45, alpha: 1))?.draw(in: r, angle: -60)
    let initials = t.title.split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined()
    let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: CGFloat(px) * 0.42, weight: .heavy),
                                                .foregroundColor: NSColor.white.withAlphaComponent(0.9)]
    let s = initials as NSString, sz = s.size(withAttributes: attrs)
    s.draw(at: NSPoint(x: (CGFloat(px) - sz.width) / 2, y: (CGFloat(px) - sz.height) / 2), withAttributes: attrs)
    NSGraphicsContext.restoreGraphicsState()
    guard let png = rep.representation(using: .png, properties: [:]) else { return nil }
    return ["type": "artwork", "mime": "image/png", "width": px, "height": px, "data": png.base64EncodedString()]
}

// MARK: - Consumers

let capabilities = ["play", "pause", "next", "previous", "seek", "queue", "lyrics", "artwork"]

final class Consumer {
    let conn: LineConnection
    let who: String
    var greeted = false
    var topics: Set<String> = []

    init(_ conn: LineConnection, who: String) { self.conn = conn; self.who = who }

    func push(_ changed: Set<String>) {
        guard greeted else { return }
        for t in ["state", "queue", "lyrics"] where changed.contains(t) && topics.contains(t) {
            switch t {
            case "state": conn.send(stateJSON())
            case "queue": conn.send(queueJSON())
            default: conn.send(lyricsJSON())
            }
        }
    }

    func reply(_ m: JSON, _ body: JSON) {
        guard let id = m["id"] else { return }
        var b = body; b["re"] = id; conn.send(b)
    }
    func error(_ m: JSON, _ code: String, _ message: String) { reply(m, ["type": "error", "code": code, "message": message]) }

    func handle(_ m: JSON) {
        let type = m.str("type") ?? ""
        if !greeted {
            guard type == "hello" else { error(m, "protocol", "Say hello first"); conn.hangUp(); return }
            let protos = (m.list("protocols") ?? []).compactMap { ($0 as? NSNumber)?.intValue }
            guard protos.contains(1) else {
                var e: JSON = ["type": "error", "code": "protocol", "message": "This source speaks protocol 1", "supported": [1]]
                if let id = m["id"] { e["re"] = id }
                conn.send(e); conn.hangUp(); return
            }
            greeted = true
            reply(m, ["type": "welcome", "protocol": 1, "source": ["id": claimedId, "name": "Test source", "kind": "library"],
                      "capabilities": capabilities])
            log("\(who) said hello")
            return
        }
        switch type {
        case "hello": error(m, "protocol", "Already said hello")
        case "subscribe":
            guard let list = m.list("topics") as? [String] else { error(m, "invalid", "topics must be a list of names"); return }
            let known: Set<String> = ["state", "queue", "lyrics"]
            if let bad = list.first(where: { !known.contains($0) }) { error(m, "unsupported", "No topic \(bad)"); return }
            let new = Set(list).subtracting(topics)
            topics = Set(list)
            reply(m, ["type": "ok"])
            push(new)
        case "play": player.play(); reply(m, ["type": "ok"])
        case "pause": player.pause(); reply(m, ["type": "ok"])
        case "togglePlay": player.playing ? player.pause() : player.play(); reply(m, ["type": "ok"])
        case "next": player.next(); reply(m, ["type": "ok"])
        case "previous": player.previous(); reply(m, ["type": "ok"])
        case "seek":
            guard let p = m.num("position") else { error(m, "invalid", "position is missing"); return }
            player.seek(p); reply(m, ["type": "ok"])
        case "getState": log("\(who) asked for the state"); reply(m, stateJSON())
        case "getQueue":
            let off = clampedInt(m.num("offset"), 0, 1_000_000) ?? 0, lim = clampedInt(m.num("limit"), 0, 200) ?? 200
            reply(m, queueJSON(offset: off, limit: lim))
        case "playQueueItem":
            guard let i = clampedInt(m.num("index"), -1, tracks.count), tracks.indices.contains(i) else { error(m, "invalid", "No such item"); return }
            guard m.str("itemId") == tracks[i].id, clampedInt(m.num("revision"), -1, Int(Int32.max)) == player.queueRevision else { error(m, "stale", "The queue has changed"); return }
            player.jump(i); reply(m, ["type": "ok"])
        case "getArtwork":
            guard let id = m.str("artworkId") else { error(m, "invalid", "artworkId is missing"); return }
            guard let a = artwork(id, maxSize: clampedInt(m.num("maxSize"), 32, 600) ?? 300) else { error(m, "notFound", "No such artwork"); return }
            reply(m, a)
        case "ping": reply(m, ["type": "ok"])
        default:
            if m["id"] != nil { error(m, "unsupported", "Not supported by this source") }
        }
    }
}

var consumers: [Consumer] = []
player.onChange = { changed in consumers.forEach { $0.push(changed) } }

// MARK: - Files in the runtime folder (lock, socket, descriptor)

guard Trust.strict else {
    log("this copy isn't signed by a developer, so it can't check consumers and won't serve (see build.sh)")
    exit(2)
}
guard let run = GoobRuntime.folder() else { log("the Goob runtime folder isn't usable"); exit(2) }
let lockPath = run.appendingPathComponent("\(sourceId).lock").path
let sockName = "\(sourceId).sock"
let sockPath = run.appendingPathComponent(sockName).path
let descPath = run.appendingPathComponent("\(sourceId).json").path

let lockFd = open(lockPath, O_RDWR | O_CREAT, 0o600)
guard lockFd >= 0, flock(lockFd, LOCK_EX | LOCK_NB) == 0 else { log("another copy is running"); exit(1) }
unlink(descPath)
guard let listener = UnixSocket.listen(sockPath) else { log("can't listen (path too long?)"); exit(2) }

func writeDescriptor() {
    let d: JSON = ["contract": "goob.media-source", "protocol": 1, "id": sourceId, "name": "Test source", "kind": "library",
                   "socket": sockName, "pid": Int(getpid())]
    guard let data = try? JSONSerialization.data(withJSONObject: d, options: [.prettyPrinted, .sortedKeys]) else { return }
    let tmp = descPath + ".tmp"
    FileManager.default.createFile(atPath: tmp, contents: data, attributes: [.posixPermissions: 0o600])
    rename(tmp, descPath)
}
writeDescriptor()

func quit() {
    unlink(descPath); unlink(sockPath)
    flock(lockFd, LOCK_UN); close(lockFd)
    exit(0)
}
var signalSources: [DispatchSourceSignal] = []
for sig in [SIGINT, SIGTERM, SIGHUP] {
    signal(sig, SIG_IGN)
    let s = DispatchSource.makeSignalSource(signal: sig, queue: .main)
    s.setEventHandler { quit() }
    s.resume(); signalSources.append(s)
}
signal(SIGPIPE, SIG_IGN)

UnixSocket.acceptLoop(listener) { fd in
    // checks before a single message is read
    guard let who = Trust.peer(of: fd, among: consumersAllowed) else {
        let d = Trust.describePeer(fd)
        close(fd)
        DispatchQueue.main.async { log("refused a consumer: \(d?.identifier ?? "no readable signature")") }
        return
    }
    let conn = LineConnection(fd: fd, maxQueued: 64)       // a consumer more than 64 messages behind is dropped
    DispatchQueue.main.async {
        let c = Consumer(conn, who: who.identifier)
        consumers.append(c)
        conn.start({ c.handle($0) }, ended: {
            consumers.removeAll { $0 === c }
            log("\(who.identifier) left")
        })
    }
}

Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in player.tick() }
log("serving \(tracks.count) songs as \(sourceId)\(player.playing ? ", playing" : ", paused")")
RunLoop.main.run()
