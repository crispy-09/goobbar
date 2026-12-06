// GoobBar's media plugin: now playing and synced lyrics, for whichever media source is shown. A separate
// program, started by GoobBar. It reads the `media` topic (the media source contract's messages, carried by
// the host), decides which source to follow and what to show, and describes it; the host draws it and runs the
// clocks (progress line, times, word lighting), so nothing is sent while a line is up. The visualiser is drawn
// here, into the fast path's shared memory, from the sound levels a source sends (`media.levels`).
//
// What it shows, after LyricsBar's bar:
//   line      the cover, then the lyric line for the audible position (words lit as they are sung), a title card
//             when a song starts, "NEXT" with the next song near the end, ♪ in instrumental breaks, the title when
//             there are no lyrics; the progress line along the bottom; the visualiser behind the line or beside
//             the cover. Swipe the line for the next or previous song.
//   controls  previous / play / next, times and a seek bar, and buttons for like, up next and the source (the
//             player's own volume and speed when switched on; what doesn't fit a narrow region is left out).
//   queue     what plays next, as pills; tap one to play it, swipe them to page.
//   sources   the connected sources; tap one to show it.
//   idle      a dim note when a source is there but has nothing loaded; nothing at all without a source.
import Foundation
import ImageIO

let plugin = GoobBarPlugin(id: "dev.goob.bar.media", name: "Now Playing", version: "0.2")
plugin.region = ["min": 300, "ideal": 1000, "max": 1000, "priority": 80]
plugin.topics = ["media"]

// MARK: - Settings (shown under "Now Playing" in GoobBar's menu; the host keeps the values)

func choice(_ key: String, _ title: String, _ def: String, _ options: [(String, String)], section: String) -> JSON {
    ["key": key, "title": title, "kind": "choice", "default": def, "section": section,
     "options": options.map { ["value": $0.0, "title": $0.1] }]
}
func toggle(_ key: String, _ title: String, _ def: Bool, section: String) -> JSON {
    ["key": key, "title": title, "kind": "switch", "default": def, "section": section]
}
plugin.settings = [
    toggle("words", "Light Up Each Word", true, section: "Lyrics"),
    choice("lead", "Show Lines", "0.35", [("0", "On Time"), ("0.2", "0.2 s Early"), ("0.35", "0.35 s Early")], section: "Lyrics"),
    choice("align", "Line Position", "center", [("center", "Centred"), ("left", "Left")], section: "Lyrics"),
    toggle("titleCard", "Title When a Song Starts", true, section: "Lyrics"),
    toggle("upNext", "Next Song Near the End", true, section: "Lyrics"),
    toggle("progress", "Progress Line", true, section: "Bar"),
    choice("visualiser", "Visualiser", "behind", [("off", "Off"), ("behind", "Behind the Line"), ("compact", "Beside the Cover")], section: "Bar"),
    // how strongly the bars answer the levels: Medium (the default) keeps quiet passages low and moves more calmly
    choice("vizSensitivity", "Visualiser Sensitivity", "medium", [("low", "Low"), ("medium", "Medium"), ("high", "High")], section: "Bar"),
    toggle("artColour", "Colour From the Artwork", false, section: "Bar"),
    // LyricsBar's: 2 s after a pause the line gives way to the title and artist (pushed up, as every change), and
    // the lyric line comes back on play. Only a value the user chose is stored by the host, so a bar that never
    // set this follows the default, and a choice made (The Line) is kept.
    choice("paused", "While Paused", "title", [("title", "Title and Artist"), ("lyrics", "The Line"), ("controls", "Controls")], section: "Bar"),
    choice("coverPaused", "Cover While Paused", "10", [("10", "Dims After 10 s"), ("60", "Dims After a Minute"), ("never", "Stays")], section: "Bar"),
    choice("tap", "Tap on the Line", "pause", [("pause", "Play or Pause"), ("controls", "Show Controls"), ("none", "Nothing")], section: "Bar"),
    choice("hold", "Hold on the Line", "controls", [("controls", "Show Controls"), ("pause", "Play or Pause"), ("none", "Nothing")], section: "Bar"),
    toggle("swipe", "Swipe for Next and Previous", true, section: "Bar"),
    toggle("lineLike", "Like Button Beside the Line", false, section: "Bar"),
    toggle("library", "Library Button", true, section: "Bar"),
    toggle("queue", "Up Next", true, section: "Controls"),
    toggle("queueEdit", "Edit Up Next", true, section: "Controls"),
    toggle("like", "Like Button", true, section: "Controls"),
    // off by default: the strip's Volume is the Mac's, and these crowd the controls (new keys, so a value stored
    // for the earlier switches, which were on by default, doesn't carry over)
    toggle("controlsVolume", "Player Volume in the Controls", false, section: "Controls"),
    toggle("controlsSpeed", "Playback Speed in the Controls", false, section: "Controls"),
    toggle("chooser", "Choose the Source", true, section: "Controls"),
    toggle("preferMusic", "Music Players Before Others", true, section: "Sources"),
    toggle("rememberSource", "Remember the Chosen Source", true, section: "Sources"),
]
var opts: JSON = [:]
func on(_ k: String) -> Bool { (opts[k] as? Bool) ?? (plugin.settings.first { $0.str("key") == k }?.bool("default") ?? false) }
func pick(_ k: String) -> String { (opts[k] as? String) ?? (plugin.settings.first { $0.str("key") == k }?.str("default") ?? "") }

// MARK: - Sources

/// What the plugin knows about one source.
final class Source {
    let id: String
    var name = "", kind = "", capabilities: Set<String> = [], connected = false
    var state: JSON?
    var lyrics: JSON?
    var queue: JSON?
    init(id: String) { self.id = id }

    var track: JSON? { state?.obj("track") }
    var trackId: String? { track?.str("id") }
    var playing: Bool { state?.str("playback") == "playing" }
    var lastActive: Double { state?.num("lastActive") ?? 0 }
    var rate: Double { state?.num("rate") ?? 1 }
    /// `state.track.liked`, when the source has `like` and knows it.
    var liked: Bool? { capabilities.contains("like") ? track?.bool("liked") : nil }
    var volume: Double? { capabilities.contains("volume") ? state?.num("volume") : nil }
    var duration: Double? { track?.num("duration") }

