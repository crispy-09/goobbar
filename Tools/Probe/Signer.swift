// GoobProbe signer: the trust mode tests (Shared/Trust.swift), PASS/FAIL per line, exit 1 on a failure. Pure: which
// mode a signature gives and the requirement each mode holds a peer to; then this program's own mode and the
// runtime folder it would use (for checking a build: run it signed as the build is).
import Foundation

func runSignerTests() -> Never {
    var fails = 0
    func check(_ ok: Bool, _ what: String) { print((ok ? "PASS " : "FAIL ") + what); if !ok { fails += 1 } }
    let h = "0123456789abcdef0123456789abcdef01234567"

    check(Trust.Signer.from(team: "ABCDE12345", certificate: h) == .team("ABCDE12345"), "a Team ID gives team mode, certificate or not")
    check(Trust.Signer.from(team: nil, certificate: h) == .certificate(h), "a certificate without a Team ID gives own-certificate mode")
    check(Trust.Signer.from(team: "", certificate: h) == .certificate(h), "an empty Team ID counts as none")
    check(Trust.Signer.from(team: nil, certificate: nil) == .none, "no certificate (ad hoc) trusts nobody")
    check(Trust.Signer.from(team: "abcde12345", certificate: h) == .none, "a malformed Team ID trusts nobody rather than falling back")
    check(Trust.Signer.from(team: nil, certificate: "XYZ") == .none, "a malformed hash trusts nobody")

    check(Trust.Signer.team("ABCDE12345").requirement("dev.goob.bar.media")
          == "anchor apple generic and identifier \"dev.goob.bar.media\" and certificate leaf[subject.OU] = \"ABCDE12345\"",
          "team requirement, word for word")
    check(Trust.Signer.certificate(h).requirement("dev.goob.bar.media")
          == "identifier \"dev.goob.bar.media\" and certificate leaf = H\"\(h)\"", "own-certificate requirement, word for word")
    check(Trust.Signer.none.requirement("dev.goob.bar.media") == nil, "ad hoc: no requirement at all")
    for bad in ["", "dev.goob.bar\" or anchor apple", "dev goob", "dev.goob.bar\n"] {
        check(Trust.Signer.certificate(h).requirement(bad) == nil && Trust.Signer.team("ABCDE12345").requirement(bad) == nil,
              "no requirement for the identifier \(bad.debugDescription)")
    }
    check(Trust.Signer.certificate(h.uppercased()).requirement("dev.goob.bar") == nil, "an upper-case hash isn't written into a requirement")
    check(Trust.Signer.team("ABCDE\" or anchor apple").requirement("dev.goob.bar") == nil, "a team with a quote isn't either")

    check(Trust.Signer.team("ABCDE12345").same(team: "ABCDE12345", certificate: nil), "team: same team")
    check(!Trust.Signer.team("ABCDE12345").same(team: nil, certificate: h), "team: a certificate-signed file isn't ours")
    check(Trust.Signer.certificate(h).same(team: nil, certificate: h), "certificate: same certificate")
    check(!Trust.Signer.certificate(h).same(team: nil, certificate: String(h.reversed())), "certificate: another certificate isn't ours")
    check(!Trust.Signer.certificate(h).same(team: "ABCDE12345", certificate: h), "certificate: a team-signed file isn't ours")
    check(!Trust.Signer.none.same(team: nil, certificate: nil), "ad hoc: nothing is ours")

    check(Trust.signerText(team: "ABCDE12345", developer: "Apple Development: A", certificate: h, appleIssued: true) == "Apple Development: A (ABCDE12345)",
          "an Apple-issued certificate is named by its developer and team")
    let other = Trust.signerText(team: nil, developer: "GoobTeam", certificate: h, appleIssued: false)
    check(other.hasPrefix("Self-signed “GoobTeam” (01234567)") && other.contains("not this GoobBar"),
          "a self-signed certificate that isn't this program's: \(other)")
    check(Trust.signerText(team: "ABCDE12345", developer: "Apple Development: A", certificate: h, appleIssued: false).hasPrefix("Self-signed"),
          "a name and team not issued through Apple are shown as self-signed")
    check(Trust.signerText(team: nil, developer: nil, certificate: nil, appleIssued: false) == "Not signed by a developer", "ad hoc")

    print("own signature: identifier \(Trust.own?.identifier ?? "?"), trust mode \(Trust.signer.mode)")
    if case .certificate(let mine) = Trust.signer {
        check(Trust.signerText(team: nil, developer: "x", certificate: mine, appleIssued: false) == "Signed with this GoobBar's own certificate",
              "this program's own certificate is named as such")
    }
    let f = GoobRuntime.folderOrProblem()
    print("runtime folder: \(f.url?.path ?? "none: " + (f.problem ?? "?"))")
    exit(fails == 0 ? 0 : 1)
}
