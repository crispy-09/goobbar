// Theme.swift: the suite theme (GoobKit's contracts/theme.md), read and watched. GoobBar only reads the file: it
// never writes theme.json (it opts out of resolving, as the contract allows). When the colour comes from the
// wallpaper or the system and no app has written a seed for it yet, GoobBar finds one for itself, in memory only.
//
// The Touch Bar is always dark, so the colour plugins get is the dark theme's `accent-text` (light text and thin
// marks on dark backgrounds). GoobKit derives it with `paletteFromSeed` in Material's HCT space; there is no Swift
// port, so this is an approximation in CIE LCh (L* is HCT's tone; the hue and chroma are close but not equal):
// the seed's hue at tone 72–85 (the seed's own tone clamped into that band), chroma held to that of HCT 48 or the
// seed's, whichever is lower, and lowered until the colour fits in sRGB. docs/contract-feedback.md has the gap.
import AppKit

struct SuiteTheme: Equatable {
    /// `wallpaper`, `system`, `custom`, `external` or `app`.
    var source = "wallpaper"
    /// The seed in use (nil: the app's own accent).
    var seed: String?
    /// The colour for marks on the bar: the dark theme's accent-text.
    var accent = SuiteTheme.ownAccent
    /// GoobKit's own dark accent-text, the "app's own accent" fallback.
    static let ownAccent = "#58a6ff"

    var json: JSON { ["type": "theme", "source": source, "seed": seed ?? NSNull(), "accent": accent] }
}

final class ThemeWatcher {
    static let shared = ThemeWatcher()
    private(set) var current = SuiteTheme()
    var changed: ((SuiteTheme) -> Void)?
    private var timer: Timer?
    private var stream: FSEventStreamRef?
    private var lastKey = ""
    private var localSeed: (key: String, seed: String?)?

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

