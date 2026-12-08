// Plugins.swift: the host's side of the plugin protocol: the socket, the trust checks, one session per plugin,
// grants and approval, and starting the bundled and installed plugins (docs/plugin-protocol.md).
import AppKit
import ImageIO

/// First-party plugins, signed by the same team as the host.
let firstPartyPlugins = ["dev.goob.bar.media", "dev.goob.bar.visualizer", "dev.goob.link", "dev.goob.link.bar", "dev.gooblink.mac"]
let allGrants = ["region", "toast", "takeover", "ask", "topic:media", "topic:media:command", "surface"]
/// What an approved third-party plugin may do until the user turns more on.
let thirdPartyDefaultGrants = ["region", "surface"]
/// GoobLink's plugins: the only ones that show banners and ask for replies, so the only ones with `takeover` and
/// `ask` by default. The media plugin and the visualiser get everything else (the user can still turn more on).
let linkPlugins = ["dev.goob.link", "dev.goob.link.bar", "dev.gooblink.mac"]

/// The grants a plugin has before the user changes any.
func defaultGrants(_ id: String) -> [String] {
    guard isFirstParty(id) else { return thirdPartyDefaultGrants }
    return linkPlugins.contains(id) ? allGrants : allGrants.filter { $0 != "takeover" && $0 != "ask" }
}

/// Whether `id` counts as first-party (on the allowlist, and not a third-party plugin the user approved by that name).
func isFirstParty(_ id: String) -> Bool { firstPartyPlugins.contains(id) && cfg.approved[id] == nil }

/// The grants a plugin has now: its defaults, plus what the user turned on, minus what the user turned off.
/// `region` can't be taken away from a connected plugin (switching the plugin off does that).
func grantsFor(_ id: String) -> Set<String> {
    return Set(defaultGrants(id)).union(cfg.grantsOn[id] ?? []).subtracting(cfg.grantsOff[id] ?? [])
        .intersection(allGrants).union(["region"])
}

final class PluginSession {
    let conn: LineConnection
    let identity: Trust.Identity
    let firstParty: Bool
    /// For a third-party plugin: what its signature said when it connected (kept for "Revoke Approval").
    let signature: Trust.Description?
    var greeted = false
    var pluginId = "", name = "", version = ""
    var grants: Set<String> = []
    var region: (min: Double, ideal: Double, max: Double, priority: Double)?
    var lastDeclare = Date.distantPast
    var topics: Set<String> = []
    var lastHeard = Date()
    var connectedAt = Date()
    var sentSize: (CGFloat, Bool, CGFloat)?
    /// Messages dropped for going over the rate limit (Limits.pluginRate), and whether that ended the connection.
    var dropped = 0, droppedOut = false
    private var topicRequestsWaiting = 0
    weak var host: PluginHost?
    /// The last tap or press the host passed this plugin from the user: when, and on which item of its region (nil:
    /// one of its strip buttons). Ask.swift: a first-party plugin's `ask` naming that item in `after` straight
    /// after it goes to typing without a second touch.
    private(set) var lastTouch = Date.distantPast
    private(set) var lastTouchItem: String?
    /// The buttons this plugin put in the host's strip (`stripButtons`).
    private(set) var stripButtons: [(id: String, symbol: String)] = []
    /// One of them was touched: a `press`, marked as coming from the strip.
    func stripPressed(_ id: String) {
        lastTouch = Date(); lastTouchItem = nil
        conn.send(["type": "press", "item": id, "strip": true])
    }
    lazy var view = RegionView(emit: { [weak self] m in
        if m.str("type") == "press" || (m.str("type") == "gesture" && m.str("kind") == "tap") {
            self?.lastTouch = Date(); self?.lastTouchItem = m.str("item")
        }
        self?.conn.send(m)
    }, images: { [weak self] id in self?.image(id) })

    // images (LRU by decoded bytes, Limits.imageBytesPerPlugin per plugin)
    private var images: [String: (img: NSImage, bytes: Int, used: Date)] = [:]
    private let decoder = DispatchQueue(label: "goob.images", qos: .utility)
    private var decodesWaiting = 0
    // toast budget (a token bucket, Limits.toast…; full at the start)
    private var toastTokens = Double.infinity, toastAt = Date()
    // topic request budget (token buckets)
    private var requestTokens = Limits.topicRequestBurst, replyByteTokens = Limits.topicReplyByteBurst
    private var budgetAt = Date()
    private func image(_ id: String) -> NSImage? {
        guard var e = images[id] else { return nil }
        e.used = Date(); images[id] = e
        return e.img
    }

    /// The region's description, cleaned (Limits.swift). `render` replaces it, `update` is merged into it; what is
    /// shown follows at most 30 times a second.
    private var description: [JSON] = []
    private var dirty = false
    private var lastApplied = Date.distantPast
    private var flushScheduled = false