    /// The contract's clock, with its clamping rules: a positionAt in the future is taken as now.
    var clock: JSON? {
        guard let s = state, let t = track else { return nil }
        let r = playing ? rate : 0
        var at = s.num("positionAt") ?? nowMs()
        if at > nowMs() { at = nowMs() }
        var c: JSON = ["position": s.num("position") ?? 0, "positionAt": at, "rate": r]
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
    /// The offset from the player's position to what the lyrics follow: the sound (outputLatency) plus the user's
    /// "show lines early".
    var lyricOffset: Double { -(state?.num("outputLatency") ?? 0) * (playing ? rate : 0) + (Double(pick("lead")) ?? 0) }
    var lyricPosition: Double { max(0, position + lyricOffset) }
    func can(_ what: String) -> Bool { state?.obj("can")?.bool(what) ?? false }

    /// The queue item after the one playing, from the pushed window.
    var nextInQueue: JSON? {
        guard let q = queue, let cur = q.num("current"), let off = q.num("offset") else { return nil }
        let items = q.objs("items"), i = Int(cur - off) + 1
        return items.indices.contains(i) ? items[i] : nil
    }
}

var sources: [String: Source] = [:]
var shownId: String?
/// The user's choice in the source chooser: shown while it is connected, whatever else plays. With "Remember the
/// Chosen Source" it is kept (in this plugin's own preferences) and holds again when that source comes back.
var pinnedId: String? = on("rememberSource") ? UserDefaults.standard.string(forKey: "pinnedSource") : nil {
    didSet { if on("rememberSource") { UserDefaults.standard.set(pinnedId, forKey: "pinnedSource") } }
}

/// The user's choice first; then, with "Music Players Before Others", a music player (`library`, `streaming`)
/// that is playing before anything else that is (the `system` source, where browsers' sound shows up); then the
/// newest `lastActive` that is playing; then the newest with a track at all.
func chooseSource() -> Source? {
    if let p = pinnedId, let s = sources[p], s.connected { return s }
    let live = sources.values.filter { $0.connected && $0.track != nil }
    let playing = live.filter(\.playing)
    if on("preferMusic"), let p = playing.filter({ ["library", "streaming"].contains($0.kind) }).max(by: { $0.lastActive < $1.lastActive }) { return p }
    if let p = playing.max(by: { $0.lastActive < $1.lastActive }) { return p }
    return live.max(by: { $0.lastActive < $1.lastActive })
}
var connectedSources: [Source] { sources.values.filter(\.connected).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending } }

// MARK: - What is on the bar

enum Mode { case line, controls, queue, sources }
var mode = Mode.line
var modeUntil = Date.distantPast
var titleCardUntil = Date.distantPast
var lastTrackKey = ""
var lineKey = "", lineTransition = "fade"
/// After a swipe: the direction the next title comes in from.
var pendingSlide: (String, Date)?
var pausedSince: Date?
/// The controls were opened by "While paused: Controls" (they stay while paused, and close on play).
var pausedControls = false
/// Bumped when an edit of Up Next failed, so the host redraws the strip from the source's queue even if the
/// cells look the same as before the finger moved them.
var stripRevision = 0
/// The volume the finger left the slider at, until the source's state catches up.
var volumeShown: Double?
var lastVolumeSent = 0.0
var regionWidth = 988.0
var visible = true
var lastSent: [JSON] = []
var sentBackground: String?

/// Covers uploaded to the host, oldest first. The host keeps a plugin's images within a budget (16 MB decoded) and
/// drops the least recently used, so only the last three are counted on; an older one is fetched again (from the
/// host's artwork cache) and uploaded again.
var uploadedArt: [String] = []
let uploadedArtKept = 3
var artFor: [String: String] = [:]       // source id → image id uploaded for its current track
var artColour: [String: String] = [:]    // image id → a colour taken from it

// colours: the suite's accent (from the host), or the cover's when the user asks for it
var themeAccent = "#58a6ff"
var accent: String {
    if on("artColour"), let s = sources[shownId ?? ""], let img = artFor[s.id], let c = artColour[img] { return c }
    return themeAccent
}

func titleRuns(_ s: Source, dim: Bool = false) -> [JSON] {
    let title = s.track?.str("title") ?? "", artist = s.track?.str("artist") ?? ""
    var runs: [JSON] = [["text": title, "weight": "semibold", "alpha": dim ? 0.8 : 1]]
    if !artist.isEmpty { runs.append(["text": "   " + artist, "weight": "regular", "alpha": 0.6]) }
    return runs
}

/// A queue item as a title line (the same runs the title card has once it plays, so a swipe that landed on it
/// and the title card that follows are the same text).
func itemRuns(_ it: JSON?) -> [JSON]? {
    guard let it, let t = it.str("title"), !t.isEmpty else { return nil }
    var runs: [JSON] = [["text": t, "weight": "semibold", "alpha": 1]]
    if let a = it.str("artist"), !a.isEmpty { runs.append(["text": "   " + a, "weight": "regular", "alpha": 0.6]) }
    return runs
}

/// Near the end of a song: its title, then NEXT and the next song (LyricsBar's outro card); the title alone when
/// the next song isn't known, as LyricsBar does.
func outroRuns(_ s: Source) -> [JSON]? {
    guard on("upNext"), s.playing, let d = s.duration, d > 20 else { return nil }
    let left = d - s.position
    guard left <= 8, left > 0.3 else { return nil }
    var runs = titleRuns(s)
    guard let n = s.nextInQueue, let nt = n.str("title") else { return runs }
    runs.append(["text": "        NEXT  ", "weight": "bold", "alpha": 0.45, "size": 10])
    runs.append(["text": nt, "weight": "semibold", "alpha": 0.85])
    if let a = n.str("artist"), !a.isEmpty { runs.append(["text": "   " + a, "weight": "regular", "alpha": 0.45]) }
    return runs
}

