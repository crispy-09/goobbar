// GoobBar's media plugin: now playing and synced lyrics, for whichever media source is shown. A separate
// program, started by GoobBar. It reads the `media` topic (the media source contract's messages, carried by
// the host), decides which source to follow and which line to show, and describes it; the host draws it and
// runs the clocks (progress line, times, word lighting), so nothing is sent while a line is up.
import Foundation

let plugin = GoobBarPlugin(id: "dev.goob.bar.media", name: "Now Playing", version: "0.1")
plugin.region = ["min": 300, "ideal": 1000, "max": 1000, "priority": 80]
plugin.topics = ["media"]

/// What the plugin knows about one source.
final class Source {
    let id: String
    var name = "", kind = "", capabilities: Set<String> = [], connected = false
    var state: JSON?
    var lyrics: JSON?
    init(id: String) { self.id = id }

    var track: JSON? { state?.obj("track") }
    var trackId: String? { track?.str("id") }
    var playing: Bool { state?.str("playback") == "playing" }
    var lastActive: Double { state?.num("lastActive") ?? 0 }

    /// The contract's clock, with its clamping rules: a positionAt in the future is taken as now.
    var clock: JSON? {
        guard let s = state, let t = track else { return nil }
        let rate = playing ? (s.num("rate") ?? 1) : 0
        var at = s.num("positionAt") ?? nowMs()
        if at > nowMs() { at = nowMs() }
        var c: JSON = ["position": s.num("position") ?? 0, "positionAt": at, "rate": rate]
        if let d = t.num("duration") { c["duration"] = d }
        return c
    }
    /// Where the player is now.
    var position: Double {
        guard let c = clock else { return 0 }
        var p = (c.num("position") ?? 0) + (nowMs() - (c.num("positionAt") ?? nowMs())) / 1000 * (c.num("rate") ?? 0)
        if let d = c.num("duration") { p = min(p, d) }
        return max(0, p)
    }
    /// What the listener hears (lyrics follow this).
    var latencyOffset: Double { -(state?.num("outputLatency") ?? 0) * (playing ? (state?.num("rate") ?? 1) : 0) }
    var audible: Double { max(0, position + latencyOffset) }
}

var sources: [String: Source] = [:]
var shownId: String?
var controls = false
var controlsUntil = Date.distantPast
var titleCardUntil = Date.distantPast
var lastTrackKey = ""
var lineKey = ""
/// Covers uploaded to the host, oldest first. The host keeps a plugin's images within a budget (16 MB decoded) and
/// drops the least recently used, so only the last three are counted on (three of the largest images the host
/// keeps, 1024 × 1024, fit in the budget); an older one is fetched again (from the host's artwork cache) and
/// uploaded again.
var uploadedArt: [String] = []
let uploadedArtKept = 3
var artFor: [String: String] = [:]       // source id → image id uploaded for its current track
var renderedLayout = ""

/// The user's choice would come first (not in settings yet); then the newest `lastActive` that is playing;
/// then the newest that has a track at all.
func chooseSource() -> Source? {
    let live = sources.values.filter { $0.connected && $0.track != nil }
    if let p = live.filter(\.playing).max(by: { $0.lastActive < $1.lastActive }) { return p }
    return live.max(by: { $0.lastActive < $1.lastActive })
}

// MARK: - What to show

func titleRuns(_ s: Source, dim: Bool = false) -> [JSON] {
    let title = s.track?.str("title") ?? "", artist = s.track?.str("artist") ?? ""
    var runs: [JSON] = [["text": title, "weight": "bold", "alpha": dim ? 0.75 : 1]]
    if !artist.isEmpty { runs.append(["text": "  " + artist, "weight": "regular", "alpha": dim ? 0.55 : 0.72]) }
    return runs
}

/// The lyric line for the audible position, as (key, runs, timed). Nil when the title should show instead.
func currentLine(_ s: Source) -> (String, [JSON], Bool)? {
    guard let ly = s.lyrics, ly.str("trackId") == s.trackId, ly.bool("synced") == true else { return nil }
    let lines = ly.objs("lines")
    let pos = s.audible
    guard let i = lines.lastIndex(where: { ($0.num("t") ?? .infinity) <= pos }) else { return nil }
    let line = lines[i]
    // a line is blanked only when the gap from its end to the next line is more than 1.5 s
    if let end = line.num("end") {
        let next = i + 1 < lines.count ? (lines[i + 1].num("t") ?? .infinity) : (s.track?.num("duration") ?? .infinity)
        if next - end > 1.5 && pos >= end { return ("gap:\(i)", [["text": "♪", "alpha": 0.6]], false) }
    }
    let text = line.str("text") ?? ""
    let words = line.objs("words")
    let timed = !words.isEmpty && words.compactMap { $0.str("text") }.joined() == text && s.state?.bool("positionCoarse") != true
    let runs: [JSON] = timed ? words.map { ["text": $0.str("text") ?? "", "t": $0.num("t") ?? 0] } : [["text": text]]
    return ("line:\(i)", runs, timed)
}

