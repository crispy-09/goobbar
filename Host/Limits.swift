// Limits.swift: where everything a plugin or a media source says is checked, before anything else reads it
// (docs/plugin-protocol.md, "Limits"). A description that comes out of here has only known fields, finite numbers
// in range, text cut to its byte caps, and no more items, runs or nesting than the limits allow, so nothing
// downstream (layout, clocks, Int conversions) can be handed a value that traps or takes unbounded time.
import Foundation

enum Limits {
    /// Items in a region, counted across every level (groups and what they hold).
    static let items = 64
    /// Levels of items: the region's row, a group in it, a group in that. A group on the last level is drawn empty.
    static let depth = 3
    /// UTF-8 bytes of text per item (`text`, or all its `runs` together).
    static let textBytes = 300
    /// Text runs in a region, all items together.
    static let runs = 200
    /// Seconds a clock may hold (about 115 days): positions and durations beyond it are clamped.
    static let seconds = 1e7
    /// Messages a plugin may send: sustained per second, at once, bytes per second, bytes at once, and how long it
    /// may stay over before it is disconnected.
    static let pluginRate = LineConnection.RateLimit(perSecond: 240, burst: 480, bytesPerSecond: 4_194_304,
                                                     byteBurst: 8_388_608, disconnectAfter: 2)
    /// Media requests (`topicRequest`) a plugin may have waiting at once.
    static let topicRequestsInFlight = 16
    /// Topic requests a plugin may make (a second, at once) and reply bytes it may be sent (a second, at once):
    /// over either it gets `busy` until the budget refills.
    static let topicRequestsPerSecond = 20.0, topicRequestBurst = 40.0
    static let topicReplyBytesPerSecond = 2.0 * 1_048_576, topicReplyByteBurst = 4.0 * 1_048_576
    /// Images: at most this many pixels a side (checked in the file's header, before anything is decoded), and
    /// this many decoded bytes kept per plugin (least recently used out first).
    static let imageSide = 1024
    static let imageBytesPerPlugin = 16 << 20
    /// Decodes waiting per plugin; more get `busy`.
    static let imageDecodesWaiting = 4
    /// Biggest symbol or button glyph, in points.
    static let symbolSize = 24.0
    /// Fast path: pixels a side (the whole bar at 2 px a point, and twice its height), surfaces per plugin.
    static let surfaceWidth = 2000, surfaceHeight = 120, surfacesPerPlugin = 4
    /// Cells in a `strip` (each counted as part of its one item; text cut to 100 bytes a line).
    static let stripCells = 200
    /// Settings a plugin may declare.
    static let settings = 32
    /// Toasts a plugin may show: a burst, then one every so many seconds (GoobBar's own plugins; others).
    static let toastBurstFirstParty = 6.0, toastEveryFirstParty = 1.0
    static let toastBurstThirdParty = 2.0, toastEveryThirdParty = 10.0
}

/// Cleans one plugin's description (`render` items, or the region after an `update` was merged into it).
struct DescriptionCleaner {
    private var itemsLeft = Limits.items
    private var runsLeft = Limits.runs

    static func clean(_ items: [JSON]) -> [JSON] {
        var c = DescriptionCleaner()
        return c.list(items, level: 1)
    }

    private static let kinds: Set<String> = ["text", "symbol", "image", "button", "group", "progress", "time", "surface", "strip", "spacer"]
    private static let gestureNames: Set<String> = ["tap", "hold", "drag", "raw"]

    private mutating func list(_ items: [JSON], level: Int) -> [JSON] {
        var out: [JSON] = []
        for raw in items {
            guard itemsLeft > 0 else { break }
            itemsLeft -= 1
            out.append(item(raw, level: level))
        }
        return out
    }