    init(conn: LineConnection, identity: Trust.Identity, firstParty: Bool, signature: Trust.Description?) {
        self.conn = conn; self.identity = identity; self.firstParty = firstParty; self.signature = signature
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
            description = DescriptionCleaner.clean(m.objs("items")); dirty = true; flush()
        case "update":
            guard grants.contains("region") else { return }
            var changed = false
            for p in m.objs("items").prefix(Limits.items) where DescriptionCleaner.merge(p, into: &description) { changed = true }
            if changed { description = DescriptionCleaner.clean(description); dirty = true; flush() }
        case "putImage": putImage(m)
        case "background":
            // the cover as the bar's background (General → Background → Album Art): GoobBar's own plugins only,
            // from an image it uploaded; null gives the wallpaper back
            guard isFirstParty(pluginId) else { error(m, "denied", "The background is for GoobBar's own plugins"); return }
            if m["imageId"] is NSNull || m["imageId"] == nil {
                // only the plugin whose cover it is takes it back (another of GoobBar's plugins can't clear it)
                guard host?.backgroundOwner == nil || host?.backgroundOwner === self else { error(m, "denied", "The background is another plugin's"); return }
                host?.backgroundFrom(self, nil)
            }
            else if let i = m.str("imageId"), let img = image(i) { host?.backgroundFrom(self, (capped(i, 200), img)) }
            else { error(m, "notFound", "No such image"); return }
            reply(m, ["type": "ok"])
        case "toast":
            guard grants.contains("toast") else { error(m, "denied", "Not allowed to show messages"); return }
            guard let text = m.str("text") else { error(m, "invalid", "text is missing"); return }
            // each plugin its own few toasts (Limits); another plugin's message is said to be its, by the name
            // from its signature, and only GoobBar's own plugins without a region have the whole bar for one
            let first = isFirstParty(pluginId)
            let now = Date()
            toastTokens = min(first ? Limits.toastBurstFirstParty : Limits.toastBurstThirdParty,
                              toastTokens + now.timeIntervalSince(toastAt) / (first ? Limits.toastEveryFirstParty : Limits.toastEveryThirdParty))
            toastAt = now
            guard toastTokens >= 1 else { error(m, "busy", "Too many messages; wait a moment"); return }
            toastTokens -= 1
            let body = capped(text, Limits.textBytes)
            host?.bar?.toast(body, symbol: m.str("symbol").map { capped($0, 64) }, seconds: m.num("seconds", in: 1...15) ?? 3,
                             wide: first && region == nil, from: first ? nil : trustName)
            reply(m, ["type": "ok"])
        case "subscribe":
            guard let list = m.list("topics") as? [String], list.count <= 16 else { error(m, "invalid", "topics must be a list of names"); return }
            // `media.levels` (sound levels for a visualiser, from sources that offer them) is part of `media`
            if let t = list.first(where: { !grants.contains("topic:\($0.split(separator: ".").first.map(String.init) ?? $0)") }) {
                error(m, "denied", "Not allowed to read \(capped(t, 32))"); return
            }
            if let t = list.first(where: { !["media", "media.levels"].contains($0) }) { error(m, "unsupported", "No topic \(capped(t, 32))"); return }
            // sound levels are shown, never passed on (the contract's "Sound levels"): GoobBar's own plugins only
            if list.contains("media.levels") && !isFirstParty(pluginId) { error(m, "denied", "Sound levels are for GoobBar's own plugins"); return }
            let new = Set(list).subtracting(topics)
            let levelsBefore = topics.contains("media.levels")
            topics = Set(list)
            reply(m, ["type": "ok"])
            if new.contains("media") { MediaBridge.shared.snapshot(to: self) }
            if levelsBefore != topics.contains("media.levels") { MediaBridge.shared.levelsInterestChanged() }
        case "topicRequest":
            guard let topic = m.str("topic"), let to = m.str("to"), let msg = m.obj("msg").flatMap({ SourceCleaner.finite($0) as? JSON }) else {
                error(m, "invalid", "topic, to and msg are needed"); return
            }
            guard grants.contains("topic:\(topic):command") else { error(m, "denied", "Not allowed to send commands on \(capped(topic, 32))"); return }
            guard topic == "media" else { error(m, "unsupported", "No topic \(capped(topic, 32))"); return }
            // only the contract's playback requests pass (an allowlist, docs/plugin-protocol.md, "The media topic"):
            // `show`, `playItems`, `devices` and anything unknown never reach a source from another developer's plugin
            let kind = msg.str("type") ?? ""
            guard (isFirstParty(pluginId) ? Self.mediaRequestsFirstParty : Self.mediaRequests).contains(kind) else {
                error(m, "denied", "\(capped(kind, 32)) can't be sent to a source"); return
            }
            guard topicRequestsWaiting < Limits.topicRequestsInFlight else { error(m, "busy", "Too many requests waiting"); return }
            let now = Date(), dt = now.timeIntervalSince(budgetAt); budgetAt = now
            requestTokens = min(Limits.topicRequestBurst, requestTokens + dt * Limits.topicRequestsPerSecond)
            replyByteTokens = min(Limits.topicReplyByteBurst, replyByteTokens + dt * Limits.topicReplyBytesPerSecond)
            guard requestTokens >= 1, replyByteTokens > 0 else { error(m, "busy", "Too many requests; try again shortly"); return }
            requestTokens -= 1
            topicRequestsWaiting += 1
            MediaBridge.shared.request(to: to, msg) { [weak self] r in
                guard let self else { return }
                self.topicRequestsWaiting -= 1
                // what the reply costs: its image data, or a small fixed amount
                self.replyByteTokens -= Double(((r["data"] as? String)?.utf8.count ?? 0) + 512)
                self.reply(m, ["type": "topicReply", "msg": r])
            }
        case "stripButtons":
            // buttons in the host's strip at the right end of the bar (SystemStrip.swift): GoobBar's own plugins
            guard isFirstParty(pluginId) else { error(m, "denied", "The strip is for GoobBar's own plugins"); return }
            stripButtons = m.objs("items").prefix(2).compactMap { b in
                guard let id = b.str("id"), let sym = b.str("symbol"), !id.isEmpty, !sym.isEmpty else { return nil }
                return (capped(id, 32), capped(sym, 64))
            }
            Motion.animating { host?.bar?.layoutRegions() }       // the strip widens or narrows, gliding
            reply(m, ["type": "ok"])
        case "takeover": takeover(m)
        case "release": if Takeover.shared.holder === self { Takeover.shared.end("released") }
        case "ask":
            guard grants.contains("ask") else { error(m, "denied", "Not allowed to ask for text"); return }
            Ask.shared.ask(from: self, m)
        case "createSurface": createSurface(m)
        case "frame": frame(m)
        case "settings": declareSettings(m)
        case "ping": reply(m, ["type": "ok"])
        case "ok", "error": break                         // replies to the host's pings
        case "bye": conn.hangUp()
        default: if m["id"] != nil { error(m, "unsupported", "Unknown request") }
        }
    }

    private func hello(_ m: JSON) {
        let protos = (m.list("protocols") ?? []).compactMap { ($0 as? NSNumber)?.doubleValue }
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
        // one session per plugin id: the one already connected keeps its place, a second copy is refused
        if host?.sessions.contains(where: { $0 !== self && $0.greeted && $0.pluginId == identity.identifier }) ?? false {
            error(m, "busy", "Another copy of this plugin is already connected"); conn.hangUp(); return
        }
        pluginId = identity.identifier
        name = capped(p.str("name") ?? pluginId, 100)
        version = capped(p.str("version") ?? "", 40)
        grants = grantsFor(pluginId)
        greeted = true
        reply(m, ["type": "welcome", "protocol": 1, "host": ["id": "dev.goob.bar", "version": hostVersion],
                  "bar": ["height": 30, "scale": 2], "grants": Array(grants).sorted()])
        host?.joined(self)
        conn.send(ThemeWatcher.shared.current.json)
    }

    // MARK: settings (a plugin's switches and choices, shown in GoobBar's menu, kept in config.json)

    /// What the plugin declared, cleaned: `key`, `title`, `kind` (`switch` or `choice`), `default`, and for a
    /// choice `options` ([{value, title}]).
    private(set) var settings: [JSON] = []

    private func declareSettings(_ m: JSON) {
        var out: [JSON] = []
        for it in m.objs("items").prefix(Limits.settings) {
            guard let key = it.str("key"), key.range(of: "^[A-Za-z0-9._-]{1,32}$", options: .regularExpression) != nil,
                  let title = it.str("title"), let kind = it.str("kind"), ["switch", "choice"].contains(kind),
                  !out.contains(where: { $0.str("key") == key }) else { continue }
            var o: JSON = ["key": key, "title": capped(title, 100), "kind": kind]
            if let sec = it.str("section") { o["section"] = capped(sec, 60) }
            if kind == "switch" {
                o["default"] = it.bool("default") ?? false
            } else {
                let opts = it.objs("options").prefix(8).compactMap { op -> JSON? in
                    guard let v = op.str("value"), let t = op.str("title") else { return nil }
                    return ["value": capped(v, 32), "title": capped(t, 60)]
                }
                guard !opts.isEmpty else { continue }
                o["options"] = opts
                let d = it.str("default")
                o["default"] = opts.contains { $0.str("value") == d } ? d! : opts[0].str("value")!
            }
            out.append(o)
        }
        settings = out
        host?.declaredSettings[pluginId] = out
        reply(m, ["type": "ok"])
        sendSettings()
        host?.changed?()
    }

    /// The value of each declared setting: the user's, when it is still a valid one, else the default.
    var settingValues: JSON { Self.values(pluginId, settings) }
    static func values(_ pluginId: String, _ settings: [JSON]) -> JSON {
        var v: JSON = [:]
        let stored = cfg.pluginSettings[pluginId] ?? [:]
        for s in settings {
            guard let k = s.str("key") else { continue }
            if s.str("kind") == "switch" { v[k] = stored[k]?.bool ?? s.bool("default") ?? false }
            else {
                let ok = s.objs("options").compactMap { $0.str("value") }
                v[k] = stored[k]?.string.flatMap { ok.contains($0) ? $0 : nil } ?? s.str("default") ?? ""
            }
        }
        return v
    }
    func sendSettings() { conn.send(["type": "settings", "values": settingValues]) }

    // MARK: the fast path (docs/plugin-protocol.md, "The fast path")

    final class Surface {
        let item: String, width: Int, height: Int, stride: Int, buffers: Int
        let base: UnsafeMutableRawPointer, bytes: Int
        /// The host's own descriptor of the shared memory, kept to check its size before every copy.
        let fd: Int32
        /// A frame is being copied (off the main thread) or the display-rate pause after one is still running.
        var busy = false
        /// The newest frame handed over while busy; an older one waiting is given back unshown (coalesced).
        var pending: Int?
        var coalesced = 0
        init(item: String, width: Int, height: Int, buffers: Int, base: UnsafeMutableRawPointer, bytes: Int, fd: Int32) {
            self.item = item; self.width = width; self.height = height; self.buffers = buffers
            stride = width * 4; self.base = base; self.bytes = bytes; self.fd = fd
        }
        /// Whether the shared memory still holds all `bytes` (a POSIX shared memory object can't shrink on macOS,
        /// but the copy doesn't rely on that alone).
        var intact: Bool { var st = stat(); return fstat(fd, &st) == 0 && st.st_size >= off_t(bytes) }
        deinit { munmap(base, bytes); close(fd) }
    }
    /// Frames are copied on this queue, never on the main thread; at most one per surface at a time.
    static let copyQueue = DispatchQueue(label: "dev.goob.bar.frames", qos: .userInteractive)
    private(set) var surfaces: [String: Surface] = [:]
    /// Frames shown, for the debug dump.
    private(set) var framesShown = 0

    private func createSurface(_ m: JSON) {
        guard grants.contains("surface") else { error(m, "denied", "Not allowed to draw its own pictures"); return }
        guard let item = m.str("item").map({ capped($0, 64) }),
              let w = clampedInt(m.num("pixelWidth"), 0, Limits.surfaceWidth), w > 0,
              let h = clampedInt(m.num("pixelHeight"), 0, Limits.surfaceHeight), h > 0 else {
            error(m, "invalid", "item, pixelWidth (1–\(Limits.surfaceWidth)) and pixelHeight (1–\(Limits.surfaceHeight)) are needed"); return
        }
        let n = clampedInt(m.num("buffers"), 1, 3) ?? 2
        guard surfaces[item] != nil || surfaces.count < Limits.surfacesPerPlugin else { error(m, "busy", "At most \(Limits.surfacesPerPlugin) surfaces"); return }
        let bytes = n * w * h * 4
        // POSIX shared memory (Host/CShim: shm_open is variadic), unlinked at once so that only the two processes
        // hold it, and sized once: on macOS its size can't be changed again, so the plugin can't shrink it under
        // the host's copy (a truncated file would make the copy die of SIGBUS)
        let fd = goob_shm_create(bytes)
        guard fd >= 0 else { error(m, "internal", "Couldn't make the shared memory"); return }
        guard let p = mmap(nil, bytes, PROT_READ, MAP_SHARED, fd, 0), p != MAP_FAILED else {
            close(fd); error(m, "internal", "Couldn't map the shared memory"); return
        }
        let mine = dup(fd)
        guard mine >= 0 else { munmap(p, bytes); close(fd); error(m, "internal", "Couldn't keep the shared memory"); return }
        surfaces[item] = Surface(item: item, width: w, height: h, buffers: n, base: p, bytes: bytes, fd: mine)   // replaces (and unmaps) an older one
        var body: JSON = ["type": "surface", "item": item, "stride": w * 4, "buffers": n, "pixelWidth": w, "pixelHeight": h,
                          "format": "BGRA8-premultiplied"]
        if let id = m["id"] { body["re"] = id }
        conn.send(body, passing: fd)
    }

    /// `frame`: the buffer is the host's until it is released. At most one copy per surface is under way, and
    /// a new one starts no sooner than a display frame (1/60 s) after the last; frames handed over meanwhile are
    /// coalesced to the newest (the older is given back unshown). The copy runs off the main thread.
    private func frame(_ m: JSON) {
        guard grants.contains("surface") else { return }
        guard let item = m.str("item"), let sf = surfaces[item], let b = clampedInt(m.num("buffer"), -1, 99), b >= 0, b < sf.buffers else { return }
        if sf.busy {
            if let old = sf.pending, old != b { conn.send(["type": "released", "item": item, "buffer": old]); sf.coalesced += 1 }
            sf.pending = b
            return
        }
        startCopy(sf, b)
    }

    private func startCopy(_ sf: Surface, _ b: Int) {
        sf.busy = true
        let views = allViews(view.list).compactMap { $0.id == sf.item ? $0 as? SurfaceItem : nil }
        let started = Date()
        Self.copyQueue.async { [weak self] in
            var filled: [(SurfaceItem, IOSurface)] = []
            if sf.intact {
                let src = UnsafeRawPointer(sf.base + b * sf.stride * sf.height)
                for v in views { if let s = v.fill(src, width: sf.width, height: sf.height, stride: sf.stride) { filled.append((v, s)) } }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                if self.surfaces[sf.item] === sf { for (v, s) in filled { v.present(s) } }
                self.conn.send(["type": "released", "item": sf.item, "buffer": b])
                if !filled.isEmpty { self.framesShown += 1 }
                let wait = max(0, 1.0 / 60 - Date().timeIntervalSince(started))
                DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
                    sf.busy = false
                    guard let self, self.surfaces[sf.item] === sf, let p = sf.pending else { sf.pending = nil; return }
                    sf.pending = nil
                    self.startCopy(sf, p)
                }
            }
        }
    }

    /// Frames given back unshown because newer ones came (for the dump and the checks).
    var framesCoalesced: Int { surfaces.values.reduce(0) { $0 + $1.coalesced } }

    func dropSurfaces() {
        surfaces = [:]
        for v in allViews(view.list) { (v as? SurfaceItem)?.blank() }
    }

    /// The user changed this plugin's grants: tell it, and stop what it may no longer do.
    func regrant() {
        let g = grantsFor(pluginId)
        guard g != grants else { return }
        let lost = grants.subtracting(g)
        grants = g
        if lost.contains("surface") { dropSurfaces() }          // "Draw its own pictures" off: its pictures go
        if lost.contains("takeover"), Takeover.shared.holder === self { Takeover.shared.end("revoked") }
        if lost.contains("ask") { Ask.shared.sessionEnded(self) }
        topics = topics.filter { g.contains("topic:\($0.split(separator: ".").first.map(String.init) ?? $0)") }
        MediaBridge.shared.levelsInterestChanged()
        conn.send(["type": "grants", "grants": Array(g).sorted()])
    }

    private func declare(_ m: JSON) {
        guard Date().timeIntervalSince(lastDeclare) >= 0.5 else { error(m, "busy", "At most twice a second"); return }
        guard let r = m.obj("region"), let mn = r.num("min", in: 30...1000) else { error(m, "invalid", "region.min is needed"); return }
        let hi = max(mn, r.num("max", in: 30...1000) ?? mn)
        let ideal = max(mn, min(hi, r.num("ideal", in: 30...1000) ?? mn))
        lastDeclare = Date()
        region = (mn, ideal, hi, r.num("priority", in: 0...100) ?? 50)
        reply(m, ["type": "ok"])
        host?.bar?.layoutRegions()
    }

    private func putImage(_ m: JSON) {
        guard let id = m.str("imageId"), let b64 = m.str("data"), ["image/png", "image/jpeg"].contains(m.str("mime") ?? "") else {
            error(m, "invalid", "imageId, mime (image/png or image/jpeg) and data are needed"); return
        }
        guard b64.utf8.count <= 700_000, let data = Data(base64Encoded: b64), data.count <= 512 * 1024 else {
            error(m, "invalid", "Not a PNG or JPEG of at most 512 KB"); return
        }
        // the pixel size from the file's header, before anything is decoded: a small file can hold a huge image
        let side = Limits.imageSide
        guard let src = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let type = CGImageSourceGetType(src) as String?, ["public.png", "public.jpeg"].contains(type),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue, let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              w > 0, h > 0 else { error(m, "invalid", "Not a PNG or JPEG"); return }
        guard w <= side, h <= side else { error(m, "invalid", "At most \(side) × \(side) pixels"); return }
        guard decodesWaiting < Limits.imageDecodesWaiting else { error(m, "busy", "Too many images waiting"); return }
        decodesWaiting += 1
        let key = capped(id, 200)
        decoder.async { [weak self] in
            // decoded here, off the main thread, at most `side` pixels a side
            let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: side,
                                         kCGImageSourceShouldCacheImmediately: true, kCGImageSourceCreateThumbnailWithTransform: true]
            let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
            DispatchQueue.main.async {
                guard let self else { return }
                self.decodesWaiting -= 1
                guard let cg else { self.error(m, "invalid", "The image couldn't be read"); return }
                self.images[key] = (NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)), cg.bytesPerRow * cg.height, Date())
                var total = self.images.values.reduce(0) { $0 + $1.bytes }
                while total > Limits.imageBytesPerPlugin, let oldest = self.images.min(by: { $0.value.used < $1.value.used }) {
                    total -= oldest.value.bytes; self.images[oldest.key] = nil
                }
                self.reply(m, ["type": "ok"])
                // items already naming this image show it now
                for v in self.allViews(self.view.list) where (v as? ImageItem)?.spec.str("imageId") == key { v.apply(v.spec, old: v.spec) }
            }
        }
    }

    func allViews(_ l: ItemList) -> [ItemView] {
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
        guard dirty else { return }
        lastApplied = Date(); dirty = false
        view.render(description)
    }

    /// `takeover`: the whole bar for a while (docs/plugin-protocol.md, "Toasts and takeover").
    private func takeover(_ m: JSON) {
        guard grants.contains("takeover") else { error(m, "denied", "Not allowed to take the whole bar"); return }
        let pri = m.str("priority") == "high" ? 1 : 0
        if pri == 1 && !isFirstParty(pluginId) { error(m, "denied", "High priority is for GoobBar's own plugins"); return }
        switch Takeover.shared.request(self, priority: pri, seconds: m.num("seconds", in: 1...Takeover.cap(pri)) ?? 8) {
        case .given(let secs): reply(m, ["type": "ok", "seconds": secs])
        case .busy(let why): error(m, "busy", why)
        }
    }

    /// Gets sound levels now: a first-party plugin that subscribed to `media.levels` and is on the bar and seen
    /// (not hidden by layout or a takeover, the bar presented, the display awake). Sources compute levels only
    /// while some plugin does.
    var showsLevels: Bool {
        guard greeted, topics.contains("media.levels"), isFirstParty(pluginId), !view.isHidden, view.superview != nil else { return false }
        guard let app = NSApp.delegate as? App else { return false }
        return app.presented && !app.screensAsleep
    }

    /// The media source contract's requests a plugin with "Control playback" (`topic:media:command`) may send a
    /// source: playback, the queue and its edits, like, volume, speed, and reading state, queue and artwork.
    static let mediaRequests: Set<String> = [
        "play", "pause", "togglePlay", "next", "previous", "seek", "setShuffle", "setRepeat", "setVolume", "setRate",
        "setLiked", "playQueueItem", "moveQueueItem", "removeQueueItem", "clearQueue", "getState", "getQueue", "getArtwork",
    ]
    /// GoobBar's own plugins may also bring the source's window forward (`show`, the Library button) and hand music
    /// over (`playItems`). `hello`, `subscribe`, `ping`, `devices` and anything else are the host's or nobody's.
    static let mediaRequestsFirstParty = mediaRequests.union(["show", "playItems"])

    /// Who this plugin is, from its signature (never its own `hello` name): for the takeover guard, toasts and
    /// questions. A third-party plugin is its signer's mark first, then its signed identifier (TrustName).
    var trustName: TrustName {
        if isFirstParty(pluginId) {
            switch pluginId {
            case "dev.goob.bar.media": return TrustName(mark: nil, shortMark: nil, name: "Now Playing")
            case "dev.goob.link", "dev.goob.link.bar", "dev.gooblink.mac": return TrustName(mark: nil, shortMark: nil, name: "GoobLink")
            case "dev.goob.bar.visualizer": return TrustName(mark: nil, shortMark: nil, name: "Visualiser")
            default: return TrustName(mark: nil, shortMark: nil, name: pluginId)
            }
        }
        if let t = identity.team { return TrustName(mark: "Team \(t)", shortMark: t, name: pluginId) }
        // signed with a certificate without a Team ID: whose it is, but never only the name its maker gave it
        if let sig = signature, let c = sig.certificate {
            if case .certificate(let mine) = Trust.signer, mine == c { return TrustName(mark: "Your certificate", shortMark: "Yours", name: pluginId) }
            return TrustName(mark: "Self-signed \(c.prefix(8).uppercased())", shortMark: "Self-signed", name: pluginId)
        }
        return TrustName(mark: "Not signed by a developer", shortMark: "Unsigned", name: pluginId)
    }

    /// `behind`: how wide a `place: "behind"` surface is drawn (wider than the region when it reaches under the
    /// strip; RegionView.underlay).
    func sendSize(width: CGFloat, shown: Bool, behind: CGFloat? = nil) {
        let b = behind ?? width
        if let s = sentSize, s.0 == width, s.1 == shown, s.2 == b { return }
        sentSize = (width, shown, b)
        conn.send(["type": "size", "width": Double(width), "height": 30, "shown": shown, "behindWidth": Double(b)])
    }
}

