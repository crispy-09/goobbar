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
    private var timer: Timer?
    private var stream: FSEventStreamRef?
    private var lastKey = ""

    /// The config folder: GOOB_CONFIG_DIR (development only), the App Group container's `config/`, or for an ad hoc
    /// build `~/Library/Application Support/Goob/config/`. Not created: a reader doesn't create it.
    static var folder: URL? {
        if let d = ProcessInfo.processInfo.environment["GOOB_CONFIG_DIR"], d.hasPrefix("/") { return URL(fileURLWithPath: d, isDirectory: true) }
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

    /// Reads the file; tells `changed` when the colour moved. Cheap: the file is at most 64 KiB.
    func check() {
        let t = read()
        if t != current { current = t; changed?(t) }
    }

    private func readJSON(_ name: String) -> JSON? {
        guard let u = Self.folder?.appendingPathComponent(name),
              let a = try? FileManager.default.attributesOfItem(atPath: u.path), ((a[.size] as? NSNumber)?.intValue ?? 0) <= 65536,
              let d = try? Data(contentsOf: u) else { return nil }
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
    func pageState() -> JSON {
        let file = readJSON("theme.json") ?? [:]
        let f: JSON = (file.num("version") ?? 1) > 1 ? [:] : file
        var o: JSON = ["appearance": ["system", "light", "dark"].contains(f.str("appearance") ?? "") ? f.str("appearance")! : "system",
                       "source": current.source, "custom": Self.hex(f.str("custom")) ?? "", "tint": f.bool("tint") ?? true,
                       "seed": current.seed ?? "", "external": NSNull(), "locked": true, "error": "", "ready": true]
        if current.source == "external", let e = readJSON("external.json") { o["external"] = e }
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