/// The lyric line for the lyric position, as (key, runs, timed). Nil when the title should show instead.
func currentLine(_ s: Source) -> (String, [JSON], Bool)? {
    guard let ly = s.lyrics, ly.str("trackId") == s.trackId, ly.bool("synced") == true else { return nil }
    let lines = ly.objs("lines")
    let pos = s.lyricPosition
    // music without words shows ♪ (LyricsBar's): before the first line, on a line that is empty or only a note
    // (sources mark instrumental parts that way; GoobMusic's lyrics panel draws such a line as ♪), and after a
    // line's `end` when the next line is more than 1.5 s away
    let note: [JSON] = [["text": "♪"]]
    guard !lines.isEmpty else { return nil }
    guard let i = lines.lastIndex(where: { ($0.num("t") ?? .infinity) <= pos }) else { return ("gap:start", note, false) }
    let line = lines[i]
    if let end = line.num("end") {
        let next = i + 1 < lines.count ? (lines[i + 1].num("t") ?? .infinity) : (s.duration ?? .infinity)
        if next - end > 1.5 && pos >= end { return ("gap:\(i)", note, false) }
    }
    let text = line.str("text") ?? ""
    if isBreak(text) { return ("gap:\(i)", note, false) }
    let words = line.objs("words")
    let timed = on("words") && !words.isEmpty && words.compactMap { $0.str("text") }.joined() == text && s.state?.bool("positionCoarse") != true
    let runs: [JSON] = timed ? words.map { ["text": $0.str("text") ?? "", "t": $0.num("t") ?? 0] } : [["text": text]]
    return ("line:\(i)", runs, timed)
}

/// A lyric line with nothing to sing: empty, blank, or only music notes.
func isBreak(_ text: String) -> Bool {
    text.unicodeScalars.allSatisfy { CharacterSet.whitespacesAndNewlines.contains($0) || "♪♫♬♩🎵🎶".unicodeScalars.contains($0) }
}

func artItem(_ s: Source?, dim: Bool) -> JSON {
    var item: JSON
    if let s, let img = artFor[s.id] { item = ["kind": "image", "id": "art", "imageId": img, "size": 26, "corner": 5] }
    else { item = ["kind": "symbol", "id": "art", "name": "music.note", "size": 15, "width": 30] }
    item["gestures"] = ["tap", "hold"]
    item["alpha"] = dim ? 0.45 : 1
    return item
}

func button(_ id: String, symbol: String, enabled: Bool = true, size: Double = 13) -> JSON {
    ["kind": "button", "id": id, "symbol": symbol, "enabled": enabled, "size": size]
}

/// The like button: an outline heart, or a filled one in the accent when the song is liked.
func likeButton(_ s: Source) -> JSON? {
    guard let l = s.liked else { return nil }
    var b = button("like", symbol: l ? "heart.fill" : "heart")
    if l { b["color"] = accent }
    return b
}

/// The buttons on the right of the controls: like, speed, up next, the source; only what the source and the
/// settings allow.
func extras(_ s: Source, speed: Bool) -> JSON? {
    var items: [JSON] = []
    if on("like"), let b = likeButton(s) { items.append(b) }
    if speed {
        let r = s.rate
        let t = (r * 100).rounded() == 100 ? "1×" : String(format: "%g×", (r * 100).rounded() / 100)
        items.append(["kind": "button", "id": "speed", "title": t, "width": 52])
    }
    if on("queue"), s.capabilities.contains("queue") {
        items.append(button("upnext", symbol: "text.line.first.and.arrowtriangle.forward", enabled: s.nextInQueue != nil))
    }
    if on("chooser"), connectedSources.count > 1 { items.append(button("sources", symbol: "music.note.list")) }
    return items.isEmpty ? nil : ["kind": "group", "id": "extras", "items": items, "gap": 12]
}

/// How long the cover stays bright (and stays as the background) after pausing; nil: always.
var coverPausedLimit: Double? { Double(pick("coverPaused")) }

/// The song before this one, from the queue window.
func previousInQueue(_ s: Source) -> JSON? {
    guard let q = s.queue, let cur = q.num("current"), let off = q.num("offset") else { return nil }
    let items = q.objs("items"), i = Int(cur - off) - 1
    return items.indices.contains(i) ? items[i] : nil
}

/// After a swipe the host shows the song it landed on; the line is kept as it was until the song changes (at
/// most 4 s), so nothing of the old song comes back in between.
var swipeHold: (track: String, until: Date)?