/// A connection that failed the signature check but is signed by someone (or ad hoc): answers `hello` with
/// `denied` and closes, so the plugin can tell the user; the host lists it under "Other plugins".
struct RefusedPlugin {
    let identifier: String; let team: String?; let developer: String?; let requirement: String?; let at: Date
    /// The leaf certificate's SHA-1 (nil: ad hoc), and whether it was issued through Apple.
    var certificate: String? = nil
    var appleIssued = false
    /// Found in the Plugins folder (kept while it is there), rather than having connected by itself (expires).
    var installed = false
    /// Who signed it, from the certificate: what the user is shown first, never the plugin's own name for itself,
    /// and a developer's name only when Apple issued the certificate (a self-signed one names whoever its maker
    /// typed, so it is shown as self-signed, and as this GoobBar's own certificate only when it is).
    var signer: String { Trust.signerText(team: team, developer: developer, certificate: certificate, appleIssued: appleIssued) }

    init(identifier: String, signature d: Trust.Description?, requirement: String?, at: Date = Date()) {
        self.identifier = identifier; team = d?.team; developer = d?.developer; self.requirement = requirement; self.at = at
        certificate = d?.certificate; appleIssued = d?.appleIssued ?? false
    }
}

let hostVersion = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0"

final class PluginHost {
    static let shared = PluginHost()
    static let socketPath = ConfigStore.dir.appendingPathComponent("plugins.sock").path
    static let lockPath = ConfigStore.dir.appendingPathComponent("plugins.lock").path
    weak var bar: BarView?
    private(set) var sessions: [PluginSession] = []
    private(set) var refused: [String: RefusedPlugin] = [:]
    /// The settings each plugin declared when it last connected (kept while it isn't running, so its page in
    /// the settings window still shows them).
    var declaredSettings: [String: [JSON]] = [:]
    var changed: (() -> Void)?
    private var listener: Int32 = -1
    private var lockFd: Int32 = -1