func lineItem(_ s: Source, runs: [JSON], timed: Bool, transition: String) -> JSON {
    var item: JSON = ["kind": "text", "id": "line", "width": "flex", "align": "center", "transition": transition,
                      "runs": runs, "gestures": ["tap", "drag"], "alpha": s.playing ? 1 : 0.8]
    if timed, var c = s.clock { c["offset"] = s.latencyOffset; item["clock"] = c }
    return item
}

func artItem(_ s: Source) -> JSON {
    if let img = artFor[s.id] { return ["kind": "image", "id": "art", "imageId": img, "size": 26, "corner": 5, "gestures": ["tap"]] }
    return ["kind": "symbol", "id": "art", "name": "music.note", "size": 16, "gestures": ["tap"]]
}

func can(_ s: Source, _ what: String) -> Bool {
    s.capabilities.contains(what == "toggle" ? "play" : what) && (s.state?.obj("can")?.bool(what == "toggle" ? (s.playing ? "pause" : "play") : what) ?? false)
}

/// Builds the whole region and sends it. Called on every change that matters; text changes are matched by id
/// on the host, so an unchanged line isn't redrawn.
func refresh(force: Bool = false) {
    defer { keepTicking() }
    guard plugin.connected else { return }
    let s = sources[shownId ?? ""]
    guard let s, s.track != nil else {
        if renderedLayout != "empty" { plugin.render([]); renderedLayout = "empty"; lineKey = "" }
        return
    }
    if controls && Date() >= controlsUntil { controls = false }
    let trackKey = "\(s.id)|\(s.trackId ?? "")"
    if trackKey != lastTrackKey {
        lastTrackKey = trackKey
        titleCardUntil = Date().addingTimeInterval(3)
        fetchArt(s)
    }
    var items: [JSON] = [artItem(s)]
    if controls {
        guard force || renderedLayout != "controls" else { return }      // the host runs the clocks meanwhile
        let clock = s.clock ?? ["position": 0, "positionAt": nowMs(), "rate": 0]
        let playing = s.playing
        items.append(["kind": "group", "id": "transport", "style": "pill", "items": [
            ["kind": "button", "id": "prev", "symbol": "backward.fill", "enabled": can(s, "previous")],
            ["kind": "button", "id": "play", "symbol": playing ? "pause.fill" : "play.fill", "enabled": can(s, "toggle")],
            ["kind": "button", "id": "next", "symbol": "forward.fill", "enabled": can(s, "next")],
        ]])
        items.append(["kind": "time", "id": "elapsed", "show": "elapsed", "clock": clock])
        items.append(["kind": "progress", "id": "scrub", "style": "bar", "width": "flex", "clock": clock,
                      "seekable": s.capabilities.contains("seek") && (s.state?.obj("can")?.bool("seek") ?? false)])
        items.append(["kind": "time", "id": "remaining", "show": "remaining", "clock": clock])
        plugin.render(items)
        renderedLayout = "controls"; lineKey = ""
        return
    }
    // the line: a title card for a few seconds after a song change, then lyrics (or the title when there are none)
    var key: String, runs: [JSON], timed = false
    if Date() < titleCardUntil {
        key = "title:\(trackKey)"; runs = titleRuns(s)
    } else if let l = currentLine(s) {
        (key, runs, timed) = l
        key += "|\(trackKey)"
    } else {
        key = "title:\(trackKey)"; runs = titleRuns(s, dim: true)
    }
    key += s.playing ? "" : "|paused"
    guard force || key != lineKey || renderedLayout != "line" else { return }
    let transition = key.hasPrefix("line:") && lineKey.hasPrefix("line:") ? "push" : "fade"
    lineKey = key
    items.append(lineItem(s, runs: runs, timed: timed, transition: transition))
    if let c = s.clock, c["duration"] != nil {
        items.append(["kind": "progress", "id": "pos", "style": "line", "clock": c, "hidden": !s.playing])
    }
    plugin.render(items)
    renderedLayout = "line"
}