/// Everything in the region for the current mode.
func describe() -> [JSON] {
    guard let s = sources[shownId ?? ""], s.track != nil else {
        // a source is there but has nothing loaded: a dim note (tap to play); no source at all: nothing
        guard let any = connectedSources.first else { return [] }
        _ = any
        return [["kind": "symbol", "id": "idle", "name": "music.note", "size": 15, "width": 30, "alpha": 0.4, "gestures": ["tap"]]]
    }
    let dimArt = !s.playing && coverPausedLimit.map { Date().timeIntervalSince(pausedSince ?? Date()) > $0 } ?? false
    var items: [JSON] = [artItem(s, dim: dimArt)]
    let clock = s.clock ?? ["position": 0, "positionAt": nowMs(), "rate": 0]
    let viz = pick("visualiser")

    switch mode {
    case .controls:
        let seekable = s.capabilities.contains("seek") && s.can("seek") && s.duration != nil
        // what fits: in a narrow region (the strip's ‹ open) the player's volume goes first, then speed, then the
        // times and seek bar, rather than anything being squeezed (widths as the host lays them out)
        var vol = on("controlsVolume") && s.volume != nil
        var speed = on("controlsSpeed") && s.capabilities.contains("rate")
        var times = s.duration != nil
        func need() -> Double {
            let extrasCount = (on("like") && s.liked != nil ? 1 : 0) + (on("queue") && s.capabilities.contains("queue") ? 1 : 0)
                + (on("chooser") && connectedSources.count > 1 ? 1 : 0)
            let extrasW = extrasCount == 0 && !speed ? 0.0 : 12 + 4 + 44 * Double(extrasCount) + (speed ? 52 : 0)
            return 40 + 136 + (times ? 12 + 42 + 8 + 80 + 8 + 42 : 0) + (vol ? 12 + 126 : 0) + extrasW
        }
        if need() > regionWidth { vol = false }
        if need() > regionWidth { speed = false }
        if need() > regionWidth { times = false }
        items.append(["kind": "group", "id": "transport", "gap": 10, "items": [
            button("prev", symbol: "backward.fill", enabled: s.capabilities.contains("previous") && s.can("previous")),
            button("play", symbol: s.playing ? "pause.fill" : "play.fill", enabled: s.capabilities.contains("play") && (s.can("play") || s.can("pause")), size: 15),
            button("next", symbol: "forward.fill", enabled: s.capabilities.contains("next") && s.can("next")),
        ]])
        if times {
            items.append(["kind": "time", "id": "elapsed", "show": "elapsed", "clock": clock, "gap": 12])
            items.append(["kind": "progress", "id": "scrub", "style": "bar", "width": "flex", "clock": clock, "seekable": seekable, "color": accent])
            items.append(["kind": "time", "id": "remaining", "show": "remaining", "clock": clock])
        } else {
            items.append(["kind": "text", "id": "live", "width": "flex", "runs": titleRuns(s, dim: true), "align": "left", "gap": 12])
        }
        if vol, let v = s.volume {
            let sym = v < 0.01 ? "speaker.slash.fill" : v < 0.34 ? "speaker.wave.1.fill" : v < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
            items.append(["kind": "group", "id": "vol", "gap": 12, "items": [
                ["kind": "symbol", "id": "volicon", "name": sym, "size": 11, "width": 26],
                ["kind": "progress", "id": "volume", "style": "bar", "width": 84, "value": volumeShown ?? v, "seekable": true, "color": accent, "gap": 2],
                ["kind": "spacer", "id": "volend", "width": 10, "gap": 0],
            ]])
        }
        if let e = extras(s, speed: speed) { items.append(e) }
        return items

    case .queue:
        items.append(["kind": "group", "id": "back", "items": [button("close", symbol: "chevron.left")], "gap": 10])
        let upcoming = upcomingItems(s)
        if upcoming.isEmpty {
            items.append(["kind": "text", "id": "empty", "text": "Nothing after this song", "align": "left", "width": "flex", "alpha": 0.6, "gap": 12])
        } else {
            // the host scrolls it, flings it, and (with queueEdit) lets a hold move a song or drop it in the bin;
            // a swipe right at the start shows Clear
            let cells: [JSON] = upcoming.map { ["id": "\($0.index)", "title": $0.item.str("title") ?? "", "subtitle": $0.item.str("artist") ?? ""] }
            items.append(["kind": "strip", "id": "upnext", "width": "flex", "gap": 10, "cells": cells, "revision": stripRevision,
                          "edit": on("queueEdit") && s.capabilities.contains("queueEdit")])
        }
        return items

    case .sources:
        items.append(["kind": "group", "id": "back", "items": [button("close", symbol: "chevron.left")], "gap": 10])
        // "Automatic" first: the newest that plays (music players first, with that setting); then each source
        items.append(["kind": "button", "id": "srcauto", "title": "Automatic", "subtitle": "Whatever plays", "width": 130,
                      "selected": pinnedId == nil, "gap": 10])
        for (k, o) in connectedSources.enumerated() {
            let what = o.track == nil ? "Nothing loaded" : o.playing ? "Playing" : "Paused"
            items.append(["kind": "button", "id": "src\(k)", "title": o.name, "subtitle": what, "width": 150,
                          "selected": o.id == pinnedId, "gap": 8])
        }
        return items

    case .line:
        break
    }

    // the line
    if viz == "compact", s.capabilities.contains("levels") {
        items.append(["kind": "surface", "id": "vizc", "pixelWidth": 60, "pixelHeight": 44, "width": 30, "gap": 6])
    }
    let trackKey = "\(s.id)|\(s.trackId ?? "")"
    var key: String, runs: [JSON], timed = false
    let pausedFor = s.playing ? 0 : Date().timeIntervalSince(pausedSince ?? Date())
    if Date() < titleCardUntil {
        key = "title:\(trackKey)"; runs = titleRuns(s)
    } else if let o = outroRuns(s) {
        key = "outro:\(trackKey)"; runs = o
    } else if !s.playing && pausedFor >= 2 && pick("paused") == "title" {
        key = "title:\(trackKey)"; runs = titleRuns(s)
    } else if let l = currentLine(s) {
        (key, runs, timed) = l
        key += "|\(trackKey)"
    } else {
        // no synced lyrics: the title stays as the title card showed it (same text, so nothing moves)
        key = "title:\(trackKey)"; runs = titleRuns(s)
    }
    if key != lineKey {
        // LyricsBar's: every change pushes up from below (lines, ♪, the title card); the end-of-song card and the
        // next song's title after it come in from the right, and after a swipe from the side it went
        if let p = pendingSlide, Date().timeIntervalSince(p.1) < 4, key.hasPrefix("title:") { lineTransition = p.0; pendingSlide = nil }
        else if key.hasPrefix("outro:") { lineTransition = "slideLeft" }
        else if lineKey.hasPrefix("outro:") && key.hasPrefix("title:") { lineTransition = "slideLeft" }
        else { lineTransition = "push" }
        lineKey = key
    }
    var gestures = ["tap", "hold"]
    if on("swipe") { gestures.append("drag") }
    let lineLike = on("lineLike") ? likeButton(s) : nil
    var line: JSON = ["kind": "text", "id": "line", "width": "flex", "align": pick("align") == "left" ? "left" : "center",
                      "transition": lineTransition, "runs": runs, "gestures": gestures, "alpha": s.playing ? 1 : 0.8, "gap": 10]
    if on("swipe") {
        // what the host slides in beside the line while it is dragged (LyricsBar's swipe between songs)
        var sw: JSON = ["current": titleRuns(s), "restart": s.position > 3]
        if let n = itemRuns(s.nextInQueue) { sw["next"] = n }
        if let p = itemRuns(previousInQueue(s)) { sw["previous"] = p }
        line["swipe"] = sw
    }
    if timed, var c = s.clock { c["offset"] = s.lyricOffset; line["clock"] = c }
    // the host holds what a swipe landed on: the line is sent as it was until the song changes
    if let h = swipeHold, h.track == trackKey, Date() < h.until, let held = lastSent.first(where: { $0.str("id") == "line" }) {
        line = held
    } else if swipeHold != nil, swipeHold!.track != trackKey || Date() >= swipeHold!.until { swipeHold = nil }
    items.append(line)
    if var b = lineLike { b["gap"] = 4; b["alpha"] = s.liked == true ? 1 : 0.6; items.append(b) }
    if on("progress"), s.duration != nil {
        items.append(["kind": "progress", "id": "pos", "style": "line", "clock": clock, "hidden": !s.playing, "color": accent])
    }
    if viz == "behind", s.capabilities.contains("levels") {
        // one pixel a point across (the bars are whole points wide anyway), two down: half the bytes of a full frame
        // as wide as the host draws it: for this plugin the whole bar, under the strip too (`behindWidth`)
        items.insert(["kind": "surface", "id": "viz", "place": "behind", "pixelWidth": Int(behindWidth), "pixelHeight": 60], at: 0)
    }
    return items
}

