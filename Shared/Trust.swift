// Trust.swift: who is at the other end of a Unix socket. The model is GoobLink's private channel
// (PrivateChannel.swift) and the media source contract's "Trust" section:
//   1. same user (getpeereid);
//   2. the peer's running code (named by its audit token, not a reusable process id) satisfies, for one of the
//      allowed identifiers, the requirement of this program's own signer (`Signer`):
//        team mode: `anchor apple generic and identifier "<id>" and certificate leaf[subject.OU] = "<own Team ID>"`
//        own-certificate mode (signed with a certificate that has no Team ID, such as one made in Keychain Access):
//          `identifier "<id>" and certificate leaf = H"<SHA-1 of this program's own leaf certificate>"`
//   3. an app signed ad hoc (no certificate at all) trusts nobody.
// Third-party plugins are matched against requirements the user approved (their designated requirement).
import Foundation
import Security
import CryptoKit

enum Trust {
    struct Identity { let identifier: String; let team: String?; var certificate: String? = nil }

    /// How a program is signed, as far as trust goes: by a developer team, with a certificate that has no Team ID
    /// (the user's own, made in Keychain Access), or not at all (ad hoc: trusts nobody).
    enum Signer: Equatable {
        case team(String)
        case certificate(String)       // SHA-1 of the leaf certificate's DER bytes, lowercase hex
        case none

        /// From a signature's Team ID and leaf certificate hash. A Team ID that is there but malformed trusts nobody.
        static func from(team: String?, certificate: String?) -> Signer {
            if let t = team, !t.isEmpty {
                return validTeam(t) ? .team(t) : .none
            }
            if let c = certificate, validHash(c) { return .certificate(c) }
            return .none
        }

        /// What a peer signed as `id` must satisfy, or nil (ad hoc, or an id that can't go into a requirement).
        func requirement(_ id: String) -> String? {
            guard Trust.validIdentifier(id) else { return nil }
            switch self {
            case .team(let t) where Trust.validTeam(t):
                return "anchor apple generic and identifier \"\(id)\" and certificate leaf[subject.OU] = \"\(t)\""
            case .certificate(let h) where Trust.validHash(h):
                return "identifier \"\(id)\" and certificate leaf = H\"\(h)\""
            default:
                return nil
            }
        }

        /// Whether a file signed with `team` and leaf `certificate` is signed the way this signer is (to word a
        /// refusal only: decisions are always a requirement checked against the running code).
        func same(team: String?, certificate: String?) -> Bool {
            switch self {
            case .team(let t): return team == t
            case .certificate(let h): return (team ?? "").isEmpty && certificate == h
            case .none: return false
            }
        }

        /// One line for a log or a build: which mode this is.
        var mode: String {
            switch self {
            case .team: return "team"
            case .certificate: return "own certificate"
            case .none: return "ad hoc: nobody"
            }
        }
    }

    static func validTeam(_ t: String) -> Bool { t.range(of: "^[A-Z0-9]{10}$", options: .regularExpression) != nil }
    static func validHash(_ h: String) -> Bool { h.range(of: "^[0-9a-f]{40}$", options: .regularExpression) != nil }
    static func validIdentifier(_ id: String) -> Bool { id.range(of: "^[A-Za-z0-9.-]+$", options: .regularExpression) != nil }

    /// SHA-1 of a certificate's DER bytes, lowercase hex: what `certificate leaf = H"..."` compares.
    static func hash(_ cert: SecCertificate) -> String {
        Insecure.SHA1.hash(data: SecCertificateCopyData(cert) as Data).map { String(format: "%02x", $0) }.joined()
    }

    /// What a peer's signature says, for showing the user (unverified beyond "it is what the code is signed as").
    struct Description {
        let identifier: String?
        let team: String?
        let developer: String?
        let requirement: String?       // designated requirement, as text
        /// SHA-1 of the leaf certificate (nil: ad hoc), and whether that certificate was issued through Apple. Only
        /// then is `developer` a name someone checked; a self-signed certificate's name is whatever its maker typed.
        var certificate: String? = nil
        var appleIssued = false

        /// Who signed it, for the user: never only a name the signer chose for itself.
        var signer: String { Trust.signerText(team: team, developer: developer, certificate: certificate, appleIssued: appleIssued) }
    }

    /// The words for who signed something (third-party plugins in settings and on the bar).
    static func signerText(team: String?, developer: String?, certificate: String?, appleIssued: Bool) -> String {
        if appleIssued, let team {
            if let developer { return "\(developer) (\(team))" }
            return "Team \(team)"
        }
        if let certificate {
            if case .certificate(let mine) = signer, mine == certificate { return "Signed with this GoobBar's own certificate" }
            let short = String(certificate.prefix(8)).uppercased()
            if let developer { return "Self-signed “\(developer)” (\(short)), not this GoobBar's certificate" }
            return "Self-signed (\(short)), not this GoobBar's certificate"
        }
        return "Not signed by a developer"
    }

