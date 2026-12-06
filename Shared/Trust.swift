// Trust.swift: who is at the other end of a Unix socket. The model is GoobLink's private channel
// (PrivateChannel.swift) and the media source contract's "Trust" section:
//   1. same user (getpeereid);
//   2. the peer's running code (named by its audit token, not a reusable process id) satisfies
//      `anchor apple generic and identifier "<id>" and certificate leaf[subject.OU] = "<own Team ID>"`
//      for one of the allowed identifiers;
//   3. an app without a Team ID of its own (an ad hoc build) trusts nobody.
// Third-party plugins are matched against requirements the user approved (their designated requirement).
import Foundation
import Security
import CryptoKit

enum Trust {
    struct Identity { let identifier: String; let team: String? }

    /// What a peer's signature says, for showing the user (unverified beyond "it is what the code is signed as").
    struct Description {
        let identifier: String?
        let team: String?
        let developer: String?
        let requirement: String?       // designated requirement, as text
    }

    private static func describe(_ code: SecCode) -> Identity? {
        var st: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &st) == errSecSuccess, let st else { return nil }
        var dict: CFDictionary?
        guard SecCodeCopySigningInformation(st, SecCSFlags(rawValue: kSecCSSigningInformation), &dict) == errSecSuccess,
              let d = dict as? [String: Any], let id = d[kSecCodeInfoIdentifier as String] as? String else { return nil }
        return Identity(identifier: id, team: d[kSecCodeInfoTeamIdentifier as String] as? String)
    }

    static let own: Identity? = {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        return describe(code)
    }()

    /// This program's Team ID, if it has a proper one.
    static var team: String? {
        guard let t = own?.team, t.range(of: "^[A-Z0-9]{10}$", options: .regularExpression) != nil else { return nil }
        return t
    }

    /// Whether this program can check others at all.
    static var strict: Bool { team != nil }

    static func sameUser(_ fd: Int32) -> Bool {
        var uid: uid_t = 0, gid: gid_t = 0
        return getpeereid(fd, &uid, &gid) == 0 && uid == getuid()
    }

    static func peerCode(_ fd: Int32) -> SecCode? {
        var token = audit_token_t()
        var len = socklen_t(MemoryLayout<audit_token_t>.size)
        let SOL_LOCAL: Int32 = 0, LOCAL_PEERTOKEN: Int32 = 0x006
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &len) == 0 else { return nil }
        let data = Data(bytes: &token, count: MemoryLayout<audit_token_t>.size)
        var code: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributeAudit: data] as CFDictionary, [], &code) == errSecSuccess else { return nil }
        return code
    }

    /// Which of the `allowed` identifiers (same team as this program) is at the other end, or nil.
    /// `approved` are extra requirements, as text (third-party code the user allowed); a match returns its identifier.
    static func peer(of fd: Int32, among allowed: [String], approved: [String] = []) -> Identity? {
        guard sameUser(fd), let team, let code = peerCode(fd) else { return nil }
        for id in allowed where id.range(of: "^[A-Za-z0-9.-]+$", options: .regularExpression) != nil {
            let text = "anchor apple generic and identifier \"\(id)\" and certificate leaf[subject.OU] = \"\(team)\""
            if satisfies(code, text) { return Identity(identifier: id, team: team) }
        }
        for text in approved where satisfies(code, text) {
            return describe(code)
        }
        return nil
    }

    /// Whether the peer's running code satisfies `requirement` (text). Unlike `peer(of:among:)` this doesn't need a
    /// Team ID of this program's own: a third-party or ad hoc plugin uses it to check the host against the
    /// requirement pinned in the SDK.
    static func peer(of fd: Int32, satisfies requirement: String) -> Bool {
        guard sameUser(fd), let code = peerCode(fd) else { return false }
        return satisfies(code, requirement)
    }

    /// The requirement a first-party program (`id`, this program's team) satisfies, or nil without a Team ID.
    static func firstParty(_ id: String) -> String? {
        guard let team, id.range(of: "^[A-Za-z0-9.-]+$", options: .regularExpression) != nil else { return nil }
        return "anchor apple generic and identifier \"\(id)\" and certificate leaf[subject.OU] = \"\(team)\""
    }

    /// Whether the code in the file at `url` (a bundle, with everything nested in it, or a program) is intact and
    /// satisfies `requirement`: for programs the host is about to start, checked before they run.
    static func file(at url: URL, satisfies requirement: String) -> Bool {
        var st: SecStaticCode?, req: SecRequirement?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &st) == errSecSuccess, let st,
              SecRequirementCreateWithString(requirement as CFString, [], &req) == errSecSuccess, let req else { return false }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        return SecStaticCodeCheckValidity(st, flags, req) == errSecSuccess
    }

    /// Whether the peer is Apple's own code (an interpreter, a system tool): never offered for approval, since
    /// allowing it would allow every script it runs.
    static func peerIsApple(_ fd: Int32) -> Bool { peer(of: fd, satisfies: "anchor apple") }

    /// The peer's process id (cheap; used only to pace connections, never to trust anything).
    static func peerPid(_ fd: Int32) -> pid_t {
        var pid: pid_t = 0
        var len = socklen_t(MemoryLayout<pid_t>.size)
        let SOL_LOCAL: Int32 = 0, LOCAL_PEERPID: Int32 = 0x002
        return getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &len) == 0 ? pid : -1
    }

    /// A plugin id that may be listed for approval: reverse-DNS, at most 128 bytes.
    static func listableId(_ id: String) -> Bool {
        id.utf8.count <= 128 && id.range(of: "^[A-Za-z0-9-]+(\\.[A-Za-z0-9-]+)+$", options: .regularExpression) != nil
    }

    private static func satisfies(_ code: SecCode, _ text: String) -> Bool {
        var req: SecRequirement?
        guard SecRequirementCreateWithString(text as CFString, [], &req) == errSecSuccess, let req else { return false }
        return SecCodeCheckValidity(code, [], req) == errSecSuccess
    }

    /// When the peer check failed: the identifier the peer's program file on disk is signed with, if that is one of
    /// `allowed` and signed by this program's own team. That is a Goob app whose file was replaced while it ran (an
    /// update in place, a rebuild): macOS checks the running process against the new file and it no longer matches.
    /// The connection is still refused; this only lets the user be told to restart it (media source contract,
    /// "After an update, restart").
    static func updatedWhileRunning(_ fd: Int32, among allowed: [String]) -> String? {
        guard let team, let code = peerCode(fd) else { return nil }
        var st: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &st) == errSecSuccess, let st else { return nil }
        var dict: CFDictionary?
        guard SecCodeCopySigningInformation(st, SecCSFlags(rawValue: kSecCSSigningInformation), &dict) == errSecSuccess,
              let d = dict as? [String: Any], let id = d[kSecCodeInfoIdentifier as String] as? String,
              allowed.contains(id), (d[kSecCodeInfoTeamIdentifier as String] as? String) == team else { return nil }
        return id
    }

    /// What the peer's signature says (for the "Other plugins" list). Nil when it has no readable signature.
    static func describePeer(_ fd: Int32) -> Description? {
        guard sameUser(fd), let code = peerCode(fd) else { return nil }
        var st: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &st) == errSecSuccess, let st else { return nil }
        return describe(static: st)
    }

    /// What the signature of the code at `url` (a bundle or a program) says, without running it: for installed
    /// plugins, which are listed for approval before they are ever started.
    static func describe(at url: URL) -> Description? {
        var st: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &st) == errSecSuccess, let st,
              SecStaticCodeCheckValidity(st, [], nil) == errSecSuccess else { return nil }
        return describe(static: st)
    }

    private static func describe(static st: SecStaticCode) -> Description? {
        var dict: CFDictionary?
        guard SecCodeCopySigningInformation(st, SecCSFlags(rawValue: kSecCSSigningInformation), &dict) == errSecSuccess,
              let d = dict as? [String: Any] else { return nil }
        var developer: String?
        if let certs = d[kSecCodeInfoCertificates as String] as? [SecCertificate], let leaf = certs.first {
            var cn: CFString?
            if SecCertificateCopyCommonName(leaf, &cn) == errSecSuccess { developer = cn as String? }
        }
        var reqText: String?
        var req: SecRequirement?
        if SecCodeCopyDesignatedRequirement(st, [], &req) == errSecSuccess, let req {
            var s: CFString?
            if SecRequirementCopyString(req, [], &s) == errSecSuccess { reqText = s as String? }
        }
        return Description(identifier: d[kSecCodeInfoIdentifier as String] as? String,
                           team: d[kSecCodeInfoTeamIdentifier as String] as? String,
                           developer: developer, requirement: reqText)
    }
}

