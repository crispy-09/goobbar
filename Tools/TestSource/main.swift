// GoobTestSource: a media source (GoobKit's media source contract, protocol 1) that plays back fixed data:
// three made-up songs with a position that advances, synced lyrics with word timings, a queue and generated
// artwork. Nothing makes a sound. It exists so GoobBar's media plugin can be built and tested before GoobMusic.
//
//   GoobTestSource [--paused] [--latency S] [--no-words] [--breaks] [--quiet] [--queue N] [--claim-id ID] [--hostile] [--speaks N]
//                  [--flood-lyrics N] [--live] [--id-suffix X] [--stopped] [--no-levels] [--kind K]
//
// --id-suffix X serves `dev.goob.testsource.X` (named "Test source X"), a second source beside the first, for the
// media plugin's source chooser. --stopped starts with nothing loaded (`playback: stopped`, `track: null`) until
// `play`. It offers `rate` (`setRate`, 0.5–3), `volume` (`setVolume`), `like` (`setLiked`, kept in memory only),
// `queueEdit` (`moveQueueItem`, `removeQueueItem`, `clearQueue`), `show` (it has no window: it keeps a pretend one, shown or not, and logs it; `toggle: true` hides the pretend window when it is shown) and the `levels` topic: made-up sound levels, 16
// bands at 30 a second, while playing and subscribed, one all-zero message when playback stops, and a message
// dropped rather than queued when the consumer is behind (--no-levels leaves the capability out).
//
// --queue N makes the queue N items long (the three songs over and over), to exercise the 200-item window,
// getQueue paging and playQueueItem.
// --claim-id names another id in `welcome` than its descriptor has (the host must refuse it); --hostile sends
// out-of-range numbers and over-long text in `state` and `lyrics` (the host must clean them, not crash).
// --flood-lyrics N sends every subscribed consumer N `lyrics` messages of about 1 MB a second, on top of the normal
// ones (the host must keep only the latest, stay responsive, and not pass the flood on to its plugins).
//
// It is a development tool: it isn't shipped inside GoobBar, and the host only knows its identifier in
// development builds.
import AppKit