func upcomingItems(_ s: Source) -> [(index: Int, item: JSON)] {
    guard let q = s.queue, let cur = q.num("current"), let off = q.num("offset") else { return [] }
    return q.objs("items").enumerated().compactMap { i, it in
        let index = Int(off) + i
        return Double(index) > cur ? (index, it) : nil
    }
}

/// Works out what to show and sends it when it differs from what was sent last. Called on every message and
/// by the ticker while something can change with time.
func refresh() {
    defer { keepTicking() }
    guard plugin.connected else { return }
    syncLibraryButton()
    if mode != .line, Date() >= modeUntil, !(mode == .controls && pausedControls) { mode = .line }
    let s = sources[shownId ?? ""]
    if let s, s.track != nil {
        let trackKey = "\(s.id)|\(s.trackId ?? "")"
        if trackKey != lastTrackKey {
            lastTrackKey = trackKey
            titleCardUntil = on("titleCard") ? Date().addingTimeInterval(3) : .distantPast
            fetchArt(s)
        }
        if s.playing { pausedSince = nil } else if pausedSince == nil { pausedSince = Date() }
        // "While paused: Controls": the controls open after 2 s of pause and stay while paused
        if pick("paused") == "controls", !s.playing, Date().timeIntervalSince(pausedSince!) >= 2, mode == .line { mode = .controls; pausedControls = true }
        if s.playing, pausedControls { pausedControls = false; if mode == .controls { mode = .line } }
    } else { pausedControls = false; if mode != .line { mode = .line } }
    let items = describe()
    if !(items as NSArray).isEqual(to: lastSent) {
        plugin.render(items)
        lastSent = items
    }
    // the cover as the bar's background (used when GoobBar's Background is Album Art): while playing and while
    // the cover stays bright after a pause
    var bg: String?
    if let s, let img = artFor[s.id], s.track != nil,
       s.playing || coverPausedLimit.map({ Date().timeIntervalSince(pausedSince ?? Date()) <= $0 }) ?? true { bg = img }
    if bg != sentBackground {
        sentBackground = bg
        plugin.request(["type": "background", "imageId": bg ?? NSNull()])
    }
    Visualiser.shared.update()
}
func fetchArt(_ s: Source) {
    guard let art = s.track?.obj("artwork"), let artId = art.str("id"), s.capabilities.contains("artwork") else {
        artFor[s.id] = nil; return
    }
    let imageId = "\(s.id)/\(artId)"
    if uploadedArt.contains(imageId) { artFor[s.id] = imageId; return }
    // keep the old cover until the new one is there (LyricsBar does the same), unless it belongs to another source
    plugin.topicRequest("media", to: s.id, ["type": "getArtwork", "artworkId": artId, "maxSize": 60]) { r in
        guard r.str("type") == "artwork", let data = r.str("data"), let mime = r.str("mime") else {
            if s.track?.obj("artwork")?.str("id") == artId { artFor[s.id] = nil; refresh() }
            return
        }
        if artColour[imageId] == nil, let d = Data(base64Encoded: data), let c = coverColour(d) { artColour[imageId] = c }
        plugin.putImage(imageId, mime: mime, base64: data) { ok in
            guard ok else { return }
            uploadedArt.removeAll { $0 == imageId }
            uploadedArt.append(imageId)
            if uploadedArt.count > uploadedArtKept {
                for old in uploadedArt.prefix(uploadedArt.count - uploadedArtKept) { artColour[old] = nil }
                uploadedArt.removeFirst(uploadedArt.count - uploadedArtKept)
            }
            if s.track?.obj("artwork")?.str("id") == artId { artFor[s.id] = imageId; refresh() }
        }
    }
    // no cover yet for this song: the note, after a moment (not at once, so a quick change doesn't flash it)
    DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
        if s.track?.obj("artwork")?.str("id") == artId, artFor[s.id] != imageId { artFor[s.id] = nil; refresh() }
    }
}

