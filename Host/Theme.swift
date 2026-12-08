// Theme.swift: the suite theme (GoobKit's contracts/theme.md), read and watched. GoobBar only reads the file: it
// never writes theme.json and opts out of resolving the wallpaper or system colour, as the contract allows.
//
// The Touch Bar is always dark, so the colour plugins get is the dark theme's accent text (light text and thin marks
// on dark backgrounds). GoobKit derives it with `paletteFromSeed`, which has no Swift port; the contract's
// "Apps that can't run the palette code" says such an app must not approximate: it uses the file's `derived` block
// when that was made for the seed and tint in force, and otherwise its own accent until a writer catches up.
import AppKit

struct SuiteTheme: Equatable {
    /// `wallpaper`, `system`, `custom`, `external` or `app`.
    var source = "wallpaper"
    /// The seed in use (nil: the app's own accent).
    var seed: String?
    /// The colour for marks on the bar: the dark theme's accent text from `derived`, or the app's own.
    var accent = SuiteTheme.ownAccent
    /// Whether `accent` came from the file's `derived` block.
    var derived = false
    /// GoobKit's own dark accent-text, the "app's own accent" fallback.
    static let ownAccent = "#58a6ff"

    var json: JSON { ["type": "theme", "source": source, "seed": seed ?? NSNull(), "accent": accent, "derived": derived] }
}

final class ThemeWatcher {
    static let shared = ThemeWatcher()
    private(set) var current = SuiteTheme()
    var changed: ((SuiteTheme) -> Void)?
    /// The settings page's state changed without the colour moving (light or dark chosen in another Goob app).
    var pageChanged: (() -> Void)?
    private var timer: Timer?
    private var stream: FSEventStreamRef?
    private var lastKey = ""

    /// The config folder: GOOB_CONFIG_DIR (an absolute path, development builds only: a release build ignores it), the
    /// App Group container's `config/`, or for a build without a Team ID (ad hoc, or signed with the builder's own
    /// certificate) `~/Library/Application Support/Goob/config/`. Not
    /// created: a reader doesn't create it.
    static var folder: URL? {
        #if GOOB_DEBUG_HOOKS
        if let d = ProcessInfo.processInfo.environment["GOOB_CONFIG_DIR"], d.hasPrefix("/") { return URL(fileURLWithPath: d, isDirectory: true) }
        #endif
        if let team = Trust.team {
            return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "\(team).dev.goob")?.appendingPathComponent("config", isDirectory: true)
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Goob/config", isDirectory: true)
    }

    func start() {
        check()
        // a re-check every 2 s (the contract's resolver interval, and the "in case one is missed" re-check), plus
        // file system events on the folder's parent so a change shows within a fraction of a second
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.check() }
        if let dir = Self.folder?.deletingLastPathComponent() {
            var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
            let cb: FSEventStreamCallback = { _, info, _, _, _, _ in
                guard let info else { return }
                let me = Unmanaged<ThemeWatcher>.fromOpaque(info).takeUnretainedValue()
                DispatchQueue.main.async { me.check() }
            }
            if let s = FSEventStreamCreate(nil, cb, &ctx, [dir.path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.2,
                                           UInt32(kFSEventStreamCreateFlagFileEvents)) {
                FSEventStreamSetDispatchQueue(s, .main)
                FSEventStreamStart(s)
                stream = s
            }
        }
    }

    /// What the settings page is given (`pageState`), worked out with `current`.
    private var page: JSON = [:]
    private let reader = DispatchQueue(label: "dev.goob.bar.theme", qos: .utility)

    /// Reads the files off the main thread; tells `changed` (on the main thread) when the colour moved.
    func check() {
        reader.async { [weak self] in
            guard let self else { return }
            let t = self.read(), p = self.makePageState(t)
            DispatchQueue.main.async {
                let pageMoved = !(p as NSDictionary).isEqual(to: self.page)
                self.page = p
                if t != self.current { self.current = t; self.changed?(t) } else if pageMoved { self.pageChanged?() }
            }
        }
    }
    /// For the hooks: reads at once and waits (still off the main thread's own work).
    func checkNow() {
        let (t, p) = reader.sync { let t = read(); return (t, makePageState(t)) }
        let pageMoved = !(p as NSDictionary).isEqual(to: page)
        page = p
        if t != current { current = t; changed?(t) } else if pageMoved { pageChanged?() }
    }

    /// Reads one of the shared files, at most 64 KiB: opened without following a symbolic link and without
    /// blocking (a FIFO in its place can't hang the reader), and read only when it is a regular file.
    static func readFile(_ url: URL, limit: Int = 65536) -> Data? {
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_size <= off_t(limit) else { return nil }
        var d = Data(count: Int(st.st_size) + 1)
        let n = d.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
        guard n >= 0, n <= limit else { return nil }
        return d.prefix(n)
    }