func fetchArt(_ s: Source) {
    guard let art = s.track?.obj("artwork"), let artId = art.str("id"), s.capabilities.contains("artwork") else {
        artFor[s.id] = nil; return
    }
    let imageId = "\(s.id)/\(artId)"
    if uploadedArt.contains(imageId) { artFor[s.id] = imageId; return }
    artFor[s.id] = nil
    plugin.topicRequest("media", to: s.id, ["type": "getArtwork", "artworkId": artId, "maxSize": 60]) { r in
        guard r.str("type") == "artwork", let data = r.str("data"), let mime = r.str("mime") else { return }
        plugin.putImage(imageId, mime: mime, base64: data) { ok in
            guard ok else { return }
            uploadedArt.removeAll { $0 == imageId }
            uploadedArt.append(imageId)
            if uploadedArt.count > uploadedArtKept { uploadedArt.removeFirst(uploadedArt.count - uploadedArtKept) }
            if s.track?.obj("artwork")?.str("id") == artId { artFor[s.id] = imageId; refresh(force: true) }
        }
    }
}

// MARK: - Commands

func command(_ type: String, _ extra: JSON = [:]) {
    guard let id = shownId else { return }
    var m = extra; m["type"] = type
    plugin.topicRequest("media", to: id, m) { r in
        if r.str("type") == "error", let msg = r.str("message") { plugin.toast(msg) }
    }
}

func showControls(_ on: Bool) {
    controls = on
    controlsUntil = Date().addingTimeInterval(6)
    refresh(force: true)
}

plugin.onGesture = { item, kind, dx in
    switch (item, kind) {
    case ("art", "tap"), ("line", "tap"): showControls(!controls)
    case ("line", "dragEnded"):
        if dx < -60 { command("next") } else if dx > 60 { command("previous") }
    default: break
    }
}
plugin.onPress = { item in
    controlsUntil = Date().addingTimeInterval(6)
    switch item {
    case "prev": command("previous")
    case "play": command("togglePlay")
    case "next": command("next")
    default: break
    }
}
plugin.onSeek = { _, fraction, phase in
    controlsUntil = Date().addingTimeInterval(6)
    guard phase == "ended", let d = sources[shownId ?? ""]?.track?.num("duration") else { return }
    command("seek", ["position": max(0, min(1, fraction)) * d])
}

// MARK: - The topic

plugin.onPublishers = { topic, list in
    guard topic == "media" else { return }
    let ids = Set(list.compactMap { $0.str("id") })
    for p in list {
        guard let id = p.str("id") else { continue }
        let s = sources[id] ?? Source(id: id)
        s.name = p.str("name") ?? id
        s.kind = p.str("kind") ?? ""
        s.capabilities = Set((p.list("capabilities") as? [String]) ?? [])
        s.connected = p.bool("connected") ?? true
        sources[id] = s
    }
    for (id, s) in sources where !ids.contains(id) { s.connected = false; s.state = nil; s.lyrics = nil }
    shownId = chooseSource()?.id
    refresh(force: true)
}
plugin.onTopic = { topic, from, msg in
    guard topic == "media" else { return }
    let s = sources[from] ?? Source(id: from)
    sources[from] = s
    switch msg.str("type") {
    case "state":
        let wasTrack = s.trackId
        s.state = msg
        if s.trackId != wasTrack, s.lyrics?.str("trackId") != s.trackId { s.lyrics = nil }
    case "lyrics": s.lyrics = msg
    default: return
    }
    let was = shownId
    shownId = chooseSource()?.id
    refresh(force: shownId != was || msg.str("type") == "state")
}
plugin.onWelcome = { _ in renderedLayout = ""; lineKey = ""; lastTrackKey = ""; uploadedArt = []; artFor = [:] }
plugin.onDisconnect = { sources = [:]; shownId = nil }

// Line changes, the end of the title card and the controls folding away come from the clock, not from messages,
// so a 10 Hz timer runs while one of them can happen, and stops when nothing moves (paused, nothing shown).
var ticker: Timer?
func keepTicking() {
    let s = sources[shownId ?? ""]
    let moving = (s?.playing ?? false) || Date() < titleCardUntil || controls
    if moving, ticker == nil {
        ticker = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in refresh() }
    } else if !moving, let t = ticker {
        t.invalidate(); ticker = nil
    }
}
signal(SIGPIPE, SIG_IGN)
plugin.start()
RunLoop.main.run()