/// A colour from a cover for tinting (LyricsBar's): its average, with the saturation capped so it reads as a tint
/// and the brightness lifted enough to show on the dark bar.
func coverColour(_ data: Data) -> String? {
    guard let src = CGImageSourceCreateWithData(data as CFData, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
    var px = [UInt8](repeating: 0, count: 4)
    guard let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    ctx.interpolationQuality = .medium
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    let r = Double(px[0]) / 255, g = Double(px[1]) / 255, b = Double(px[2]) / 255
    let mx = max(r, g, b), mn = min(r, g, b), d = mx - mn
    var h = 0.0
    if d > 0 {
        if mx == r { h = ((g - b) / d).truncatingRemainder(dividingBy: 6) } else if mx == g { h = (b - r) / d + 2 } else { h = (r - g) / d + 4 }
        h /= 6; if h < 0 { h += 1 }
    }
    let sat = min(0.38, (mx > 0 ? d / mx : 0) * 0.85), bri = min(0.88, max(0.68, mx * 1.5))
    // HSB back to RGB
    let i = Int(h * 6) % 6, f = h * 6 - Double(Int(h * 6))
    let p = bri * (1 - sat), q = bri * (1 - f * sat), t = bri * (1 - (1 - f) * sat)
    let (R, G, B): (Double, Double, Double) = [(bri, t, p), (q, bri, p), (p, bri, t), (p, q, bri), (t, p, bri), (bri, p, q)][i]
    return String(format: "#%02x%02x%02x", Int(R * 255), Int(G * 255), Int(B * 255))
}

// MARK: - The Library button (in the host's strip, right of the system's buttons, as on LyricsBar)

/// The source whose window the Library button opens: the one shown if it has a window to show (`show`), else a
/// connected music library that has.
var libraryFor: String? {
    guard on("library") else { return nil }
    if let s = sources[shownId ?? ""], s.capabilities.contains("show") { return s.id }
    return sources.values.filter { $0.connected && $0.capabilities.contains("show") }.map(\.id).sorted().first
}
var libraryShown: Bool?
func syncLibraryButton() {
    let want = libraryFor != nil
    guard plugin.connected, want != libraryShown else { return }
    libraryShown = want
    plugin.stripButtons(want ? [["id": "library", "symbol": "books.vertical.fill"]] : [])
}

// MARK: - Commands

func command(_ type: String, _ extra: JSON = [:], to id: String? = nil) {
    guard let id = id ?? shownId else { return }
    var m = extra; m["type"] = type
    plugin.topicRequest("media", to: id, m) { r in
        if r.str("type") == "error", let msg = r.str("message") {
            // an edit that failed may have been drawn already: redraw the strip from the source's queue
            if type.hasSuffix("QueueItem") || type == "clearQueue" { stripRevision += 1 }
            if r.str("code") == "stale" { plugin.topicRequest("media", to: id, ["type": "getQueue", "offset": 0, "limit": 200]) { q in
                if q.str("type") == "queue" { sources[id]?.queue = q; refresh() } } }
            plugin.toast(msg)
            refresh()
        }
    }
}

func setMode(_ m: Mode, for seconds: Double) {
    mode = m
    modeUntil = Date().addingTimeInterval(seconds)
    refresh()
}
func bump() { if mode == .controls { modeUntil = Date().addingTimeInterval(8) } else if mode != .line { modeUntil = Date().addingTimeInterval(15) } }

func lineAction(_ what: String) {
    switch what {
    case "pause": command("togglePlay")
    case "controls": setMode(mode == .controls ? .line : .controls, for: 8)
    default: break
    }
}

plugin.onGesture = { item, kind, dx in
    switch (item, kind) {
    case ("art", "tap"): setMode(mode == .line ? .controls : .line, for: 8)
    case ("art", "hold"): if on("chooser"), connectedSources.count > 1 { setMode(.sources, for: 15) }
    case ("idle", "tap"): if let s = connectedSources.first(where: { $0.capabilities.contains("play") }) { command("play", to: s.id) }
    case ("line", "tap"): lineAction(pick("tap"))
    case ("line", "hold"): lineAction(pick("hold"))
    case ("line", "dragEnded"):
        // the host's thresholds (TextItem): past 60 pt it lands; to the right, with more than 3 s played, the
        // first 150 pt are ↶ (from the top) and further is the song before
        guard on("swipe"), let s = sources[shownId ?? ""] else { return }
        let trackKey = "\(s.id)|\(s.trackId ?? "")"
        if dx < -60 {
            pendingSlide = ("slideLeft", Date()); swipeHold = (trackKey, Date().addingTimeInterval(4)); command("next")
        } else if dx > 60 {
            if s.position > 3 && dx <= 150 {
                command("seek", ["position": 0])
                titleCardUntil = on("titleCard") ? Date().addingTimeInterval(3) : .distantPast
                lineKey = ""; refresh()
            } else {
                pendingSlide = ("slideRight", Date()); swipeHold = (trackKey, Date().addingTimeInterval(4))
                // the song before, even when "previous" alone would only restart this one (LyricsBar's way)
                if s.position > 3 {
                    command("seek", ["position": 0])
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { command("previous", to: s.id) }
                } else { command("previous") }
            }
        }
    default: break
    }
}
plugin.onStrip = { item, action, e in
    bump()
    guard item == "upnext", let s = sources[shownId ?? ""] else { return }
    switch action {
    case "clear": command("clearQueue"); return
    case "interact": return                                // the finger is on it: bump() above keeps it open
    default: break
    }
    // a cell's id is its item's index in the whole queue
    guard let cell = e.str("cell"), let index = Int(cell) else { return }
    let upcoming = upcomingItems(s)
    let itemId = upcoming.first { $0.index == index }?.item.str("id") ?? ""
    switch action {
    case "tap":
        command("playQueueItem", ["index": index, "itemId": itemId])
        setMode(.line, for: 0)
    case "remove":
        command("removeQueueItem", ["index": index, "itemId": itemId])
    case "move":
        // `to` is a place among the cells, which start right after the playing item
        guard let to = e.num("to").map(Int.init), let first = upcoming.first?.index else { return }
        command("moveQueueItem", ["index": index, "itemId": itemId, "to": first + to])
    default: break
    }
}
plugin.onPress = { item in
    // the Library button in the host's strip: the source's own window comes to the front
    // (`toggle`: pressed again while the window is in front, it goes away; a source from before `toggle` shows it)
    if item == "library" { if let id = libraryFor { command("show", ["toggle": true], to: id) }; return }
    bump()
    guard let s = sources[shownId ?? ""] else { return }
    switch item {
    case "prev": command("previous")
    case "play": command("togglePlay")
    case "next": command("next")
    case "like":
        guard let l = s.liked else { return }
        command("setLiked", ["liked": !l, "trackId": s.trackId ?? ""])
    case "speed":
        let steps = [1.0, 1.25, 1.5, 1.75, 2]
        command("setRate", ["rate": steps.first { $0 > s.rate + 0.01 } ?? steps[0]])
    case "upnext": setMode(.queue, for: 15)
    case "sources": setMode(.sources, for: 15)
    case "close": setMode(.line, for: 0)
    default:
        if item.hasPrefix("q"), let i = Int(item.dropFirst()), let it = upcomingItems(s).first(where: { $0.index == i }) {
            command("playQueueItem", ["index": i, "itemId": it.item.str("id") ?? ""])
            setMode(.line, for: 0)
        } else if item == "srcauto" {
            pinnedId = nil
            shownId = chooseSource()?.id
            setMode(.line, for: 0)
        } else if item.hasPrefix("src"), let k = Int(item.dropFirst(3)), connectedSources.indices.contains(k) {
            pinnedId = connectedSources[k].id
            shownId = chooseSource()?.id
            setMode(.line, for: 0)
        }
    }
}
plugin.onSeek = { item, fraction, phase in
    bump()
    if item == "volume" {
        // as the finger moves, at most 10 a second; the last one when it lets go
        let v = max(0, min(1, fraction)), now = Date().timeIntervalSince1970
        volumeShown = v
        if phase == "ended" || now - lastVolumeSent > 0.1 { lastVolumeSent = now; command("setVolume", ["volume": (v * 100).rounded() / 100]) }
        if phase != "moved" { DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { volumeShown = nil; refresh() } }
        return
    }
    guard phase == "ended", let d = sources[shownId ?? ""]?.duration else { return }
    command("seek", ["position": max(0, min(1, fraction)) * d])
}

// MARK: - The topic, settings, theme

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
    for (id, s) in sources where !ids.contains(id) { s.connected = false; s.state = nil; s.lyrics = nil; s.queue = nil }
    // without "Remember", a choice lasts only while that source is there
    if !on("rememberSource"), let p = pinnedId, !(sources[p]?.connected ?? false) { pinnedId = nil }
    shownId = chooseSource()?.id
    refresh()
}
plugin.onTopic = { topic, from, msg in
    guard topic == "media" else { return }
    let s = sources[from] ?? Source(id: from)
    sources[from] = s
    switch msg.str("type") {
    case "levels":
        if from == shownId, let bands = msg.list("bands")?.compactMap({ ($0 as? NSNumber)?.doubleValue }), (8...64).contains(bands.count) {
            // `at` is when this sound reaches the output; it is heard outputLatency later (the contract's "Sound levels")
            let heard = (msg.num("at") ?? nowMs()) + (s.state?.num("outputLatency") ?? 0) * 1000
            Visualiser.shared.levels(bands, at: heard)
        }
        return
    case "state":
        let wasTrack = s.trackId
        s.state = msg
        // any state but `playing` (buffering too) is silence, even if the final all-zero levels message was dropped
        if !s.playing, s.id == shownId { Visualiser.shared.silence() }
        if s.trackId != wasTrack, s.lyrics?.str("trackId") != s.trackId { s.lyrics = nil }
    case "lyrics": s.lyrics = msg
    case "queue":
        if let old = s.queue?.num("revision"), let new = msg.num("revision"), new < old { return }
        s.queue = msg
    default: return
    }
    shownId = chooseSource()?.id
    refresh()
}
plugin.onSettings = { values in
    let remembered = on("rememberSource")
    opts = values
    if remembered != on("rememberSource") { UserDefaults.standard.set(on("rememberSource") ? pinnedId : nil, forKey: "pinnedSource") }
    syncTopics()
    shownId = chooseSource()?.id
    lineKey = ""; refresh()
}
plugin.onTheme = { t in
    if let a = t.str("accent") { themeAccent = a }
    refresh()
}
/// How wide the visualiser behind the line is drawn: the region, or (the host lets its own plugins) the whole bar.
var behindWidth = 988.0
plugin.onSize = { w, shown in
    // the surface is made again only when its width changes: ‹ opening narrows the region but not the bar
    let b = max(1, min(2000, plugin.behindWidth))
    if b != behindWidth || shown != visible { behindWidth = b; Visualiser.shared.reset() }
    regionWidth = w; visible = shown
    refresh()
}
/// Sound levels only while a visualiser is on and the bar is seen (not while the display sleeps or another app
/// has the bar), so the source stops sending them.
func syncTopics() {
    let topics = pick("visualiser") != "off" && visible ? ["media", "media.levels"] : ["media"]
    if topics != plugin.topics {
        plugin.topics = topics
        plugin.request(["type": "subscribe", "topics": topics])
    }
}
plugin.onVisible = { v in visible = v; syncTopics(); Visualiser.shared.update() }
plugin.onReleased = { item, b in Visualiser.shared.released(item, b) }
plugin.onWelcome = { _ in
    lastSent = []; lineKey = ""; lastTrackKey = ""; uploadedArt = []; artFor = [:]; artColour = [:]; sentBackground = nil
    libraryShown = nil
    plugin.topics = ["media"]; Visualiser.shared.reset()
}
plugin.onDisconnect = { sources = [:]; shownId = nil; Visualiser.shared.reset() }