let idSuffix: String? = { if let i = CommandLine.arguments.firstIndex(of: "--id-suffix"), i + 1 < CommandLine.arguments.count { return CommandLine.arguments[i + 1] }; return nil }()
let sourceId = "dev.goob.testsource" + (idSuffix.map { "." + $0 } ?? "")
let sourceName = "Test source" + (idSuffix.map { " " + $0.uppercased() } ?? "")
/// The consumers allowed (checked by signature), each with the name a refusal names it by: the source refuses
/// before `hello`, so it has no name from the consumer itself (contract, "After an update, restart").
let consumersAllowed = ["dev.goob.bar": "GoobBar", "dev.goob.link": "GoobLink", "dev.gooblink.mac": "GoobLink (earlier Mac app)"]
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
    /// The queue, in play order: indices into `tracks`. The same song may appear more than once.
    var queue: [Int] = {
        let n = { if let i = args.firstIndex(of: "--queue"), i + 1 < args.count { return clampedInt(Double(args[i + 1]), 1, 10_000) ?? 3 }; return 3 }()
        return (0..<n).map { $0 % tracks.count }
    }()
    /// Where in the queue we are.
    var index = idSuffix == nil ? 0 : 1
    var playing = !args.contains("--paused") && !args.contains("--stopped")
    /// Nothing loaded (--stopped) until `play`.
    var stopped = args.contains("--stopped")
    var rate = 1.0
    var anchorPos = 0.0          // position at anchorAt
    var anchorAt = nowMs()
    var lastActive = nowMs()
    var latency: Double = { if let i = args.firstIndex(of: "--latency"), i + 1 < args.count { return Double(args[i + 1]) ?? 0 }; return 0 }()
    var queueRevision = 1
    var volume = 0.8
    /// Liked songs, by index in `tracks` (in memory only).
    var liked: Set<Int> = [1]
    var onChange: ((Set<String>) -> Void)?

    var track: Track { tracks[queue[index]] }
    var position: Double {
        let p = playing ? anchorPos + (nowMs() - anchorAt) / 1000 * rate : anchorPos
        return min(max(0, p), track.duration)
    }

    private func reanchor(_ pos: Double) { anchorPos = min(max(0, pos), track.duration); anchorAt = nowMs() }

    func play() {
        guard !playing else { return }
        let wasStopped = stopped
        stopped = false
        reanchor(position); playing = true; lastActive = nowMs(); onChange?(wasStopped ? ["state", "lyrics", "queue"] : ["state"])
    }
    func setRate(_ r: Double) { reanchor(position); rate = r; lastActive = nowMs(); onChange?(["state"]) }
    func pause() { guard playing else { return }; reanchor(position); playing = false; lastActive = nowMs(); onChange?(["state"]) }
    func seek(_ p: Double) { reanchor(p); lastActive = nowMs(); onChange?(["state"]) }
    func jump(_ i: Int) {
        index = (i + queue.count) % queue.count
        reanchor(0); lastActive = nowMs()
        onChange?(["state", "lyrics", "queue"])
    }
    func next() { jump(index + 1) }
    // queue edits (contract: queueEdit). `index` is in the whole queue; the playing item keeps playing when moved.
    func move(_ from: Int, to: Int) {
        let item = queue.remove(at: from)
        queue.insert(item, at: to)
        if from == index { index = to }
        else if from < index && to >= index { index -= 1 }
        else if from > index && to <= index { index += 1 }
        queueRevision += 1; onChange?(["queue"])
    }
    func remove(_ i: Int) {
        guard queue.count > 1 else { return }
        queue.remove(at: i)
        queueRevision += 1
        if i < index { index -= 1; onChange?(["queue"]) }
        else if i == index { index = index % queue.count; reanchor(0); lastActive = nowMs(); onChange?(["state", "lyrics", "queue"]) }
        else { onChange?(["queue"]) }
    }
    func clearAfter() {
        guard index + 1 < queue.count else { return }
        queue.removeSubrange((index + 1)...)
        queueRevision += 1; onChange?(["queue"])
    }
    func previous() { if position > 3 { seek(0) } else { jump(index - 1) } }

    /// Called often: at the end of a song, go on to the next one.
    func tick() { if playing && position >= track.duration { jump(index + 1) } }
}

let player = Player()

// MARK: - Messages

/// --live: plays as a live stream would look: `duration: null`, and nothing in the queue playing (`current: null`).
let live = args.contains("--live")

func trackJSON(_ t: Track) -> JSON {
    ["id": t.id, "title": t.title, "artist": t.artist, "album": t.album, "albumArtist": t.artist,
     "duration": live ? NSNull() : t.duration, "artwork": ["id": t.artId, "mime": "image/png"]]
}
/// The playing track, with `liked` (only `state` carries it).
func playingJSON() -> JSON {
    var t = trackJSON(player.track)
    t["liked"] = player.liked.contains(player.queue[player.index])
    return t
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
    if p.stopped {
        return ["type": "state", "playback": "stopped", "track": NSNull(), "position": 0, "positionAt": nowMs(), "rate": 1.0,
                "can": ["play": true, "pause": false, "next": false, "previous": false, "seek": false], "lastActive": p.lastActive]
    }
    return ["type": "state", "playback": p.playing ? "playing" : "paused", "track": playingJSON(),
            "position": (p.position * 1000).rounded() / 1000, "positionAt": nowMs(), "positionCoarse": false,
            "outputLatency": p.latency, "rate": p.rate, "volume": p.volume,
            "can": ["play": !p.playing, "pause": p.playing, "next": true, "previous": true, "seek": true],
            "lastActive": p.lastActive]
}