    /// Starts listening. False when another GoobBar is running. Which copy owns the socket is decided by a lock
    /// held for as long as the host runs (the system drops it when the process ends, crash included), so a socket
    /// file left behind by a crashed host is simply replaced.
    func start() -> Bool {
        _ = ConfigStore.shared
        let fd = Darwin.open(Self.lockPath, O_RDWR | O_CREAT, 0o600)
        guard fd >= 0, flock(fd, LOCK_EX | LOCK_NB) == 0 else { if fd >= 0 { close(fd) }; return false }
        lockFd = fd
        guard let s = UnixSocket.listen(Self.socketPath) else { return false }      // removes a stale socket first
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

    /// The approved and denied third-party plugins, copied on the main thread for the accepting thread to read.
    private let approvedLock = NSLock()
    private var approvedCopy: [String: String] = [:]
    private var deniedCopy: Set<String> = []
    func configChanged() {
        approvedLock.lock(); approvedCopy = cfg.approved; deniedCopy = Set(cfg.denied); approvedLock.unlock()
        for s in sessions where s.greeted { s.regrant() }
    }

    // Pacing at accept, on the accepting thread, before any signature work: per peer process 5 connections a
    // second (10 at once), all together 50 a second (100 at once); over that a connection is closed unread. And at
    // most 16 refused connections are kept open at once (to answer their `hello`); more are closed at once.
    private var perPid: [pid_t: (tokens: Double, at: UInt64)] = [:]
    private var allTokens = 100.0, allAt = DispatchTime.now().uptimeNanoseconds
    private let refusedLock = NSLock()
    private var refusedOpen = 0
    private var closedAtAcceptCount = 0
    /// Connections closed at accept for going over the pace (read from any thread).
    var closedAtAccept: Int { refusedLock.lock(); defer { refusedLock.unlock() }; return closedAtAcceptCount }

    private func paced(_ fd: Int32) -> Bool {
        let now = DispatchTime.now().uptimeNanoseconds
        allTokens = min(100, allTokens + Double(now - allAt) / 1e9 * 50); allAt = now
        let pid = Trust.peerPid(fd)
        var p = perPid[pid] ?? (10, now)
        p.tokens = min(10, p.tokens + Double(now - p.at) / 1e9 * 5); p.at = now
        if perPid.count > 256 { perPid = perPid.filter { now - $0.value.at < 10_000_000_000 } }
        guard p.tokens >= 1, allTokens >= 1 else {
            perPid[pid] = p
            refusedLock.lock(); closedAtAcceptCount += 1; refusedLock.unlock()
            return false
        }
        p.tokens -= 1; allTokens -= 1
        perPid[pid] = p
        return true
    }

    /// Runs on the accepting thread: the checks come before a single message is read.
    private func accepted(_ fd: Int32) {
        guard Trust.sameUser(fd), paced(fd) else { close(fd); return }
        approvedLock.lock(); let approvedById = approvedCopy, denied = deniedCopy; approvedLock.unlock()
        if let who = Trust.peer(of: fd, among: firstPartyPlugins, approved: Array(approvedById.values)) {
            let first = firstPartyPlugins.contains(who.identifier) && approvedById[who.identifier] == nil
            let sig = first ? nil : Trust.describePeer(fd)
            let conn = LineConnection(fd: fd)
            conn.rateLimit = Limits.pluginRate
            DispatchQueue.main.async { self.open(conn, who, firstParty: first, signature: sig) }
            return
        }
        refusedLock.lock()
        let room = refusedOpen < 16
        if room { refusedOpen += 1 }
        refusedLock.unlock()
        guard room else { close(fd); return }
        let d = Trust.describePeer(fd)
        let apple = Trust.peerIsApple(fd)
        let conn = LineConnection(fd: fd)
        conn.rateLimit = Limits.pluginRate
        DispatchQueue.main.async {
            let id = d?.identifier ?? "?"
            let isDenied = denied.contains(id)
            // recorded (and, unless denied, listed for approval): signed code with a proper id that isn't posing as a
            // first-party plugin and isn't Apple's own (an interpreter: allowing it would allow every script)
            if Trust.strict, d != nil, !apple, Trust.listableId(id), !firstPartyPlugins.contains(id) {
                self.list(RefusedPlugin(identifier: id, signature: d, requirement: d?.requirement))
            }
            let message = !Trust.strict ? "This copy of GoobBar isn't signed by a developer, so it admits no plugins"
                : isDenied ? "You turned this plugin down in GoobBar's settings"
                : firstPartyPlugins.contains(id) ? "Not signed as GoobBar's own plugin"
                : "Waiting for you to allow this plugin in GoobBar's settings"
            conn.start({ m in
                guard m.str("type") == "hello" else { conn.hangUp(); return }
                var e: JSON = ["type": "error", "code": "denied", "message": message]
                if let i = m["id"] { e["re"] = i }
                conn.send(e); conn.hangUp()
            }, ended: { [weak self] in
                guard let self else { return }
                self.refusedLock.lock(); self.refusedOpen -= 1; self.refusedLock.unlock()
            })
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { conn.hangUp() }
        }
    }

    private func open(_ conn: LineConnection, _ who: Trust.Identity, firstParty: Bool, signature: Trust.Description?) {
        let s = PluginSession(conn: conn, identity: who, firstParty: firstParty, signature: signature)
        s.host = self
        sessions.append(s)
        conn.onDropped = { [weak s] n, out in
            DispatchQueue.main.async {
                guard let s else { return }
                s.dropped = n; s.droppedOut = s.droppedOut || out
                if out { NSLog("GoobBar: disconnected %@: over the message rate for 2 s (%d dropped)", s.pluginId, n) }
            }
        }
        conn.start({ [weak s] m in s?.handle(m) }, ended: { [weak self, weak s] in
            guard let self, let s else { return }
            // dropped because it couldn't keep up with what the host sent it: not the plugin's crash
            if s.conn.overflowed, s.greeted {
                NSLog("GoobBar: %@ fell behind what the host sent it; disconnected (not counted as a crash)", s.pluginId)
                Launcher.shared.excuse(s.pluginId)
            }
            self.sessions.removeAll { $0 === s }
            if Takeover.shared.holder === s { Takeover.shared.end("ended") }
            if self.backgroundOwner === s { self.backgroundOwner = nil; self.backgroundChanged(nil) }
            Ask.shared.sessionEnded(s)
            s.view.stop()
            s.dropSurfaces()
            if s.topics.contains("media.levels") { s.topics = []; MediaBridge.shared.levelsInterestChanged() }
            s.view.removeFromSuperview()
            self.bar?.layoutRegions()
            self.changed?()
        })
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak s] in
            if let s, !s.greeted { s.conn.hangUp() }            // no hello in time
        }
    }

    /// Who set the background and with what; the session's end gives the wallpaper back.
    private(set) weak var backgroundOwner: PluginSession?
    var backgroundChanged: ((String, NSImage)?) -> Void = { _ in }
    func backgroundFrom(_ s: PluginSession, _ v: (String, NSImage)?) {
        backgroundOwner = v == nil ? nil : s
        backgroundChanged(v.map { ("\(s.pluginId)|\($0.0)", $0.1) })
    }

    func joined(_ s: PluginSession) {
        bar?.addRegion(s.view)
        bar?.layoutRegions()
        changed?()
    }

    /// A plugin that has been quiet is pinged; one that doesn't answer within 5 s is dropped (and, if the host
    /// started it, stopped and started again by the launcher).
    private var pingSent: [ObjectIdentifier: Date] = [:]
    private var lastCheck = Date()
    private func checkAlive() {
        // the host's own main thread was held up (this timer is due every 5 s): a late answer may be the host's
        // fault, so this round judges no one
        let late = Date().timeIntervalSince(lastCheck) > 7
        lastCheck = Date()
        if late { pingSent = [:]; return }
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

    /// Ends a plugin's connection with `bye`, so a plugin the host started exits instead of trying to reconnect.
    func disconnect(_ pluginId: String) { sessions.filter { $0.pluginId == pluginId }.forEach { $0.conn.send(["type": "bye"]); $0.conn.hangUp() } }
    func connected(_ pluginId: String) -> Bool { sessions.contains { $0.greeted && $0.pluginId == pluginId } }

    /// Plugins waiting for the user: refused ones that the user hasn't denied.
    var waiting: [RefusedPlugin] { refused.values.filter { !cfg.denied.contains($0.identifier) }.sorted { $0.identifier < $1.identifier } }

    /// At most this many plugins are listed as waiting; one that connected by itself is forgotten after this long
    /// (it is listed again if it comes back).
    static let maxWaiting = 10, waitingExpiry: TimeInterval = 15 * 60

    /// Lists a refused plugin for the user, within the cap (the oldest that connected by itself goes first).
    private func list(_ r: RefusedPlugin) {
        refused = refused.filter { $0.value.installed || Date().timeIntervalSince($0.value.at) < Self.waitingExpiry }
        var r = r
        if let old = refused[r.identifier], old.installed { r.installed = true }
        refused[r.identifier] = r
        while refused.count > Self.maxWaiting,
              let oldest = (refused.values.filter { !$0.installed }.min { $0.at < $1.at } ?? refused.values.min { $0.at < $1.at }) {
            refused[oldest.identifier] = nil
        }
        changed?()
    }

    /// An installed third-party plugin isn't started before it is approved (or when it no longer matches what was
    /// approved), so it never connects: it is listed from its bundle's signature instead.
    func noteInstalled(_ e: Launcher.Entry) {
        guard Trust.strict, refused[e.id] == nil, !firstPartyPlugins.contains(e.id), Trust.listableId(e.id),
              let d = Trust.describe(at: e.bundle), d.identifier == e.id, !Trust.file(at: e.bundle, satisfies: "anchor apple") else { return }
        var r = RefusedPlugin(identifier: e.id, signature: d, requirement: d.requirement)
        r.installed = true
        list(r)
    }

    // MARK: the user's decisions about third-party plugins (menu bar menu, later the settings window)

    /// Allows a refused plugin: records its designated requirement, then starts it (installed) or accepts it the
    /// next time it connects (attached).
    func approve(_ id: String) {
        guard let r = refused[id], let req = r.requirement else { return }
        var c = cfg
        // a different program under an id approved before: the old approval and the grants given to it go
        if let old = c.approved[id], old != req {
            NSLog("GoobBar: approval of %@ replaced (another program); its grants were reset", id)
            c.grantsOn[id] = nil; c.grantsOff[id] = nil
            disconnect(id)
        }
        c.approved[id] = req
        c.denied.removeAll { $0 == id }
        ConfigStore.shared.c = c
        refused[id] = nil
        Launcher.shared.startAll()
        changed?()
    }

    /// Turns a plugin down: it is no longer listed as waiting, and gets "You turned this plugin down" when it
    /// connects. The menu lists it under "Denied", where it can still be allowed.
    func deny(_ id: String) {
        if !cfg.denied.contains(id) { ConfigStore.shared.c.denied.append(id) }
        changed?()
    }

    /// Takes an approval back: the record and any grants the user gave are removed, the plugin is disconnected
    /// (and stopped, if the host started it), and it is listed under "Other plugins" again.
    func revoke(_ id: String) {
        guard let req = cfg.approved[id] else { return }
        let sig = sessions.first { $0.pluginId == id }?.signature
        var c = cfg
        c.approved[id] = nil; c.grantsOn[id] = nil; c.grantsOff[id] = nil
        ConfigStore.shared.c = c
        Launcher.shared.stop(id)
        disconnect(id)
        refused[id] = RefusedPlugin(identifier: id, signature: sig, requirement: req)
        changed?()
    }

    /// Forgets everything about a removed plugin: its approval or denial, grants, settings, place and switch.
    func forget(_ id: String) {
        var c = cfg
        c.approved[id] = nil; c.denied.removeAll { $0 == id }
        c.grantsOn[id] = nil; c.grantsOff[id] = nil; c.pluginSettings[id] = nil
        c.pluginsOff.removeAll { $0 == id }
        if id != "dev.goob.bar.media" { c.order.removeAll { $0 == id } }
        ConfigStore.shared.c = c
        refused[id] = nil; declaredSettings[id] = nil
        changed?()
    }

    /// Turns one grant on or off for a plugin; a connected plugin gets a `grants` event at once.
    func setGrant(_ id: String, _ grant: String, _ on: Bool) {
        guard allGrants.contains(grant), grant != "region" else { return }
        let defaults = defaultGrants(id)
        var c = cfg
        var onList = Set(c.grantsOn[id] ?? []), offList = Set(c.grantsOff[id] ?? [])
        if on { offList.remove(grant); if !defaults.contains(grant) { onList.insert(grant) } }
        else { onList.remove(grant); if defaults.contains(grant) { offList.insert(grant) } }
        c.grantsOn[id] = onList.isEmpty ? nil : onList.sorted()
        c.grantsOff[id] = offList.isEmpty ? nil : offList.sorted()
        ConfigStore.shared.c = c
        changed?()
    }
}