    private mutating func item(_ s: JSON, level: Int) -> JSON {
        var o: JSON = [:]
        let kind = s.str("kind").map { Self.kinds.contains($0) ? $0 : "spacer" } ?? "spacer"   // unknown: empty space
        o["kind"] = kind
        if let id = s.str("id") { o["id"] = capped(id, 64) }
        if let w = s.num("width", in: 0...1000) { o["width"] = w } else if let w = s.str("width"), ["fit", "flex"].contains(w) { o["width"] = w }
        if let g = s.num("gap", in: 0...200) { o["gap"] = g }
        if let h = s.bool("hidden") { o["hidden"] = h }
        if let a = s.num("alpha", in: 0...1) { o["alpha"] = a }
        if let g = s.list("gestures") as? [String] { o["gestures"] = Array(Set(g).intersection(Self.gestureNames)).sorted() }
        for k in ["weight", "align", "transition", "style", "show"] { if let v = s.str(k) { o[k] = capped(v, 16) } }
        if let c = s.str("color") { o["color"] = capped(c, 16) }
        switch kind {
        case "text":
            if let v = s.num("size", in: 11...18) { o["size"] = v }
            if let v = s.num("dimAlpha", in: 0...1) { o["dimAlpha"] = v }
            if let c = Self.clock(s.obj("clock")) { o["clock"] = c }
            var bytes = Limits.textBytes
            if let r = s.list("runs") {
                var runs: [JSON] = []
                for case let run as JSON in r {
                    guard runsLeft > 0, bytes > 0 else { break }
                    runsLeft -= 1
                    let t = capped(run.str("text") ?? "", bytes)
                    bytes -= t.utf8.count
                    var x: JSON = ["text": t]
                    if let w = run.str("weight") { x["weight"] = capped(w, 16) }
                    if let a = run.num("alpha", in: 0...1) { x["alpha"] = a }
                    if let tt = run.num("t", in: 0...Limits.seconds) { x["t"] = tt }
                    if let sz = run.num("size", in: 9...18) { x["size"] = sz }
                    runs.append(x)
                }
                o["runs"] = runs
            } else if let t = s.str("text") {
                o["text"] = capped(t, bytes)
            }
            // what a swipe shows beside the line (TextItem): a few plain runs each, from the same budgets
            if let sw = s.obj("swipe") {
                var c: JSON = [:]
                if let r = sw.bool("restart") { c["restart"] = r }
                for k in ["current", "next", "previous"] {
                    guard let list = sw.list(k) else { continue }
                    var runs: [JSON] = [], left = Limits.textBytes
                    for case let run as JSON in list.prefix(8) {
                        guard runsLeft > 0, left > 0 else { break }
                        runsLeft -= 1
                        let t = capped(run.str("text") ?? "", left)
                        left -= t.utf8.count
                        var x: JSON = ["text": t]
                        if let w = run.str("weight") { x["weight"] = capped(w, 16) }
                        if let a = run.num("alpha", in: 0...1) { x["alpha"] = a }
                        if let sz = run.num("size", in: 9...18) { x["size"] = sz }
                        runs.append(x)
                    }
                    c[k] = runs
                }
                o["swipe"] = c
            }
        case "symbol":
            if let n = s.str("name") { o["name"] = capped(n, 64) }
            if let v = s.num("size", in: 6...Limits.symbolSize) { o["size"] = v }
        case "image":
            if let i = s.str("imageId") { o["imageId"] = capped(i, 200) }
            if let v = s.num("size", in: 8...30) { o["size"] = v }
            if let v = s.num("corner", in: 0...15) { o["corner"] = v }
        case "button":
            if let n = s.str("symbol") { o["symbol"] = capped(n, 64) }
            if let t = s.str("title") { o["title"] = capped(t, 100) }
            if let v = s.num("size", in: 6...Limits.symbolSize) { o["size"] = v }
            if let e = s.bool("enabled") { o["enabled"] = e }
            if let t = s.str("subtitle") { o["subtitle"] = capped(t, 100) }
            if let e = s.bool("selected") { o["selected"] = e }
        case "group":
            // a group on the last level keeps its place but holds nothing
            o["items"] = level < Limits.depth ? list(s.objs("items"), level: level + 1) : [JSON]()
        case "progress":
            if let v = s.num("value", in: 0...1) { o["value"] = v }
            if let c = Self.clock(s.obj("clock")) { o["clock"] = c }
            if let b = s.bool("seekable") { o["seekable"] = b }
        case "time":
            if let c = Self.clock(s.obj("clock")) { o["clock"] = c }
        case "strip":
            o["cells"] = s.objs("cells").prefix(Limits.stripCells).map { c -> JSON in
                var x: JSON = ["id": capped(c.str("id") ?? "", 64), "title": capped(c.str("title") ?? "", 100)]
                if let t = c.str("subtitle") { x["subtitle"] = capped(t, 100) }
                return x
            }
            if let e = s.bool("edit") { o["edit"] = e }
            if let t = s.str("clearTitle") { o["clearTitle"] = capped(t, 20) }
            if let r = s.num("revision", in: 0...1e9) { o["revision"] = r }
        case "surface":
            if let v = s.num("pixelWidth", in: 0...4000) { o["pixelWidth"] = v }
            if let v = s.num("pixelHeight", in: 0...120) { o["pixelHeight"] = v }
            if let p = s.str("place"), ["row", "behind"].contains(p) { o["place"] = p }
        default: break
        }
        return o
    }

    /// A clock with every field finite and in range; nil without a usable `position`.
    static func clock(_ j: JSON?) -> JSON? {
        guard let j, let p = j.num("position", in: 0...Limits.seconds) else { return nil }
        var c: JSON = ["position": p, "positionAt": j.num("positionAt", in: 0...nowMs()) ?? nowMs(),
                       "rate": j.num("rate", in: -16...16) ?? 0]
        if let d = j.num("duration", in: 0...Limits.seconds) { c["duration"] = d }
        if let o = j.num("offset", in: -60...60) { c["offset"] = o }
        return c
    }

    /// Applies an `update` patch to the item with that id (searching groups too). False when there is none.
    static func merge(_ patch: JSON, into items: inout [JSON]) -> Bool {
        guard let id = patch.str("id") else { return false }
        for i in items.indices {
            if items[i].str("id") == id {
                for (k, v) in patch where k != "id" && k != "kind" { items[i][k] = v }
                return true
            }
            if items[i].str("kind") == "group" {
                var children = items[i].objs("items")
                if merge(patch, into: &children) { items[i]["items"] = children; return true }
            }
        }
        return false
    }
}