// MARK: - The visualiser (fast path)

/// Bars from the shown source's sound levels, drawn into shared memory the host puts on the bar. Only while that
/// source plays, the bar is visible and the setting is on; it settles to nothing when the music stops, then rests.
final class Visualiser {
    static let shared = Visualiser()
    private var surfaces: [String: GoobBarPlugin.Surface] = [:]
    private var asked: Set<String> = []
    private var current: [Double] = []
    private var target: [Double] = []
    private var lastLevels = Date.distantPast
    private var timer: Timer?
    private var drewEmpty = true

    /// The item to draw into now ("viz" behind the line, "vizc" beside the cover), if any.
    private var item: (id: String, w: Int, h: Int, bars: Int)? {
        guard mode == .line, let s = sources[shownId ?? ""], s.capabilities.contains("levels"), s.track != nil else { return nil }
        switch pick("visualiser") {
        case "behind": return ("viz", Int(behindWidth), 60, 48)
        case "compact": return ("vizc", 60, 44, 5)
        default: return nil
        }
    }

    func reset() { contexts = [:]; surfaces = [:]; asked = []; current = []; target = []; pending = []; timer?.invalidate(); timer = nil; drewEmpty = true }

    /// Frames are drawn as levels arrive (about 30 a second), so there is no timer of its own while music plays;
    /// the timer only lets the bars fall when the levels stop coming.
    /// Levels waiting for the moment they are heard (a source with output latency sends them ahead of the sound).
    private var pending: [(at: Double, bands: [Double])] = []
    func levels(_ bands: [Double], at: Double) {
        if at <= nowMs() + 16 { show(bands); return }
        pending.append((at, bands))
        if pending.count > 120 { pending.removeFirst(pending.count - 120) }   // 4 s of levels at most
        update()
    }
    func silence() { pending = []; target = []; update() }
    private func show(_ bands: [Double]) {
        target = bands
        lastLevels = Date()
        if item != nil, visible, plugin.connected { frame() }
        update()
    }
    /// Takes the newest pending levels that are due.
    private func due() {
        let now = nowMs()
        guard let k = pending.lastIndex(where: { $0.at <= now }) else { return }
        let b = pending[k].bands
        pending.removeFirst(k + 1)
        target = b; lastLevels = Date()
    }

    func released(_ item: String, _ b: Int) { surfaces[item]?.free.insert(b) }

