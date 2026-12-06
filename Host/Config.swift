// Config.swift: GoobBar's settings, in ~/Library/Application Support/GoobBar/config.json. Until the settings
// window exists, the menu bar menu changes the switches that need changing now; the rest are edited here.
import Foundation

/// A plugin setting's value: a switch or a choice.
enum SettingValue: Codable, Equatable {
    case bool(Bool), string(String)
    var bool: Bool? { if case .bool(let b) = self { return b }; return nil }
    var string: String? { if case .string(let s) = self { return s }; return nil }
    init(from d: Decoder) throws {
        let c = try d.singleValueContainer()
        if let b = try? c.decode(Bool.self) { self = .bool(b) } else { self = .string(try c.decode(String.self)) }
    }
    func encode(to e: Encoder) throws {
        var c = e.singleValueContainer()
        switch self { case .bool(let b): try c.encode(b); case .string(let s): try c.encode(s) }
    }
}

struct Config: Codable {
    /// Plugins the user has switched off (by id). Every plugin found is on unless listed here.
    var pluginsOff: [String] = []
    /// Left-to-right order of plugins on the bar (ids); plugins not listed follow in the order they connect.
    var order: [String] = ["dev.goob.bar.media"]
    /// The user's choices about media sources, by source id: true on, false off. Only choices the user made are
    /// stored; a known source with no stored choice is on (media source contract, check 4), so a first-party
    /// source that appears later is on from the start.
    var sourceChoices: [String: Bool] = [:]
    /// Third-party plugins the user approved: designated requirement (text) by identifier.
    var approved: [String: String] = [:]
    /// Third-party plugins the user turned down (by identifier): not listed for approval again.
    var denied: [String] = []
    /// Grants the user turned on beyond a plugin's defaults, per plugin id (`toast`, `topic:media`, …).
    var grantsOn: [String: [String]] = [:]
    /// Grants the user turned off, per plugin id.
    var grantsOff: [String: [String]] = [:]
    /// "wallpaper" (blurred desktop picture), "black", or "artwork" (the cover of what plays, blurred, offered by the
    /// media plugin; the wallpaper when there is none).
    var background = "wallpaper"
    /// The bar is handed back to the regular Touch Bar.
    var barHidden = false
    var showMenuBarIcon = true
    /// Where each of the strip's own buttons is (SystemStrip.swift): "bar", "more" (behind ‹) or "off", by button
    /// id; only what the user changed.
    var strip: [String: String] = [:]
    /// Plugins' own settings (what each declared with `settings`), only the values the user changed, by plugin id.
    var pluginSettings: [String: [String: SettingValue]] = [:]

    /// Whether the user has a media source switched on.
    func sourceOn(_ id: String) -> Bool { sourceChoices[id] ?? GoobRuntime.fits(id, sourceApps) }

    init() {}
    // every field optional in the file: missing ones keep their defaults
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        let def = Config()
        pluginsOff = (try? c.decode([String].self, forKey: .pluginsOff)) ?? def.pluginsOff
        order = (try? c.decode([String].self, forKey: .order)) ?? def.order
        sourceChoices = (try? c.decode([String: Bool].self, forKey: .sourceChoices)) ?? def.sourceChoices
        approved = (try? c.decode([String: String].self, forKey: .approved)) ?? def.approved
        denied = (try? c.decode([String].self, forKey: .denied)) ?? def.denied
        grantsOn = (try? c.decode([String: [String]].self, forKey: .grantsOn)) ?? def.grantsOn
        grantsOff = (try? c.decode([String: [String]].self, forKey: .grantsOff)) ?? def.grantsOff
        background = (try? c.decode(String.self, forKey: .background)) ?? def.background
        barHidden = (try? c.decode(Bool.self, forKey: .barHidden)) ?? def.barHidden
        showMenuBarIcon = (try? c.decode(Bool.self, forKey: .showMenuBarIcon)) ?? def.showMenuBarIcon
        pluginSettings = (try? c.decode([String: [String: SettingValue]].self, forKey: .pluginSettings)) ?? def.pluginSettings
        strip = (try? c.decode([String: String].self, forKey: .strip)) ?? def.strip
    }
}

final class ConfigStore {
    static let shared = ConfigStore()
    /// GoobBar's folder: config, plugin socket, lock, installed plugins, hook files. Development builds take
    /// `GOOBBAR_HOME` (an absolute path) instead, so a second host can run beside the one on the Touch Bar with
    /// its own socket and lock (use it with `GOOBBAR_PREVIEW=1`); release builds ignore it.
    static let dir: URL = {
        #if GOOB_DEBUG_HOOKS
        if let h = ProcessInfo.processInfo.environment["GOOBBAR_HOME"], h.hasPrefix("/") {
            try? FileManager.default.createDirectory(atPath: h, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            return URL(fileURLWithPath: h, isDirectory: true)
        }
        #endif
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("GoobBar", isDirectory: true)
    }()
    static let changed = Notification.Name("GoobBarConfigChanged")
    private var url: URL { Self.dir.appendingPathComponent("config.json") }

    var c: Config { didSet { save(); NotificationCenter.default.post(name: Self.changed, object: nil) } }

    private init() {
        try? FileManager.default.createDirectory(at: Self.dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        chmod(Self.dir.path, 0o700)
        let u = Self.dir.appendingPathComponent("config.json")
        let data = try? Data(contentsOf: u)
        let loaded = data.flatMap { try? JSONDecoder().decode(Config.self, from: $0) } ?? Config()
        if let data, let migrated = Self.migrated(loaded, from: data) { c = migrated; save() } else { c = loaded }
    }

    /// Files written before `sourceChoices` hold `sourcesOn`, the list of sources switched on, which started as
    /// every first-party source. A first-party source missing from it was switched off by the user: that becomes a
    /// stored "off". Sources on the list need nothing stored (on is the default). The old key is then dropped.
    private static func migrated(_ c: Config, from data: Data) -> Config? {
        guard let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let old = raw["sourcesOn"] as? [String], raw["sourceChoices"] == nil else { return nil }
        var n = c
        for id in sourceApps where !old.contains(id) { n.sourceChoices[id] = false }
        NSLog("GoobBar: config migrated: sourcesOn %@ became sourceChoices %@", old, n.sourceChoices)
        return n                    // saved without the old key
    }

    private func save() {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let d = try? e.encode(c) else { return }
        try? d.write(to: url, options: .atomic)
    }
}

var cfg: Config { ConfigStore.shared.c }