    /// Reads the file and the inputs; tells `changed` when the colour moved. Cheap when nothing changed: the file
    /// is at most 64 KiB, and the wallpaper is only decoded when its path, size or date changes.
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
        let custom = Self.hex(f.str("custom"))
        let fileSeed = Self.hex(f.str("seed"))
        let seedFromSource = f.str("seedFrom")?.split(separator: ":").first.map(String.init)
        switch t.source {
        case "app":
            t.seed = nil
        case "custom":
            t.seed = custom
        case "external":
            if let e = readJSON("external.json"), (e.num("version") ?? 1) <= 1, let s = Self.hex(e.str("seed")) {
                t.seed = s
                if let a = Self.hex(e.obj("dark")?.str("accent-text")), Self.contrastOnBlack(a) >= 4.5 { t.accent = a; return t }
            }
        default:   // wallpaper, system: the seed written for this source, else one found here (not written)
            if let s = fileSeed, seedFromSource == t.source { t.seed = s }
            else { t.seed = localResolve(t.source) }
        }
        if let s = t.seed { t.accent = Self.accentText(fromSeed: s) }
        return t
    }

    /// What the contract's resolver would find, kept in memory: the wallpaper's main colour (falling back to the
    /// system accent), or the system accent. Only recomputed when the input's fingerprint changes.
    private func localResolve(_ source: String) -> String? {
        let accent = Self.hexOf(NSColor.controlAccentColor)
        guard source == "wallpaper" else { return accent }
        let screen = NSScreen.screens.first(where: { $0.frame.origin == .zero }) ?? NSScreen.main
        guard let s = screen, let u = NSWorkspace.shared.desktopImageURL(for: s) else { return accent }
        let a = try? FileManager.default.attributesOfItem(atPath: u.path)
        let key = "\(u.path)|\((a?[.size] as? NSNumber)?.intValue ?? 0)|\((a?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"
        if let l = localSeed, l.key == key { return l.seed ?? accent }
        let seed = Self.wallpaperSeed(u)
        localSeed = (key, seed)
        return seed ?? accent
    }

    // MARK: colour

    static func hex(_ s: String?) -> String? {
        guard let s, s.count == 7, s.hasPrefix("#"), UInt32(s.dropFirst(), radix: 16) != nil else { return nil }
        return s.lowercased()
    }
    static func hexOf(_ c: NSColor) -> String? {
        guard let r = c.usingColorSpace(.sRGB) else { return nil }
        return String(format: "#%02x%02x%02x", Int((r.redComponent * 255).rounded()), Int((r.greenComponent * 255).rounded()), Int((r.blueComponent * 255).rounded()))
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

    /// sRGB → CIE LCh(ab), D65.
    static func lch(_ r: Double, _ g: Double, _ b: Double) -> (l: Double, c: Double, h: Double) {
        let R = lin(r), G = lin(g), B = lin(b)
        let x = (0.4124 * R + 0.3576 * G + 0.1805 * B) / 0.95047
        let y = 0.2126 * R + 0.7152 * G + 0.0722 * B
        let z = (0.0193 * R + 0.1192 * G + 0.9505 * B) / 1.08883
        func f(_ t: Double) -> Double { t > 216.0 / 24389 ? cbrt(t) : (24389.0 / 27 * t + 16) / 116 }
        let L = 116 * f(y) - 16, A = 500 * (f(x) - f(y)), Bb = 200 * (f(y) - f(z))
        return (L, (A * A + Bb * Bb).squareRoot(), atan2(Bb, A))
    }
    /// CIE LCh(ab) → sRGB, nil when out of gamut.
    static func rgb(l: Double, c: Double, h: Double) -> (Double, Double, Double)? {
        let A = c * cos(h), Bb = c * sin(h)
        let fy = (l + 16) / 116, fx = fy + A / 500, fz = fy - Bb / 200
        func inv(_ t: Double) -> Double { t * t * t > 216.0 / 24389 ? t * t * t : (116 * t - 16) / (24389.0 / 27) }
        let x = inv(fx) * 0.95047, y = inv(fy), z = inv(fz) * 1.08883
        let R = 3.2406 * x - 1.5372 * y - 0.4986 * z, G = -0.9689 * x + 1.8758 * y + 0.0415 * z, B = 0.0557 * x - 0.2040 * y + 1.0570 * z
        let out = (gam(R), gam(G), gam(B))
        let ok = [out.0, out.1, out.2].allSatisfy { $0 >= -0.001 && $0 <= 1.001 }
        return ok ? (min(1, max(0, out.0)), min(1, max(0, out.1)), min(1, max(0, out.2))) : nil
    }

    /// The dark theme's accent-text for a seed (see the note at the top: an approximation of GoobKit's).
    static func accentText(fromSeed seed: String) -> String {
        let (r, g, b) = rgb(seed)
        let s = lch(r, g, b)
        guard s.c >= 4 else {                                   // a grey seed gives a grey accent (Graphite)
            let t = max(72, min(85, s.l))
            return rgb(l: t, c: 0, h: 0).map { String(format: "#%02x%02x%02x", Int($0.0 * 255), Int($0.1 * 255), Int($0.2 * 255)) } ?? ownAccentFallback
        }
        let tone = max(72, min(85, s.l))
        var c = min(s.c, 62)                                    // about HCT chroma 48 at these tones
        while c >= 0 {
            if let o = rgb(l: tone, c: c, h: s.h) {
                return String(format: "#%02x%02x%02x", Int((o.0 * 255).rounded()), Int((o.1 * 255).rounded()), Int((o.2 * 255).rounded()))
            }
            c -= 2
        }
        return ownAccentFallback
    }
    private static let ownAccentFallback = SuiteTheme.ownAccent

    /// The wallpaper's main colour, approximating Material's quantise-and-score: the picture at most 64 px, pixels
    /// grouped by hue (36 bins), each bin scored by how many pixels it has times how colourful they are, the best
    /// bin's average. Nil for a picture that can't be read or has no colour to speak of.
    static func wallpaperSeed(_ url: URL) -> String? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                                     kCGImageSourceThumbnailMaxPixelSize: 64] as CFDictionary) else { return nil }
        let w = cg.width, h = cg.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        var score = [Double](repeating: 0, count: 36), sums = [(Double, Double, Double, Double)](repeating: (0, 0, 0, 0), count: 36)
        for i in stride(from: 0, to: px.count, by: 4) {
            let r = Double(px[i]) / 255, g = Double(px[i + 1]) / 255, b = Double(px[i + 2]) / 255
            let c = lch(r, g, b)
            guard c.c > 12, c.l > 15, c.l < 95 else { continue }
            var deg = c.h * 180 / .pi; if deg < 0 { deg += 360 }
            let bin = min(35, Int(deg / 10))
            score[bin] += c.c
            sums[bin].0 += r; sums[bin].1 += g; sums[bin].2 += b; sums[bin].3 += 1
        }
        guard let best = score.indices.max(by: { score[$0] < score[$1] }), sums[best].3 >= Double(w * h) * 0.01 else { return nil }
        let n = sums[best].3
        return String(format: "#%02x%02x%02x", Int(sums[best].0 / n * 255), Int(sums[best].1 / n * 255), Int(sums[best].2 / n * 255))
    }
}