    /// Visualiser Sensitivity: how a level (0–1, from the source, whatever the Mac's volume) becomes a bar's height.
    /// `gain` and `curve` shape it (a curve above 1 keeps quiet passages low and leaves the loud ones tall), `attack`
    /// is how much of the way up a bar goes each frame (30 a second), `decay` how much of its height it keeps on the
    /// way down. High is the bar as it was first made: the level as it comes, up at once.
    struct Response { let gain, curve, attack, decay: Double }
    static func response(_ v: String) -> Response {
        switch v {
        case "high": return Response(gain: 1, curve: 1, attack: 1, decay: 0.78)
        case "low": return Response(gain: 0.9, curve: 1.5, attack: 0.5, decay: 0.85)
        default: return Response(gain: 1, curve: 1.2, attack: 0.7, decay: 0.81)
        }
    }
    static func shape(_ level: Double, _ k: Response) -> Double { pow(max(0, min(1, level * k.gain)), k.curve) }

    /// Starts or stops the drawing timer (30 a second while something moves).
    func update() {
        let fresh = Date().timeIntervalSince(lastLevels) < 0.15
        let want = item != nil && visible && plugin.connected && ((!fresh && !drewEmpty) || !pending.isEmpty)
        if want, timer == nil {
            let t = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.due(); self?.frame(); self?.update() }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        } else if !want, let t = timer { t.invalidate(); timer = nil }
    }

    private func frame() {
        guard let it = item else { return }
        guard let sf = surfaces[it.id], sf.width == it.w, sf.height == it.h else {
            if !asked.contains(it.id) {
                asked.insert(it.id)
                plugin.createSurface(it.id, pixelWidth: it.w, pixelHeight: it.h) { [weak self] sf in
                    guard let self else { return }
                    self.asked.remove(it.id)
                    if let sf { self.surfaces[it.id] = sf }
                }
            }
            return
        }
        // levels stop coming (paused, or the source stopped sending): fall to nothing
        let playing = sources[shownId ?? ""]?.playing ?? false
        let src = playing && Date().timeIntervalSince(lastLevels) < 0.3 ? target : []
        let resampled: [Double] = (0..<it.bars).map { i in
            guard src.count > 1 else { return src.first ?? 0 }
            let pos = Double(i) / Double(max(1, it.bars - 1)) * Double(src.count - 1)
            let lo = Int(pos), hi = min(src.count - 1, lo + 1), f = pos - Double(lo)
            return src[lo] * (1 - f) + src[hi] * f
        }
        if current.count != it.bars { current = Array(repeating: 0, count: it.bars) }
        let k = Self.response(pick("vizSensitivity"))
        for i in 0..<it.bars {
            let n = Self.shape(resampled[i], k)
            current[i] = n > current[i] ? current[i] + (n - current[i]) * k.attack : current[i] * k.decay + n * (1 - k.decay)
        }
        let empty = current.allSatisfy { $0 < 0.01 }
        if empty && drewEmpty { return }
        guard let b = sf.free.min() else { return }          // the host still has both: skip this frame
        draw(into: sf, buffer: b, bars: it.bars, compact: it.id == "vizc")
        plugin.frame(sf, buffer: b)
        drewEmpty = empty
    }

    /// One bitmap context per buffer, made once.
    private var contexts: [String: CGContext] = [:]
    private let space = CGColorSpace(name: CGColorSpace.sRGB)!

    private func draw(into sf: GoobBarPlugin.Surface, buffer b: Int, bars: Int, compact: Bool) {
        let key = "\(sf.item)/\(b)/\(sf.width)x\(sf.height)"
        if contexts[key] == nil {
            contexts = contexts.filter { $0.key.hasPrefix(sf.item + "/") && $0.key.hasSuffix("/\(sf.width)x\(sf.height)") }
            contexts[key] = CGContext(data: sf.buffer(b), width: sf.width, height: sf.height, bitsPerComponent: 8, bytesPerRow: sf.stride, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            contexts[key]?.setShouldAntialias(false)
        }
        guard let ctx = contexts[key] else { return }
        ctx.clear(CGRect(x: 0, y: 0, width: sf.width, height: sf.height))
        let v = UInt32(accent.dropFirst(), radix: 16) ?? 0xffffff
        ctx.setFillColor(CGColor(srgbRed: CGFloat((v >> 16) & 0xff) / 255, green: CGFloat((v >> 8) & 0xff) / 255, blue: CGFloat(v & 0xff) / 255,
                                 alpha: compact ? 1 : 0.3))
        let w = CGFloat(sf.width), h = CGFloat(sf.height)
        var rects: [CGRect] = []
        if compact {
            // five bars of 3 pt with 2 pt between, centred, at least 3 pt tall (LyricsBar's compact style; 2 px a point)
            let bw: CGFloat = 6, gap: CGFloat = 4, total = CGFloat(bars) * bw + CGFloat(bars - 1) * gap, x0 = ((w - total) / 2).rounded()
            for i in 0..<bars {
                let bh = (max(6, CGFloat(current[i]) * (h - 8)) / 2).rounded() * 2
                rects.append(CGRect(x: x0 + CGFloat(i) * (bw + gap), y: (h - bh) / 2, width: bw, height: bh))
            }
        } else {
            // 48 bars across the region from the bottom edge, 55 % of each slot wide (LyricsBar's background style;
            // 1 px a point across, 2 down)
            let slot = w / CGFloat(bars), bw = max(2, (slot * 0.55).rounded())
            for i in 0..<bars where current[i] >= 0.02 {
                rects.append(CGRect(x: (CGFloat(i) * slot + (slot - bw) / 2).rounded(), y: 0, width: bw, height: max(3, (CGFloat(current[i]) * h).rounded())))
            }
        }
        ctx.fill(rects)
    }
}

// Line changes, the title card ending, the outro, the paused screen and the modes folding away come from the
// clock, not from messages, so a 10 Hz timer runs while one of them can happen, and stops when nothing moves.
var ticker: Timer?
func keepTicking() {
    let s = sources[shownId ?? ""]
    let pausedWaiting = s.map { !$0.playing && $0.track != nil && Date().timeIntervalSince(pausedSince ?? Date()) < max(3, (coverPausedLimit ?? 0) + 1) } ?? false
    let moving = (s?.playing ?? false) || Date() < titleCardUntil || (mode != .line && !pausedControls) || pausedWaiting
    if moving, ticker == nil {
        ticker = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in refresh() }
    } else if !moving, let t = ticker {
        t.invalidate(); ticker = nil
    }
}
signal(SIGPIPE, SIG_IGN)
plugin.start()
RunLoop.main.run()
