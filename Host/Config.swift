// Config.swift: GoobBar's settings, in ~/Library/Application Support/GoobBar/config.json. Until the settings
// window exists, the menu bar menu changes the switches that need changing now; the rest are edited here.
import Foundation

struct Config: Codable {
    /// Plugins the user has switched off (by id). Every plugin found is on unless listed here.
    var pluginsOff: [String] = []
    /// Left-to-right order of plugins on the bar (ids); plugins not listed follow in the order they connect.
    var order: [String] = ["dev.goob.bar.media"]
    /// Media sources the user has switched on (by descriptor id).
    var sourcesOn: [String] = Config.defaultSources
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

    #if GOOB_TEST_SOURCE
    static let defaultSources = ["dev.goob.music", "dev.goob.testsource"]
    #else
    static let defaultSources = ["dev.goob.music"]
    #endif

    init() {}
    // every field optional in the file: missing ones keep their defaults
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        let def = Config()
        pluginsOff = (try? c.decode([String].self, forKey: .pluginsOff)) ?? def.pluginsOff
        order = (try? c.decode([String].self, forKey: .order)) ?? def.order
        sourcesOn = (try? c.decode([String].self, forKey: .sourcesOn)) ?? def.sourcesOn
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
        c = (try? Data(contentsOf: u)).flatMap { try? JSONDecoder().decode(Config.self, from: $0) } ?? Config()
    }

    private func save() {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let d = try? e.encode(c) else { return }
        try? d.write(to: url, options: .atomic)
    }
}

var cfg: Config { ConfigStore.shared.c }