/// Starts bundled and installed plugins (`*.goobplugin`), keeps them running, and stops them.
///
/// A plugin that exits on its own is started again after 1, 3, 10 and 30 s; one that ran for at least
/// `healthy` seconds before it exited starts that count afresh. After the fifth quick exit in a row it is left
/// stopped, and the menu offers "Start Again".
final class Launcher {
    static let shared = Launcher()
    struct Entry { let id: String; let name: String; let exe: URL; let bundle: URL; let bundled: Bool }
    static let delays: [Double] = [1, 3, 10, 30]
    static let healthy: Double = 60

    enum Status: Equatable {
        case running, starting, restarting(at: Date), stoppedAfterCrashes, off, notApproved, badSignature, notRunning
    }

    private var running: [String: Process] = [:]
    private var startedAt: [String: Date] = [:]
    /// Exits in a row that came before a healthy run.
    private(set) var crashes: [String: Int] = [:]
    private var restartAt: [String: Date] = [:]
    private var gaveUp: Set<String> = []
    private var stopping: Set<String> = []
    /// Plugins the host disconnected through no fault of their own (they fell behind what it sent): their next
    /// exit isn't counted (until the time given).
    private var excused: [String: Date] = [:]
    /// Installed plugins whose signature doesn't match what they must be (id → why).
    private(set) var badSignature: [String: String] = [:]
    var changed: (() -> Void)?