/// The pushed `queue` event is a window: the whole queue when it has at most 200 items, else 200 items starting up to
/// 50 before `current`. `getQueue` passes its own `offset` and `limit`. `current` is always an index in the whole queue.
func queueJSON(offset: Int? = nil, limit: Int = 200) -> JSON {
    let q = player.queue
    let start = offset.map { min(max(0, $0), q.count) } ?? (q.count <= 200 ? 0 : max(0, min(player.index - 50, q.count - 200)))
    let end = min(q.count, start + max(0, min(200, limit)))
    let items = q[start..<end].map { trackJSON(tracks[$0]) }
    return ["type": "queue", "revision": player.queueRevision, "total": q.count, "offset": start,
            "current": live ? NSNull() : player.index, "items": items]
}

let withWords = !args.contains("--no-words")
func lyricsJSON() -> JSON {
    let t = player.track
    if args.contains("--breaks"), t.id == "t-1" {
        // line-synced lyrics as a server sends them (no word timings, no line ends): an intro before the first line,
        // an empty line and a line that is only "♪" in the middle, as GoobMusic's lyrics for instrumental parts
        let spec: [(Double, String)] = [(10, "the first words after an intro"), (14, "a second line"), (18, ""),
                                        (26, "back after an empty line"), (30, "♪"), (38, "back after a note line"), (42, "the last line")]
        return ["type": "lyrics", "trackId": t.id, "synced": true, "lines": spec.map { ["t": $0.0, "text": $0.1] }, "credit": "GoobBar test data"]
    }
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
        // and a line whose words don't add up to it (an extra word), but would once both were cut to 300 bytes
        let a400 = String(repeating: "a", count: 400)
        let bad: JSON = ["t": 0.5, "text": a400, "words": [["t": 0.5, "text": a400], ["t": 0.9, "text": "extra"]]]
        return ["type": "lyrics", "trackId": t.id, "synced": true, "lines": [long, bad] + ls, "credit": String(repeating: "c", count: 5000)]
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

/// --kind K: the kind it says it is (library by default; `system` to stand in for "whatever else plays").
let sourceKind: String = { if let i = args.firstIndex(of: "--kind"), i + 1 < args.count { return args[i + 1] }; return "library" }()
/// The pretend window `show` brings forward and `show` with `toggle` hides again.
var windowShown = false
let capabilities = ["play", "pause", "next", "previous", "seek", "queue", "lyrics", "artwork", "playItems", "rate", "volume", "like", "queueEdit", "show"]
    + (args.contains("--no-levels") ? [] : ["levels"])
/// The protocol versions this source speaks. `--speaks N` pretends to speak only N while the descriptor still says
/// [1] (an out-of-date descriptor), to test a consumer's handling of a `protocol` refusal.
let supported: [Int] = { if let i = args.firstIndex(of: "--speaks"), i + 1 < args.count, let n = Int(args[i + 1]) { return [n] }; return [1] }()
let descriptorProtocols = args.contains("--speaks") ? [1] : supported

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

    /// Hand-over with fixed data: items are matched to the three songs by `id` (only when `from` is this source),
    /// else by title (ignoring case). Nothing is looked up later, so `pending` is always 0.
    func playItems(_ m: JSON) {
        let items = m.objs("items")
        guard (m.list("items")?.count ?? 0) == items.count, (1...200).contains(items.count), items.allSatisfy({ $0.str("title") != nil }),
              let start = clampedInt(m.num("start"), -1, Int(Int32.max)), items.indices.contains(start) else {
            error(m, "invalid", "items (1 to 200, each with a title) and start are needed"); return
        }
        let ownIds = m.str("from") == sourceId
        let match: [Int?] = items.map { it in
            if ownIds, let id = it.str("id"), let k = tracks.firstIndex(where: { $0.id == id }) { return k }
            return tracks.firstIndex { $0.title.lowercased() == it.str("title")!.lowercased() }
        }
        let found = match.compactMap { $0 }
        guard !found.isEmpty else { error(m, "notFound", "None of these songs is in the test data"); return }
        // start: the start item if found, else the next found after it, else the nearest found before it
        let startedAt = match[start] != nil ? start
            : (match.indices.first { $0 > start && match[$0] != nil } ?? match.indices.last { $0 < start && match[$0] != nil }!)
        player.queue = found
        player.queueRevision += 1
        player.index = match[..<startedAt].compactMap { $0 }.count
        player.seek(startedAt == start ? (m.num("position") ?? 0) : 0)
        if m.bool("paused") == true { player.pause() } else { player.play() }
        player.onChange?(["state", "queue", "lyrics"])
        reply(m, ["type": "ok", "found": found.count, "missing": items.count - found.count, "pending": 0, "started": startedAt])
    }

    func handle(_ m: JSON) {
        let type = m.str("type") ?? ""
        if !greeted {
            guard type == "hello" else { error(m, "protocol", "Say hello first"); conn.hangUp(); return }
            // a usable `protocols` list (non-empty, positive whole numbers) and a `consumer` with id and name
            let list = m.list("protocols") ?? []
            let protos = list.compactMap { v -> Int? in
                guard let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue >= 1,
                      n.doubleValue == n.doubleValue.rounded(), n.doubleValue < 1e6 else { return nil }
                return n.intValue
            }
            guard !list.isEmpty, protos.count == list.count, let c = m.obj("consumer"), let cid = c.str("id"), c.str("name") != nil else {
                error(m, "invalid", "hello needs a list of protocols and a consumer with id and name"); conn.hangUp(); return
            }
            // on macOS consumer.id is verified: it must be the identifier the signature check found
            guard cid == who else {
                error(m, "denied", "consumer.id isn't the identifier this program is signed with"); conn.hangUp(); return
            }
            guard let chosen = Set(protos).intersection(supported).max() else {
                log("\(who) speaks \(protos), not \(supported): refused")
                var e: JSON = ["type": "error", "code": "protocol", "message": "This source speaks protocol \(supported.map(String.init).joined(separator: ", "))", "supported": supported]
                if let id = m["id"] { e["re"] = id }
                conn.send(e); conn.hangUp(); return
            }
            greeted = true
            reply(m, ["type": "welcome", "protocol": chosen, "source": ["id": claimedId, "name": sourceName, "kind": sourceKind],
                      "capabilities": capabilities])
            log("\(who) said hello")
            return
        }
        switch type {
        case "hello": error(m, "protocol", "Already said hello")
        case "subscribe":
            guard let list = m.list("topics") as? [String] else { error(m, "invalid", "topics must be a list of names"); return }
            let known: Set<String> = Set(["state", "queue", "lyrics"] + (capabilities.contains("levels") ? ["levels"] : []))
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
            guard m["offset"] == nil || m.num("offset") != nil, m["limit"] == nil || m.num("limit") != nil else { error(m, "invalid", "offset and limit are numbers"); return }
            let off = clampedInt(m.num("offset"), 0, 1_000_000) ?? 0, lim = clampedInt(m.num("limit"), 0, 200) ?? 200
            reply(m, queueJSON(offset: off, limit: lim))
        case "playQueueItem":
            guard let i = clampedInt(m.num("index"), -1, Int(Int32.max)), let itemId = m.str("itemId") else {
                error(m, "invalid", "index and itemId are needed"); return
            }
            // the id is the whole test: stale only when `index` no longer holds `itemId`
            guard player.queue.indices.contains(i), tracks[player.queue[i]].id == itemId else { error(m, "stale", "The queue has changed"); return }
            player.jump(i); reply(m, ["type": "ok"])
        case "playItems": playItems(m)
        case "moveQueueItem", "removeQueueItem":
            guard let i = clampedInt(m.num("index"), -1, Int(Int32.max)), let itemId = m.str("itemId") else {
                error(m, "invalid", "index and itemId are needed"); return
            }
            guard player.queue.indices.contains(i), tracks[player.queue[i]].id == itemId else { error(m, "stale", "The queue has changed"); return }
            if type == "removeQueueItem" { player.remove(i); log("\(who) removed item \(i)") }
            else {
                guard let to = clampedInt(m.num("to"), -1, Int(Int32.max)), player.queue.indices.contains(to) else { error(m, "invalid", "to is out of range"); return }
                player.move(i, to: to); log("\(who) moved item \(i) to \(to)")
            }
            reply(m, ["type": "ok"])
        case "clearQueue": player.clearAfter(); log("\(who) cleared the queue"); reply(m, ["type": "ok"])
        case "show":
            // it has no window: a pretend one, said aloud (also with --quiet); `toggle` hides it when it is shown
            if m["toggle"] != nil && m.bool("toggle") == nil { error(m, "invalid", "toggle is true or false"); return }
            let toggle = m.bool("toggle") ?? false
            windowShown = toggle ? !windowShown : true
            FileHandle.standardError.write("testsource: \(who) asked for the window (show\(toggle ? " toggle" : "")): \(windowShown ? "shown" : "hidden")\n".data(using: .utf8)!)
            reply(m, ["type": "ok"])
        case "setLiked":
            guard let l = m.bool("liked") else { error(m, "invalid", "liked is missing"); return }
            if let t = m.str("trackId"), t != player.track.id { error(m, "stale", "Another song is playing now"); return }
            let k = player.queue[player.index]
            if l { player.liked.insert(k) } else { player.liked.remove(k) }
            log("\(who) set liked \(l)")
            reply(m, ["type": "ok"]); player.onChange?(["state"])
        case "setVolume":
            guard let v = m.num("volume") else { error(m, "invalid", "volume is missing"); return }
            player.volume = min(1, max(0, v)); reply(m, ["type": "ok"]); player.onChange?(["state"])
        case "setRate":
            guard let r = m.num("rate") else { error(m, "invalid", "rate is missing"); return }
            player.setRate(min(3, max(0.5, r))); reply(m, ["type": "ok"])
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
// files named by the key of the source id (the contract's "File names and the path limit")
let key = GoobRuntime.key(sourceId)
let lockPath = run.appendingPathComponent("\(key).lock").path
let sockName = "\(key).sock"
let sockPath = run.appendingPathComponent(sockName).path
let descPath = run.appendingPathComponent("\(key).json").path

let lockFd = open(lockPath, O_RDWR | O_CREAT, 0o600)
guard lockFd >= 0, flock(lockFd, LOCK_EX | LOCK_NB) == 0 else {
    // another copy, or another source whose id has the same key
    let other = (try? Data(contentsOf: URL(fileURLWithPath: descPath))).flatMap { try? JSONSerialization.jsonObject(with: $0) as? JSON }?.str("id")
    if let other, other != sourceId { log("this source's id clashes with \(other) (same key \(key)); not serving") }
    else { log("another copy is running") }
    exit(1)
}
// with the lock, leftovers under this key are our own from an earlier run
unlink(descPath)
guard let listener = UnixSocket.listen(sockPath) else { log("can't listen (path too long?)"); exit(2) }

func writeDescriptor() {
    let d: JSON = ["contract": "goob.media-source", "protocols": descriptorProtocols, "id": sourceId, "name": sourceName, "kind": sourceKind,
                   "socket": sockName, "pid": Int(getpid())]
    guard let data = try? JSONSerialization.data(withJSONObject: d, options: [.prettyPrinted, .sortedKeys]) else { return }
    let tmp = run.appendingPathComponent("\(key).tmp").path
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
    let allowed = consumersAllowed.keys.sorted()
    guard let who = Trust.peer(of: fd, among: allowed) else {
        let updated = Trust.updatedWhileRunning(fd, among: allowed).map { consumersAllowed[$0]! }
        let d = Trust.describePeer(fd)
        close(fd)
        DispatchQueue.main.async {
            if let updated { log("refused \(updated): it was updated while it was running; quit and reopen it") }
            else { log("refused a consumer: \(d?.identifier ?? "no readable signature")") }
        }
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
// --breaks (line-synced lyrics with an intro, an empty line and a ♪ line, lyricsJSON) also keeps this source the newest active one while it plays, so a consumer following "the one playing
// with the newest lastActive" shows it even when a real player is playing beside it (Tools/check.sh)
if args.contains("--breaks") {
    Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
        guard player.playing else { return }
        player.lastActive = nowMs(); player.onChange?(["state"])
    }
}

// Made-up sound levels (the proposed `levels` topic): 16 bands, low to high, at 30 a second while playing. A kick on
// every beat at 120 bpm in the low bands, a hat on the off-beats in the high ones, and a slow wash in between;
// nothing is listened to. `at` is when the listener hears it (Unix ms), as the proposal says.
var levelPhase = 0.0
var levelsSent = false
Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { _ in
    let want = consumers.filter { $0.greeted && $0.topics.contains("levels") }
    guard !want.isEmpty else { levelsSent = false; return }
    guard player.playing else {
        // playback stopped: one message with every band at 0, then nothing
        if levelsSent { let z: JSON = ["type": "levels", "at": nowMs() + player.latency * 1000, "bands": Array(repeating: 0.0, count: 16)]
            for c in want { c.conn.sendLatest("levels", z) } }
        levelsSent = false
        return
    }
    levelsSent = true
    let t = player.position
    let beat = t * 2, frac = beat - beat.rounded(.down)
    let kick = exp(-frac * 7), hat = exp(-abs(frac - 0.5) * 18)
    levelPhase += 0.03
    let bands: [Double] = (0..<16).map { i in
        let x = Double(i) / 15
        let wash = 0.35 + 0.25 * sin(levelPhase * 2 + x * 5) * sin(t * 0.7 + x * 3)
        let v = kick * max(0, 1 - x * 2.2) * 0.9 + hat * max(0, x * 1.6 - 0.6) * 0.8 + wash * (1 - abs(x - 0.45)) * 0.7
        return (min(1, max(0, v + Double.random(in: -0.04...0.04))) * 1000).rounded() / 1000
    }
    // `at`: when this sound reaches the output (the player's position now, heard `latency` later)
    let m: JSON = ["type": "levels", "at": nowMs() + player.latency * 1000, "bands": bands]
    // dropped, not queued, when the consumer hasn't taken the last one yet: levels never delay `state`
    for c in want { c.conn.sendLatest("levels", m) }
}

if let i = args.firstIndex(of: "--flood-lyrics"), i + 1 < args.count, let n = Double(args[i + 1]), n > 0 {
    // about 1 MB: 1000 lines of 300 bytes, each with ten words that add up to it
    let text = String(repeating: "flooding ", count: 33) + "end"
    let words: [JSON] = (0..<10).map { k in ["t": Double(k) * 0.1, "text": k < 9 ? String(text.utf8.dropFirst(k * 30).prefix(30))! : String(text.utf8.dropFirst(270))!] }
    var lines: [JSON] = []
    for k in 0..<1000 { lines.append(["t": Double(k) * 0.05, "text": text, "words": words.map { var w = $0; w["t"] = Double(k) * 0.05 + ($0.num("t") ?? 0); return w }]) }
    var big: JSON = ["type": "lyrics", "trackId": "flood", "synced": true, "lines": lines]
    while let d = try? JSONSerialization.data(withJSONObject: big), d.count >= LineConnection.maxLine { lines.removeLast(20); big["lines"] = lines }
    let size = (try? JSONSerialization.data(withJSONObject: big).count) ?? 0
    log("flooding lyrics: \(Int(n)) a second, \(size) bytes each")
    var sent = 0
    Timer.scheduledTimer(withTimeInterval: 1 / n, repeats: true) { _ in
        for c in consumers where c.greeted && c.topics.contains("lyrics") { c.conn.send(big); sent += 1 }
    }
    Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { _ in log("flood: \(sent) sent") }
}
log("serving \(tracks.count) songs as \(sourceId)\(player.playing ? ", playing" : ", paused")")
RunLoop.main.run()