    private func readJSON(_ name: String) -> JSON? {
        guard let u = Self.folder?.appendingPathComponent(name), let d = Self.readFile(u) else { return nil }
        return try? JSONSerialization.jsonObject(with: d) as? JSON
    }

    private func read() -> SuiteTheme {
        var t = SuiteTheme()
        let file = readJSON("theme.json") ?? [:]
        // a newer version: the reader's defaults, never its contents
        let f: JSON = (file.num("version") ?? 1) > 1 ? [:] : file
        let sources = ["wallpaper", "system", "custom", "external", "app"]
        if let s = f.str("source"), sources.contains(s) { t.source = s }
        let tint = f.bool("tint") ?? true
        switch t.source {
        case "app":
            return t                                            // each app its own accent
        case "custom":
            t.seed = Self.hex(f.str("custom"))
        case "external":
            if let e = readJSON("external.json"), (e.num("version") ?? 1) <= 1, let s = Self.hex(e.str("seed")) {
                t.seed = s
                // a palette written by the external tool is used as it is (it is the tool's own derivation)
                if let a = Self.hex(e.obj("dark")?.str("accent-text")), Self.contrastOnBlack(a) >= 4.5 { t.accent = a; return t }
            }
        default:   // wallpaper, system: only a seed written for this source counts (seedFrom names it)
            let from = f.str("seedFrom")?.split(separator: ":").first.map(String.init)
            if let s = Self.hex(f.str("seed")), from == t.source { t.seed = s }
        }
        // the derived block, only when it was made for this seed and tint; anything else keeps the app's own accent
        if let seed = t.seed, let d = f.obj("derived"), Self.hex(d.str("for")) == seed, (d.bool("tint") ?? true) == tint,
           let a = Self.hex(d.obj("dark")?.str("accentText")), Self.contrastOnBlack(a) >= 4.5 {
            t.accent = a
            t.derived = true
        }
        return t
    }

    /// What GoobKit's `followSuiteTheme` expects (the goobkit/theme Service's State), for the settings window,
    /// which runs GoobKit's own palette code. Read only: `locked` is set, so the page never offers to change it.
    func pageState() -> JSON { page.isEmpty ? makePageState(current) : page }

    /// Built on the reader queue. Only checked values reach the page: `external` is cut down to its seed and the
    /// `#rrggbb` colours under `light` and `dark` (at most 64 roles each, names of letters and dashes).
    private func makePageState(_ t: SuiteTheme) -> JSON {
        let file = readJSON("theme.json") ?? [:]
        let f: JSON = (file.num("version") ?? 1) > 1 ? [:] : file
        var o: JSON = ["appearance": ["system", "light", "dark"].contains(f.str("appearance") ?? "") ? f.str("appearance")! : "system",
                       "source": t.source, "custom": Self.hex(f.str("custom")) ?? "", "tint": f.bool("tint") ?? true,
                       "seed": t.seed ?? "", "external": NSNull(), "locked": true, "error": "", "ready": true]
        if t.source == "external", let e = readJSON("external.json"), (e.num("version") ?? 1) <= 1, let seed = Self.hex(e.str("seed")) {
            var x: JSON = ["version": 1, "seed": seed]
            for scheme in ["light", "dark"] {
                guard let roles = e.obj(scheme) else { continue }
                var clean: JSON = [:]
                for (k, v) in roles.prefix(64) where k.count <= 40 && k.range(of: "^[a-z][a-z0-9-]*$", options: .regularExpression) != nil {
                    if let h = Self.hex(v as? String) { clean[k] = h }
                }
                x[scheme] = clean
            }
            o["external"] = x
        }
        return o
    }

    // MARK: colour

    static func hex(_ s: String?) -> String? {
        guard let s, s.count == 7, s.hasPrefix("#"), UInt32(s.dropFirst(), radix: 16) != nil else { return nil }
        return s.lowercased()
    }
    static func rgb(_ hex: String) -> (Double, Double, Double) {
        let v = UInt32(hex.dropFirst(), radix: 16) ?? 0
        return (Double((v >> 16) & 0xff) / 255, Double((v >> 8) & 0xff) / 255, Double(v & 0xff) / 255)
    }
    private static func lin(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
    private static func gam(_ c: Double) -> Double { c <= 0.0031308 ? c * 12.92 : 1.055 * pow(c, 1 / 2.4) - 0.055 }
    static func contrastOnBlack(_ hex: String) -> Double {
        let (r, g, b) = rgb(hex)
        let y = 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
        return (y + 0.05) / 0.05
    }
}