/// The Goob runtime folder of the media source contract, on macOS: the App Group container of the Goob apps'
/// team, `~/Library/Group Containers/<TeamID>.dev.goob/run/`. Only reachable through
/// `containerURL(forSecurityApplicationGroupIdentifier:)`, which creates the container: creating the path with
/// mkdir is refused (EPERM). Every program that uses it carries the application-groups entitlement.
enum GoobRuntime {
    /// A source's file names in the folder: the first 12 hex digits (lowercase) of the SHA-256 of its id's UTF-8
    /// bytes (`dev.goob.music` → `91e8eccd5bd6`), so socket paths stay short whatever the id.
    static func key(_ id: String) -> String {
        SHA256.hash(data: Data(id.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
    }

    /// A valid source id: 1 to 128 bytes of A–Z a–z 0–9 . -
    static func validId(_ id: String) -> Bool {
        id.utf8.count >= 1 && id.utf8.count <= 128 && id.range(of: "^[A-Za-z0-9.-]+$", options: .regularExpression) != nil
    }

    /// Whether `id` is equal to or below (`<identifier>.…`) one of `identifiers`: a known source id, and the id a
    /// program signed as that identifier may serve (contract check 3).
    static func fits(_ id: String, _ identifiers: [String]) -> Bool {
        identifiers.contains { id == $0 || id.hasPrefix($0 + ".") }
    }

    static func folder() -> URL? { folderOrProblem().url }

    /// The runtime folder, or why there is none, in words for the user.
    static func folderOrProblem() -> (url: URL?, problem: String?) {
        guard let team = Trust.team else { return (nil, "This copy isn't signed by a developer, so it can't check other Goob apps and won't connect to them") }
        guard let base = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "\(team).dev.goob") else {
            return (nil, "The Goob runtime folder isn't available (this copy lacks the App Group entitlement)")
        }
        let run = base.appendingPathComponent("run", isDirectory: true)
        var st = stat()
        if lstat(run.path, &st) != 0 { mkdir(run.path, 0o700) }               // "exists" from a race is fine
        // Found as a symbolic link, with another owner or with wider permissions: not used (the contract's rule).
        guard lstat(run.path, &st) == 0 else { return (nil, "The Goob runtime folder couldn't be made") }
        guard st.st_mode & S_IFMT == S_IFDIR, st.st_uid == getuid(), st.st_mode & 0o077 == 0 else {
            return (nil, "The Goob runtime folder isn't usable (a link, another owner, or open to others): \(run.path)")
        }
        return (run, nil)
    }
}
