// Install.swift: reading plugin bundles without following links, adding a plugin bundle the user chose (settings
// window: "Add Plugin…" or a drop) and removing an installed one. Adding never approves: a third-party plugin
// lands in "waiting to be allowed" through the same path as a bundle copied into Plugins/ by hand.
import Foundation

/// What a `.goobplugin` folder says about itself, read from `Contents/Info.plist` directly (not through `Bundle`,
/// which caches by path and would keep showing a replaced plugin's old identity), with every step checked by
/// `lstat`: the bundle, `Contents`, the plist and the program must be a real folder and real files, not links.
struct PluginBundle {
    let id: String, name: String, exe: URL, url: URL

    static func isDir(_ p: String) -> Bool { var s = stat(); return lstat(p, &s) == 0 && (s.st_mode & S_IFMT) == S_IFDIR }
    static func isFile(_ p: String) -> Bool { var s = stat(); return lstat(p, &s) == 0 && (s.st_mode & S_IFMT) == S_IFREG }

    static func read(_ url: URL) -> PluginBundle? {
        let b = url.standardizedFileURL
        guard b.pathExtension == "goobplugin", isDir(b.path), isDir(b.appendingPathComponent("Contents").path) else { return nil }
        let plist = b.appendingPathComponent("Contents/Info.plist")
        var st = stat()
        guard isFile(plist.path), lstat(plist.path, &st) == 0, st.st_size < 256 * 1024,
              let data = try? Data(contentsOf: plist),
              let info = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
              let id = info["CFBundleIdentifier"] as? String, Trust.listableId(id),
              let exeName = info["CFBundleExecutable"] as? String,
              exeName.range(of: "^[A-Za-z0-9][A-Za-z0-9 ._-]{0,63}$", options: .regularExpression) != nil,
              isDir(b.appendingPathComponent("Contents/MacOS").path) else { return nil }
        let exe = b.appendingPathComponent("Contents/MacOS").appendingPathComponent(exeName)
        guard isFile(exe.path) else { return nil }
        let name = (info["CFBundleName"] as? String).map { capped($0, 60) }.flatMap { $0.isEmpty ? nil : $0 } ?? id
        return PluginBundle(id: id, name: name, exe: exe, url: b)
    }
}

enum PluginInstaller {
    /// Most a plugin bundle may hold, in bytes and in files.
    static let maxBytes: Int64 = 256 << 20, maxFiles = 4000

    /// Checks a chosen bundle, copies it into `Plugins/` as `<id>.goobplugin` (the name comes from its checked
    /// identifier, never from the folder's own name), checks the copy again and starts the usual trust path.
    /// Calls `done` on the main thread with the plugin's id and name, or a plain reason it wasn't added.
    static func add(_ src: URL, _ done: @escaping (Result<(String, String), Problem>) -> Void) {
        let bundled = Set(Launcher.shared.available().filter(\.bundled).map(\.id))
        DispatchQueue.global(qos: .userInitiated).async {
            let r = copyChecked(src, bundled: bundled)
            DispatchQueue.main.async {
                if case .success = r { Launcher.shared.startAll(); PluginHost.shared.changed?() }
                done(r)
            }
        }
    }

    struct Problem: Error { let text: String }

    private static func check(_ b: URL, bundled: Set<String>) -> Result<PluginBundle, Problem> {
        guard b.pathExtension == "goobplugin" else { return .failure(Problem(text: "That isn’t a GoobBar plugin. Plugins end in .goobplugin.")) }
        guard let p = PluginBundle.read(b) else { return .failure(Problem(text: "That isn’t a GoobBar plugin, or it is damaged.")) }
        guard Trust.strict else { return .failure(Problem(text: "This copy of GoobBar isn’t signed, so it can’t add plugins.")) }
        if bundled.contains(p.id) { return .failure(Problem(text: "\(p.id) is already built into GoobBar.")) }
        guard Trust.file(at: b, satisfies: "identifier \"\(p.id)\"") else {
            return .failure(Problem(text: "That plugin isn’t signed, or was changed after it was signed."))
        }
        if Trust.file(at: b, satisfies: "anchor apple") { return .failure(Problem(text: "Apple’s own programs can’t be added as plugins.")) }
        if firstPartyPlugins.contains(p.id), !(Trust.firstParty(p.id).map { Trust.file(at: b, satisfies: $0) } ?? false) {
            return .failure(Problem(text: "\(p.id) is the name of one of GoobBar’s own plugins, but that plugin isn’t signed by Goob."))
        }
        return .success(p)
    }