/// Cleans what a media source sends before the host keeps it or passes it on: the contract's length caps (a
/// receiver cuts longer text, it isn't an error), its list sizes, and numbers that are finite and in range.
enum SourceCleaner {
    /// Any JSON value with non-finite numbers taken out (they can't be sent on, and nothing can use them).
    static func finite(_ v: Any) -> Any? {
        switch v {
        case let n as NSNumber:
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return n }
            return n.doubleValue.isFinite ? n : nil
        case let d as [String: Any]: return d.compactMapValues(finite)
        case let a as [Any]: return a.compactMap(finite)
        default: return v
        }
    }

    static func message(_ m: JSON) -> JSON {
        var m = (finite(m) as? JSON) ?? [:]
        switch m.str("type") {
        case "state": m = state(m)
        case "queue": m = queue(m)
        case "lyrics": m = lyrics(m)
        case "levels": m = levels(m)
        default: break
        }
        return m
    }

    /// Clamps a number into range. `null` is kept as `null` (the contract gives it a meaning: `duration: null` for a
    /// live stream, `current: null` when nothing in the queue plays); any other non-number is taken out.
    private static func clamp(_ j: inout JSON, _ k: String, _ r: ClosedRange<Double>) {
        if j[k] != nil, !(j[k] is NSNull) { j[k] = j.num(k, in: r) }
    }
    private static func cut(_ j: inout JSON, _ k: String, _ n: Int) {
        if j[k] != nil { j[k] = j.str(k).map { capped($0, n) } }
    }

    static func track(_ t: JSON) -> JSON {
        var t = t
        cut(&t, "id", 128)
        for k in ["title", "artist", "album", "albumArtist"] { cut(&t, k, 300) }
        clamp(&t, "duration", 0...Limits.seconds)
        if var a = t.obj("artwork") { cut(&a, "id", 128); cut(&a, "mime", 40); t["artwork"] = a }
        if let e = t.obj("external") {
            var x: JSON = [:]
            for (k, v) in e.prefix(16) { if let s = v as? String { x[capped(k, 40)] = capped(s, 128) } }
            t["external"] = x
        }
        return t
    }

    static func state(_ m: JSON) -> JSON {
        var m = m
        if let t = m.obj("track") { m["track"] = track(t) }
        clamp(&m, "position", 0...Limits.seconds)
        clamp(&m, "positionAt", 0...9e15)
        clamp(&m, "rate", -16...16)
        clamp(&m, "outputLatency", 0...10)
        clamp(&m, "volume", 0...1)
        clamp(&m, "lastActive", 0...9e15)
        return m
    }

    static func queue(_ m: JSON) -> JSON {
        var m = m
        m["items"] = m.objs("items").prefix(200).map(track)
        for k in ["revision", "total", "offset", "current"] { clamp(&m, k, -1...1e9) }
        return m
    }

    /// `levels` (contract, "Sound levels"): 8 to 64 bands, each 0–1. More than 64 are cut; fewer than 8 make the
    /// message unusable (`bands` taken out, and the bridge drops it).
    static func levels(_ m: JSON) -> JSON {
        var m = m
        guard (m.list("bands")?.count ?? 0) >= 8 else { m["bands"] = nil; return m }
        let bands = (m.list("bands") ?? []).prefix(64).map { v -> Double in
            guard let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else { return 0 }
            return min(1, max(0, n.doubleValue))
        }
        m["bands"] = bands
        clamp(&m, "at", 0...9e15)
        return m
    }

    static func lyrics(_ m: JSON) -> JSON {
        var m = m
        cut(&m, "trackId", 128)
        cut(&m, "credit", 100)
        m["lines"] = m.objs("lines").prefix(1000).map { l -> JSON in
            var l = l
            let original = l.str("text") ?? ""
            let text = capped(original, 300)
            l["text"] = text
            clamp(&l, "t", 0...Limits.seconds)
            clamp(&l, "end", 0...Limits.seconds)
            // words that don't add up to the line as sent are invalid (the contract: ignore them); checked before
            // anything is cut, so that cutting can't make them look valid
            let raw = l["words"] as? [Any]
            let rawWords = l.objs("words")
            if l["words"] != nil, raw == nil || rawWords.count != raw!.count || rawWords.contains(where: { $0.str("text") == nil })
                || rawWords.map({ $0.str("text")! }).joined() != original {
                l["words"] = nil
            }
            if l["words"] != nil {
                // the words must still add up to the (cut) line
                var left = text.utf8.count
                var words: [JSON] = []
                for var w in l.objs("words") {
                    guard left > 0 else { break }
                    let wt = capped(w.str("text") ?? "", left)
                    left -= wt.utf8.count
                    w["text"] = wt
                    clamp(&w, "t", 0...Limits.seconds)
                    clamp(&w, "end", 0...Limits.seconds)
                    words.append(w)
                }
                l["words"] = words
            }
            return l
        }
        return m
    }
}
