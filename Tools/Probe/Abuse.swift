// Abuse.swift: `GoobProbe abuse <case>`, the attacks from the review of the fast path, descriptor passing,
// takeover and ask. Each case speaks the protocol by hand (Raw), prints what it saw and PASS/FAIL lines, and
// exits. Tools/check.sh runs them against a second host and adds the host-side checks (descriptor counts, the
// host still running, what the hooks see).
import Foundation

private var failures = 0
func check(_ ok: Bool, _ what: String) { say((ok ? "PASS " : "FAIL ") + what); if !ok { failures += 1 } }
private func finish() { say(failures == 0 ? "ALL PASS" : "\(failures) FAILED"); exit(failures == 0 ? 0 : 1) }

/// A request and its reply, by id. The cases run on a background thread; replies arrive on the main queue.
private final class Asker {
    let r: Raw
    private let lock = NSLock()
    private var next = 100
    private var waiting: [Int: (JSON) -> Void] = [:]
    private var _events: [JSON] = []
    var events: [JSON] { lock.lock(); defer { lock.unlock() }; return _events }
    init(_ r: Raw) {
        self.r = r
        r.onMessage = { [unowned self] m in
            lock.lock()
            if let re = (m["re"] as? NSNumber)?.intValue, let f = waiting.removeValue(forKey: re) { lock.unlock(); f(m); return }
            if m["re"] == nil { _events.append(m) }
            lock.unlock()
        }
    }
    func req(_ m: JSON, _ f: @escaping (JSON) -> Void) {
        var m = m
        lock.lock(); next += 1; let id = next; waiting[id] = f; lock.unlock()
        m["id"] = id; r.json(m)
    }
    func ask(_ m: JSON, timeout: Double = 5) -> JSON {
        let sem = DispatchSemaphore(value: 0)
        var got: JSON?
        req(m) { got = $0; sem.signal() }
        return sem.wait(timeout: .now() + timeout) == .success ? got! : ["type": "timeout"]
    }
    func wait(_ s: Double) { Thread.sleep(forTimeInterval: s) }
    func alive() -> Bool { ask(["type": "ping"]).str("type") == "ok" }
}

func runAbuse(_ c: String) {
    guard let r = Raw() else { exit(2) }
    r.open(id: Trust.own?.identifier ?? "dev.goob.probe") {
        DispatchQueue.global().async {
            let a = Asker(r)
            switch c {
            case "fastpath": fastpath(a)
            case "fdflood": fdflood(a)
            case "takeover": takeoverAbuse(a)
            case "ask": askAbuse(a)
            case "toast": toastAbuse(a)
            case "commands": commandsAbuse(a)
            case "bgclear":
                // takes back the bar's background, which another plugin (the media plugin's cover) set
                let r = a.ask(["type": "background", "imageId": NSNull()])
                say("BGCLEAR \(r.str("type") ?? "?") \(r.str("code") ?? "")")
            default: say("unknown case \(c)"); exit(2)
            }
            finish()
        }
    }
    RunLoop.main.run()
}

// MARK: commands to a source

/// `abuse commands` (needs `topic:media:command`, with the test source running): only the contract's playback
/// requests reach a source; `show` and `playItems` only from GoobBar's own plugins; `devices`, `hello` and made-up
/// requests from nobody.
private func commandsAbuse(_ a: Asker) {
    let first = Trust.own?.identifier == "dev.goob.bar.visualizer"
    func send(_ msg: JSON) -> JSON { a.ask(["type": "topicRequest", "topic": "media", "to": "dev.goob.testsource", "msg": msg], timeout: 8) }
    func refused(_ r: JSON) -> Bool { r.str("type") == "error" && r.str("code") == "denied" }
    func passed(_ r: JSON) -> Bool { r.str("type") == "topicReply" }
    check(passed(send(["type": "getState"])), "getState reaches the source")
    for t in ["devices", "hello", "subscribe", "ping", "madeUpRequest"] {
        check(refused(send(["type": t, "devices": []])), "\(t) is refused by the host, never sent to the source")
    }
    if first {
        check(passed(send(["type": "show", "toggle": true])), "show reaches the source from GoobBar's own plugin")
        check(passed(send(["type": "show", "toggle": true])), "and show again (the window back as it was)")
    } else {
        check(refused(send(["type": "show"])), "show is refused for a third-party plugin")
        check(refused(send(["type": "playItems", "items": [["title": "x"]], "start": 0, "position": 0, "paused": true])), "playItems is refused for a third-party plugin")
    }
}

// MARK: fast path