    func excuse(_ id: String) { excused[id] = Date().addingTimeInterval(15) }

    static var installedDir: URL { ConfigStore.dir.appendingPathComponent("Plugins", isDirectory: true) }

    func available() -> [Entry] {
        var out: [Entry] = []
        let dirs: [(URL?, Bool)] = [(Bundle.main.builtInPlugInsURL, true), (Self.installedDir, false)]
        for (dir, bundled) in dirs {
            guard let dir, let list = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { continue }
            // links aren't followed, hidden names (a copy being added) are skipped, one entry per id
            for u in list.sorted(by: { $0.lastPathComponent < $1.lastPathComponent })
                where u.pathExtension == "goobplugin" && !u.lastPathComponent.hasPrefix(".") {
                guard let b = PluginBundle.read(u), !out.contains(where: { $0.id == b.id }) else { continue }
                out.append(Entry(id: b.id, name: b.name, exe: b.exe, bundle: b.url, bundled: bundled))
            }
        }
        return out
    }

    private func mayStart(_ e: Entry) -> Bool {
        if cfg.pluginsOff.contains(e.id) || gaveUp.contains(e.id) { return false }
        // Anything outside the host's own bundle runs only when its signature, checked on disk before it is
        // started, is what it must be: a first-party plugin signed by the host's team as its id, or a third-party
        // plugin matching the requirement the user approved. Until then a third-party plugin is listed for approval.
        if !e.bundled {
            let req = firstPartyPlugins.contains(e.id) && cfg.approved[e.id] == nil ? Trust.firstParty(e.id) : cfg.approved[e.id]
            guard let req else { PluginHost.shared.noteInstalled(e); badSignature[e.id] = nil; return false }
            // the program is opened before the check, so `start` can tell that what it starts is the file checked
            dropChecked(e.id)
            guard let opened = Self.openProgram(e.exe) else {
                if badSignature[e.id] == nil { NSLog("GoobBar: not starting %@: its program isn't a plain file only this user can change", e.id) }
                badSignature[e.id] = "Its program can be changed by others"
                return false
            }
            guard Trust.file(at: e.bundle, satisfies: req) else {
                close(opened.fd)
                if firstPartyPlugins.contains(e.id) && cfg.approved[e.id] == nil {
                    if badSignature[e.id] == nil { NSLog("GoobBar: not starting %@: not signed as GoobBar's own plugin", e.id) }
                    badSignature[e.id] = "Not signed as GoobBar's own plugin"
                } else {
                    if badSignature[e.id] == nil { NSLog("GoobBar: not starting %@: changed since it was allowed", e.id) }
                    badSignature[e.id] = "Changed since you allowed it"
                    PluginHost.shared.noteInstalled(e)
                }
                return false
            }
            badSignature[e.id] = nil
            // a copy that started itself is already connected (one session per id)
            guard !PluginHost.shared.connected(e.id) else { close(opened.fd); return false }
            checked[e.id] = opened
            return true
        }
        return !PluginHost.shared.connected(e.id)
    }

