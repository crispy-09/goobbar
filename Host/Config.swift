// Config.swift: GoobBar's settings, in ~/Library/Application Support/GoobBar/config.json. Until the settings
// window exists, the menu bar menu changes the switches that need changing now; the rest are edited here.
import Foundation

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
    /// "wallpaper" (blurred desktop picture) or "black".
    var background = "wallpaper"
    /// The bar is handed back to the regular Touch Bar.
    var barHidden = false
    var showMenuBarIcon = true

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
    }
}

final class ConfigStore {
    static let shared = ConfigStore()
    static let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("GoobBar", isDirectory: true)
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