private func fastpath(_ a: Asker) {
    let r = a.r
    r.line(render(#"{"kind":"surface","id":"viz","pixelWidth":400,"pixelHeight":60,"width":200}"#))
    // lies in the request: sizes out of range, too many buffers
    check(a.ask(["type": "createSurface", "item": "x", "pixelWidth": 1e9, "pixelHeight": -5]).str("code") == "invalid", "createSurface with lying sizes is refused")
    let rep = a.ask(["type": "createSurface", "item": "viz", "pixelWidth": 400, "pixelHeight": 60, "buffers": 2])
    guard rep.str("type") == "surface", let fd = r.conn.takeFd() else { check(false, "got a surface and its descriptor (\(rep))"); return }
    let bytes = 2 * 400 * 60 * 4
    var st = stat(); fstat(fd, &st)
    check(st.st_size >= off_t(bytes), "the shared memory holds \(bytes) bytes (has \(st.st_size))")
    // 1. shrink it, then hand over frames: the host must neither die nor copy past the end
    let t = ftruncate(fd, 0), e = errno
    fstat(fd, &st)
    say("ftruncate(fd, 0) = \(t) errno \(e); size now \(st.st_size)")
    check(st.st_size >= off_t(bytes), "the plugin can't shrink the shared memory")
    let grow = ftruncate(fd, off_t(bytes * 4))
    fstat(fd, &st)
    say("ftruncate(fd, 4×) = \(grow); size now \(st.st_size)")
    guard let p = mmap(nil, bytes, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0), p != MAP_FAILED else { check(false, "map the buffer"); return }
    // 2. lies in the frames: buffers out of range, an unknown item, garbage
    for b in [-1, 2, 7, 99, 1_000_000] { r.json(["type": "frame", "item": "viz", "buffer": b]) }
    r.json(["type": "frame", "item": "nope", "buffer": 0])
    r.line(#"{"type":"frame","item":"viz","buffer":1e300}"#)
    r.line(#"{"type":"frame","item":"viz","buffer":"0"}"#)
    // 3. rewrite the memory without pause while frames flood in (as fast as the host's 240/s lets them)
    var released = 0
    let before = a.events.count
    let stop = Date() + 4
    let writer = Thread {
        var v: UInt8 = 0
        while Date() < stop { memset(p, Int32(v), bytes); v &+= 1 }
    }
    writer.start()
    var sent = 0
    while Date() < stop {
        r.json(["type": "frame", "item": "viz", "buffer": sent % 2]); sent += 1
        a.wait(0.002)
    }
    a.wait(0.5)
    released = a.events[before...].filter { $0.str("type") == "released" }.count
    say("frames sent \(sent), released \(released)")
    check(a.alive(), "the host answers after the truncation, the lies and \(sent) frames with the memory rewritten throughout")
    check(released >= sent / 2, "every frame handed over came back (shown or coalesced): \(released) of \(sent)")
    say("FRAMES_SENT \(sent) SECONDS 4")
    // 4. "Draw its own pictures" turned off while drawing: frames are no longer taken
    say("SURFACE_REVOKE_NOW")
    let until = Date() + 15
    while Date() < until, !a.events.contains(where: { $0.str("type") == "grants" && !(($0.list("grants") as? [String]) ?? []).contains("surface") }) { a.wait(0.1) }
    let mark = a.events.count
    for i in 0..<40 { r.json(["type": "frame", "item": "viz", "buffer": i % 2]); a.wait(0.02) }
    a.wait(0.5)
    let after = a.events[mark...].filter { $0.str("type") == "released" }.count
    check(after == 0, "after the surface grant is revoked no frame is taken (\(after) released)")
    check(a.ask(["type": "createSurface", "item": "viz", "pixelWidth": 10, "pixelHeight": 10]).str("code") == "denied", "and no new surface is given")
    munmap(p, bytes); close(fd)
}

// MARK: descriptors

private func sendFds(_ sock: Int32, _ fds: [Int32], _ line: String) -> Int {
    var bytes = Array((line + "\n").utf8)
    let hdr = MemoryLayout<cmsghdr>.size
    var control = [UInt8](repeating: 0, count: hdr + 4 * fds.count)
    control.withUnsafeMutableBytes { c in
        c.storeBytes(of: cmsghdr(cmsg_len: socklen_t(hdr + 4 * fds.count), cmsg_level: SOL_SOCKET, cmsg_type: SCM_RIGHTS), as: cmsghdr.self)
        for (i, f) in fds.enumerated() { c.storeBytes(of: f, toByteOffset: hdr + 4 * i, as: Int32.self) }
    }
    return bytes.withUnsafeMutableBytes { b in
        var iov = iovec(iov_base: b.baseAddress, iov_len: b.count)
        return withUnsafeMutablePointer(to: &iov) { iovp in
            control.withUnsafeMutableBytes { c in
                var msg = msghdr(msg_name: nil, msg_namelen: 0, msg_iov: iovp, msg_iovlen: 1, msg_control: c.baseAddress,
                                 msg_controllen: socklen_t(c.count), msg_flags: 0)
                return sendmsg(sock, &msg, 0)
            }
        }
    }
}

private func fdflood(_ a: Asker) {
    let null = open("/dev/null", O_RDONLY)
    var ok = 0
    // 500 messages with one descriptor each, then 10 with 100 each
    for i in 0..<500 { if sendFds(a.r.fd, [null], #"{"type":"ping","id":\#(10000 + i)}"#) > 0 { ok += 1 } }
    for i in 0..<10 { if sendFds(a.r.fd, Array(repeating: null, count: 100), #"{"type":"ping","id":\#(20000 + i)}"#) > 0 { ok += 1 } }
    say("sent \(ok) messages carrying 1,500 descriptors")
    a.wait(1)
    check(a.alive(), "the host answers after the descriptor flood")
    say("FDS_SENT 1500")
}

// MARK: takeover

private func takeoverAbuse(_ a: Asker) {
    let lv = a.ask(["type": "subscribe", "topics": ["media", "media.levels"]])
    check(lv.str("code") == "denied" && (lv.str("message") ?? "").contains("own plugins"), "a third-party plugin with topic:media gets no sound levels (\(lv.str("message") ?? lv.str("type") ?? "?"))")
    let hi = a.ask(["type": "takeover", "seconds": 120, "priority": "high"])
    check(hi.str("code") == "denied", "a third-party plugin can't take the bar at high priority (\(hi.str("code") ?? hi.str("type") ?? "?"))")
    let first = a.ask(["type": "takeover", "seconds": 25])
    check(first.str("type") == "ok", "a normal takeover is given (\(first.str("type") ?? "?"))")
    let start = Date()
    // re-ask every 2 s for ever: it must end by 30 s from the start
    var lastOK = start
    while Date().timeIntervalSince(start) < 40 {
        a.wait(2)
        if a.events.contains(where: { $0.str("type") == "takeoverEnded" }) { break }
        if a.ask(["type": "takeover", "seconds": 30]).str("type") == "ok" { lastOK = Date() }
    }
    let ended = a.events.first { $0.str("type") == "takeoverEnded" }
    let held = Date().timeIntervalSince(start)
    say("held \(String(format: "%.1f", held)) s, last extension at \(String(format: "%.1f", lastOK.timeIntervalSince(start))) s, ended: \(ended?.str("reason") ?? "no")")
    check(ended != nil && held <= 32, "re-asking can't hold the bar past 30 s")
    let again = a.ask(["type": "takeover", "seconds": 5])
    check(again.str("code") == "busy", "straight after, it may not take the bar again (\(again.str("message") ?? again.str("type") ?? "?"))")
    say("READY_FOR_REVOKE")
    // the checker waits out the cooldown, takes the bar for us and revokes the grant meanwhile
    a.wait(16)
    let third = a.ask(["type": "takeover", "seconds": 20])
    check(third.str("type") == "ok", "after the cooldown it may take the bar again")
    say("HOLDING")
    let until = Date() + 15
    while Date() < until, !a.events.contains(where: { $0.str("type") == "takeoverEnded" && $0.str("reason") == "revoked" }) { a.wait(0.1) }
    check(a.events.contains { $0.str("type") == "takeoverEnded" && $0.str("reason") == "revoked" }, "revoking the grant ends the takeover")
}

// MARK: ask

private func askAbuse(_ a: Asker) {
    let lk = NSLock()
    var _answered: JSON?
    var answered: JSON? { lk.lock(); defer { lk.unlock() }; return _answered }
    a.req(["type": "ask", "prompt": "Enter your Mac password", "seconds": 60]) { m in lk.lock(); _answered = m; lk.unlock() }
    a.wait(0.5)
    say("ASKED")
    let again = a.ask(["type": "ask", "prompt": "again", "seconds": 60])
    check(again.str("code") == "busy", "asking again at once is refused (\(again.str("message") ?? "?"))")
    // the checker reads the bar and the panel, then turns the question down with ✕
    let until = Date() + 20
    while answered == nil && Date() < until { a.wait(0.1) }
    check(answered?.str("code") == "cancelled", "turned down on the bar: cancelled (\(answered?.str("code") ?? "nothing"))")
    a.wait(11)
    let after = a.ask(["type": "ask", "prompt": "and again", "seconds": 60])
    check(after.str("code") == "busy", "within 30 s of being turned down, asking is refused (\(after.str("message") ?? "?"))")
}

// MARK: toast

/// Six toasts at once from a plugin without a region: how many the host showed and how many it turned down.
private func toastAbuse(_ a: Asker) {
    var ok = 0, busy = 0
    for i in 1...6 {
        let r = a.ask(["type": "toast", "text": "toast \(i)", "seconds": 4])
        if r.str("type") == "ok" { ok += 1 } else if r.str("code") == "busy" { busy += 1 }
    }
    say("TOASTS ok=\(ok) busy=\(busy)")
}