    /// An installed plugin's program as it was when its signature was checked: open, so `start` can compare it with
    /// the file it is about to start (docs/plugin-protocol.md, "Where plugins come from").
    private var checked: [String: (fd: Int32, st: stat)] = [:]
    private func dropChecked(_ id: String) { if let c = checked.removeValue(forKey: id) { close(c.fd) } }

    /// Opens a plugin's program without following a link: a regular file with one name, owned by this user, that
    /// neither group nor others may write.
    static func openProgram(_ u: URL) -> (fd: Int32, st: stat)? {
        let fd = open(u.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_uid == getuid(), st.st_mode & 0o022 == 0, st.st_nlink == 1 else {
            close(fd); return nil
        }
        return (fd, st)
    }
    /// The same file, unchanged: device, inode, size, and modification and change times.
    static func unchanged(_ a: stat, _ b: stat) -> Bool {
        a.st_dev == b.st_dev && a.st_ino == b.st_ino && a.st_size == b.st_size
            && a.st_mtimespec.tv_sec == b.st_mtimespec.tv_sec && a.st_mtimespec.tv_nsec == b.st_mtimespec.tv_nsec
            && a.st_ctimespec.tv_sec == b.st_ctimespec.tv_sec && a.st_ctimespec.tv_nsec == b.st_ctimespec.tv_nsec
    }

    func startAll() {
        // only this user may change what is in Plugins/ (a bundle added there has group and others' write taken off)
        chmod(Self.installedDir.path, 0o700)
        for e in available() where running[e.id] == nil && restartAt[e.id] == nil && mayStart(e) { start(e) }
    }

    private func start(_ e: Entry) {
        // an installed plugin starts only if its program is still the file whose signature was checked a moment ago,
        // both as it was opened then and at its path now. macOS has no fexecve, so it is started by path: a swap in
        // the moment between this and exec is still possible, and the connection's own signature check stops that
        // program from connecting as the plugin
        var held: (fd: Int32, st: stat)?
        if !e.bundled {
            held = checked.removeValue(forKey: e.id)
            var now = stat(), there = stat()
            guard let h = held, fstat(h.fd, &now) == 0, lstat(e.exe.path, &there) == 0,
                  Self.unchanged(h.st, now), Self.unchanged(h.st, there) else {
                if let h = held { close(h.fd) }
                NSLog("GoobBar: not starting %@: its program changed after its signature was checked", e.id)
                badSignature[e.id] = "Changed since you allowed it"
                changed?()
                return
            }
        }
        defer { if let h = held { close(h.fd) } }
        let p = Process()
        p.executableURL = e.exe
        var env = ProcessInfo.processInfo.environment
        env["GOOBBAR_SOCKET"] = PluginHost.socketPath
        p.environment = env
        p.standardInput = FileHandle.nullDevice
        p.terminationHandler = { [weak self] proc in
            let status = proc.terminationStatus, signal = proc.terminationReason == .uncaughtSignal
            DispatchQueue.main.async { self?.ended(e, status: status, signal: signal) }
        }
        do { try p.run(); running[e.id] = p; startedAt[e.id] = Date() } catch { NSLog("GoobBar: couldn't start plugin %@", e.id) }
        changed?()
    }

    private func ended(_ e: Entry, status: Int32, signal: Bool) {
        running[e.id] = nil
        let ran = Date().timeIntervalSince(startedAt[e.id] ?? Date())
        defer { changed?() }
        if stopping.remove(e.id) != nil { return }
        guard !cfg.pluginsOff.contains(e.id) else { return }
        if ran >= Self.healthy { crashes[e.id] = 0 }            // it had been running fine: a fresh budget
        if let until = excused.removeValue(forKey: e.id), until > Date() {
            NSLog("GoobBar: plugin %@ exited after the host dropped it; restarting without counting it", e.id)
            restartAt[e.id] = Date().addingTimeInterval(1)
            let at = restartAt[e.id]
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self, self.restartAt[e.id] == at else { return }
                self.restartAt[e.id] = nil
                if self.running[e.id] == nil, self.mayStart(e) { self.start(e) }
                self.changed?()
            }
            return
        }
        let n = crashes[e.id, default: 0]
        NSLog("GoobBar: plugin %@ exited (%@ %d) after %.0f s, exit %d in a row", e.id, signal ? "signal" : "status", status, ran, n + 1)
        guard n < Self.delays.count else {
            gaveUp.insert(e.id)                                  // the menu offers "Start Again"
            return
        }
        crashes[e.id] = n + 1
        let at = Date().addingTimeInterval(Self.delays[n])
        restartAt[e.id] = at
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.delays[n]) { [weak self] in
            guard let self, self.restartAt[e.id] == at else { return }
            self.restartAt[e.id] = nil
            guard self.running[e.id] == nil, self.mayStart(e) else { self.changed?(); return }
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
        restartAt[id] = nil
        guard let p = running[id] else { return }
        stopping.insert(id)
        PluginHost.shared.disconnect(id)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { if p.isRunning { p.terminate() } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { if p.isRunning { kill(p.processIdentifier, SIGKILL) } }
    }

    /// "Start Again" after repeated crashes, or switched on again: a fresh start with the count reset.
    func startAgain(_ id: String) { crashes[id] = 0; gaveUp.remove(id); restartAt[id] = nil; startAll(); changed?() }

    /// A removed plugin: its counts and problems go too.
    func forget(_ id: String) { crashes[id] = nil; gaveUp.remove(id); restartAt[id] = nil; badSignature[id] = nil; excused[id] = nil }

    /// On quit: every plugin is told `bye` and sent SIGTERM at once (the host won't be there to follow up).
    func stopAll() {
        for (id, p) in running { stopping.insert(id); PluginHost.shared.disconnect(id); p.terminate() }
    }

    func status(_ id: String) -> Status {
        if cfg.pluginsOff.contains(id) { return .off }
        if gaveUp.contains(id) { return .stoppedAfterCrashes }
        if let at = restartAt[id] { return .restarting(at: at) }
        if running[id] != nil { return PluginHost.shared.connected(id) ? .running : .starting }
        if PluginHost.shared.connected(id) { return .running }
        if badSignature[id] != nil { return .badSignature }
        if let e = available().first(where: { $0.id == id }), !e.bundled, !firstPartyPlugins.contains(id), cfg.approved[id] == nil { return .notApproved }
        return .notRunning
    }

    /// The status in a few words, for the menu.
    func statusText(_ id: String) -> String {
        let n = crashes[id, default: 0]
        switch status(id) {
        case .running: return "Running"
        case .starting: return "Starting…"
        case .restarting(let at):
            return "Restarting in \(max(1, Int(at.timeIntervalSinceNow.rounded(.up)))) s (exited \(n) time\(n == 1 ? "" : "s") in a row)"
        case .stoppedAfterCrashes: return "Stopped after \(Self.delays.count + 1) crashes in a row"
        case .off: return "Off"
        case .notApproved: return "Waiting for you to allow it"
        case .badSignature: return badSignature[id] ?? "Not signed as expected"
        case .notRunning: return "Not running"
        }
    }
}

/// Who has the whole bar (`takeover`), with what priority (0 normal: a banner; 1 high: a ringing call, first-party
/// plugins only) and until when. One at a time: a higher priority takes it from a lower one (which is told
/// `takeoverEnded`, `preempted`); an equal or lower one gets `busy`. Asking again while holding the bar extends it,
/// but never past `cap` from when it was first taken, and after the bar goes back the same plugin waits
/// `cooldown` (two minutes after the user closed it) before it may take it again. While a takeover is up the host
/// draws a close button at the left edge, with the plugin's name from its signature for third-party plugins.
final class Takeover {
    static let shared = Takeover()
    static func cap(_ priority: Int) -> Double { priority == 1 ? 120 : 30 }
    static let cooldown = 15.0, userCooldown = 120.0
    private(set) weak var holder: PluginSession?
    private(set) var priority = 0
    private var timer: Timer?
    private var startedAt = Date()
    private var cooldownUntil: [String: Date] = [:]