    /// Walks the bundle without following links: counts its size and refuses links that are absolute or lead
    /// out of it (the signature check refuses those too; this keeps them from being copied at all).
    private static func walk(_ b: URL) -> Problem? {
        let root = b.standardizedFileURL.path
        guard let e = FileManager.default.enumerator(at: b, includingPropertiesForKeys: [.isSymbolicLinkKey, .fileSizeKey], options: [], errorHandler: { _, _ in false }) else {
            return Problem(text: "GoobBar couldn’t read that plugin.")
        }
        var bytes: Int64 = 0, files = 0
        for case let u as URL in e {
            files += 1
            if files > maxFiles { return Problem(text: "That plugin is too large to add.") }
            let v = try? u.resourceValues(forKeys: [.isSymbolicLinkKey, .fileSizeKey])
            if v?.isSymbolicLink == true {
                guard let dest = try? FileManager.default.destinationOfSymbolicLink(atPath: u.path), !dest.hasPrefix("/") else {
                    return Problem(text: "That plugin links to files outside itself.")
                }
                let resolved = (u.deletingLastPathComponent().path as NSString).appendingPathComponent(dest)
                guard (resolved as NSString).standardizingPath.hasPrefix(root + "/") else { return Problem(text: "That plugin links to files outside itself.") }
            }
            bytes += Int64(v?.fileSize ?? 0)
            if bytes > maxBytes { return Problem(text: "That plugin is too large to add.") }
        }
        return nil
    }

    private static func copyChecked(_ src: URL, bundled: Set<String>) -> Result<(String, String), Problem> {
        let src = src.standardizedFileURL
        let p: PluginBundle
        switch check(src, bundled: bundled) { case .failure(let e): return .failure(e); case .success(let v): p = v }
        if let e = walk(src) { return .failure(e) }
        let dir = Launcher.installedDir
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        chmod(dir.path, 0o700)
        guard PluginBundle.isDir(dir.path) else { return .failure(Problem(text: "GoobBar’s Plugins folder isn’t usable.")) }
        if src.deletingLastPathComponent().path == dir.path, src.lastPathComponent == "\(p.id).goobplugin" {
            return .success((p.id, p.name))                       // already in place
        }
        // copied beside the others under a hidden name the launcher skips, checked again as it lies, then moved
        // into place (copyItem copies links as links)
        let tmp = dir.appendingPathComponent(".adding-\(UUID().uuidString).goobplugin")
        defer { try? fm.removeItem(at: tmp) }
        do { try fm.copyItem(at: src, to: tmp) } catch { return .failure(Problem(text: "GoobBar couldn’t copy that plugin.")) }
        tighten(tmp)
        // (the same checks as the first time, all of them: what lies in Plugins/ is what was checked)
        guard case .success(let copy) = check(tmp, bundled: bundled), copy.id == p.id, walk(tmp) == nil else {
            return .failure(Problem(text: "The copy of that plugin didn’t check out; it wasn’t added."))
        }
        let final = dir.appendingPathComponent("\(p.id).goobplugin")
        let old = installedCopies(p.id)
        if !old.isEmpty { DispatchQueue.main.sync { Launcher.shared.stop(p.id) } }
        for u in old { try? fm.removeItem(at: u) }               // a link is removed, never followed
        do { try fm.moveItem(at: tmp, to: final) } catch { return .failure(Problem(text: "GoobBar couldn’t put that plugin in place.")) }
        return .success((p.id, p.name))
    }

    /// Takes group and others' write (and set-id bits) off everything in a copied bundle (links are left alone, never followed), so
    /// only this user can change what the launcher checks and starts.
    private static func tighten(_ b: URL) {
        var paths = [b.path]
        if let e = FileManager.default.enumerator(atPath: b.path) { for case let rel as String in e { paths.append(b.path + "/" + rel) } }
        for p in paths {
            var st = stat()
            guard lstat(p, &st) == 0, (st.st_mode & S_IFMT) != S_IFLNK, st.st_mode & 0o7022 != 0 else { continue }
            chmod(p, st.st_mode & 0o755)
        }
    }

    /// The installed copies of a plugin in `Plugins/` (its folders, and any link named like one).
    static func installedCopies(_ id: String) -> [URL] {
        let dir = Launcher.installedDir
        guard let list = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return [] }
        return list.filter { u in
            guard u.pathExtension == "goobplugin", !u.lastPathComponent.hasPrefix(".") else { return false }
            if u.lastPathComponent == "\(id).goobplugin" { return true }
            return PluginBundle.read(u)?.id == id
        }
    }

    /// Removes an installed plugin: stops it, deletes its copies in `Plugins/` (links are removed, not followed)
    /// and forgets its approval, grants and settings. Plugins built into the app can't be removed.
    @discardableResult
    static func remove(_ id: String) -> Bool {
        let copies = installedCopies(id)
        guard !copies.isEmpty, !Launcher.shared.available().contains(where: { $0.bundled && $0.id == id }) else { return false }
        Launcher.shared.stop(id)
        PluginHost.shared.disconnect(id)
        for u in copies where u.deletingLastPathComponent().standardizedFileURL.path == Launcher.installedDir.standardizedFileURL.path {
            try? FileManager.default.removeItem(at: u)
        }
        Launcher.shared.forget(id)
        PluginHost.shared.forget(id)
        return true
    }
}