    private static func describe(_ code: SecCode) -> Identity? {
        var st: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &st) == errSecSuccess, let st else { return nil }
        var dict: CFDictionary?
        guard SecCodeCopySigningInformation(st, SecCSFlags(rawValue: kSecCSSigningInformation), &dict) == errSecSuccess,
              let d = dict as? [String: Any], let id = d[kSecCodeInfoIdentifier as String] as? String else { return nil }
        return Identity(identifier: id, team: d[kSecCodeInfoTeamIdentifier as String] as? String, certificate: leafHash(d))
    }

    private static func leafHash(_ d: [String: Any]) -> String? {
        guard let certs = d[kSecCodeInfoCertificates as String] as? [SecCertificate], let leaf = certs.first else { return nil }
        return hash(leaf)
    }

    static let own: Identity? = {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        return describe(code)
    }()

    /// How this program is signed, read from its own signature once.
    static let signer: Signer = Signer.from(team: own?.team, certificate: own?.certificate)

    /// This program's Team ID, if it has a proper one (team mode only).
    static var team: String? {
        if case .team(let t) = signer { return t }
        return nil
    }

    /// Whether this program can check others at all (team or own-certificate mode).
    static var strict: Bool { signer != .none }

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

    /// Which of the `allowed` identifiers (signed the way this program is) is at the other end, or nil.
    /// `approved` are extra requirements, as text (third-party code the user allowed); a match returns its identifier.
    static func peer(of fd: Int32, among allowed: [String], approved: [String] = []) -> Identity? {
        guard sameUser(fd), strict, let code = peerCode(fd) else { return nil }
        for id in allowed {
            if let text = signer.requirement(id), satisfies(code, text) { return Identity(identifier: id, team: team) }
        }
        for text in approved where satisfies(code, text) {
            return describe(code)
        }
        return nil
    }

    /// Whether the peer's running code satisfies `requirement` (text). Unlike `peer(of:among:)` this doesn't depend on
    /// this program's own signature: a third-party or ad hoc plugin uses it to check the host against the
    /// requirement pinned in the SDK.
    static func peer(of fd: Int32, satisfies requirement: String) -> Bool {
        guard sameUser(fd), let code = peerCode(fd) else { return false }
        return satisfies(code, requirement)
    }

    /// The requirement a first-party program (`id`, signed the way this program is) satisfies, or nil for an ad hoc
    /// build.
    static func firstParty(_ id: String) -> String? { signer.requirement(id) }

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
    /// `allowed` and signed the way this program is (its team, or its certificate). That is a Goob app whose file was replaced while it ran (an
    /// update in place, a rebuild): macOS checks the running process against the new file and it no longer matches.
    /// The connection is still refused; this only lets the user be told to restart it (media source contract,
    /// "After an update, restart").
    static func updatedWhileRunning(_ fd: Int32, among allowed: [String]) -> String? {
        guard strict, let code = peerCode(fd) else { return nil }
        var st: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &st) == errSecSuccess, let st else { return nil }
        var dict: CFDictionary?
        guard SecCodeCopySigningInformation(st, SecCSFlags(rawValue: kSecCSSigningInformation), &dict) == errSecSuccess,
              let d = dict as? [String: Any], let id = d[kSecCodeInfoIdentifier as String] as? String,
              allowed.contains(id),
              signer.same(team: d[kSecCodeInfoTeamIdentifier as String] as? String, certificate: leafHash(d)) else { return nil }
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

    /// Whether static code is signed through Apple's chain (an Apple-issued certificate), so its certificate's name
    /// and Team ID were checked by someone other than its signer.
    private static func appleIssued(_ st: SecStaticCode) -> Bool {
        var req: SecRequirement?
        guard SecRequirementCreateWithString("anchor apple generic" as CFString, [], &req) == errSecSuccess, let req else { return false }
        return SecStaticCodeCheckValidity(st, [], req) == errSecSuccess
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
        let cert = leafHash(d)
        return Description(identifier: d[kSecCodeInfoIdentifier as String] as? String,
                           team: d[kSecCodeInfoTeamIdentifier as String] as? String,
                           developer: developer, requirement: reqText,
                           certificate: cert, appleIssued: cert != nil && appleIssued(st))
    }
}

/// The Goob runtime folder of the media source contract, on macOS: the App Group container of the Goob apps'
/// team, `~/Library/Group Containers/<TeamID>.dev.goob/run/`. Only reachable through
/// `containerURL(forSecurityApplicationGroupIdentifier:)`, which creates the container: creating the path with
/// mkdir is refused (EPERM). Every team-signed program that uses it carries the application-groups entitlement.
/// Programs signed with a certificate without a Team ID have no App Group; they all use
/// `~/Library/Application Support/Goob/run/`, each level made 0700 and checked (a folder, not a link, ours).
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
        let run: URL
        switch Trust.signer {
        case .none:
            return (nil, "This copy isn't signed by a developer, so it can't check other Goob apps and won't connect to them")
        case .team(let team):
            guard let base = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "\(team).dev.goob") else {
                return (nil, "The Goob runtime folder isn't available (this copy lacks the App Group entitlement)")
            }
            run = base.appendingPathComponent("run", isDirectory: true)
        case .certificate:
            let home = NSHomeDirectory()
            guard home.hasPrefix("/") else { return (nil, "The Goob runtime folder couldn't be made") }
            let goob = URL(fileURLWithPath: home).appendingPathComponent("Library/Application Support/Goob", isDirectory: true)
            var st = stat()
            if lstat(goob.path, &st) != 0 { mkdir(goob.path, 0o700) }
            guard lstat(goob.path, &st) == 0, st.st_mode & S_IFMT == S_IFDIR, st.st_uid == getuid() else {
                return (nil, "The Goob runtime folder isn't usable (a link, another owner, or open to others): \(goob.path)")
            }
            run = goob.appendingPathComponent("run", isDirectory: true)
        }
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