    enum Answer { case given(Double), busy(String) }

    func request(_ s: PluginSession, priority pri: Int, seconds: Double) -> Answer {
        let now = Date()
        if let until = cooldownUntil[s.pluginId], until > now {
            return .busy("It had the bar a moment ago; again in \(Int(until.timeIntervalSince(now).rounded(.up))) s")
        }
        if let h = holder, h !== s {
            if priority >= pri { return .busy("Another plugin has the bar") }
        }
        if holder === s {
            let left = Self.cap(max(pri, priority)) - now.timeIntervalSince(startedAt)
            guard left >= 1 else { return .busy("Held for as long as allowed") }
            let secs = min(seconds, left)
            priority = max(priority, pri)
            arm(secs)
            return .given(secs)
        }
        if let h = holder { h.conn.send(["type": "takeoverEnded", "reason": "preempted"]) }
        holder = s; priority = pri; startedAt = now
        arm(seconds)
        PluginHost.shared.bar?.addRegion(s.view)
        Motion.animating { PluginHost.shared.bar?.layoutRegions() }      // the banner fades in over the bar
        return .given(seconds)
    }
    private func arm(_ secs: Double) {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: secs, repeats: false) { [weak self] _ in self?.end("timeout") }
    }
    /// Gives the bar back: the holder is told why (`released`, `timeout`, `revoked`, `user` when the user closed
    /// it; nothing when it went away, `ended`).
    func end(_ reason: String) {
        timer?.invalidate(); timer = nil
        if let h = holder {
            if reason != "ended" { h.conn.send(["type": "takeoverEnded", "reason": reason]) }
            cooldownUntil[h.pluginId] = Date() + (reason == "user" ? Self.userCooldown : Self.cooldown)
        }
        holder = nil; priority = 0
        Motion.animating { PluginHost.shared.bar?.layoutRegions() }      // and fades out again
    }
    @objc func closeByUser() { end("user") }
    #if GOOB_DEBUG_HOOKS
    func debugForget() { cooldownUntil = [:] }
    #endif
}
