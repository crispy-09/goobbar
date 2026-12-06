// Lines.swift: JSON objects, one per line, over a Unix stream socket. Shared by the host, the plugins and the
// test source (compiled into each). Framing and limits are the media source contract's: UTF-8, `\n`-terminated,
// at most 1 MiB a line; a line that isn't a JSON object with a `type` closes the connection.
import Foundation

typealias JSON = [String: Any]

enum UnixSocket {
    static func address(_ path: String) -> sockaddr_un? {
        var a = sockaddr_un()
        a.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: a.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &a.sun_path) { p in for (i, b) in bytes.enumerated() { p[i] = b } }
        a.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        return a
    }

    /// A listening socket at `path` (whatever was there is removed first: callers make sure it is theirs).
    static func listen(_ path: String) -> Int32? {
        guard var addr = address(path) else { return nil }
        unlink(path)
        let s = socket(AF_UNIX, SOCK_STREAM, 0)
        guard s >= 0 else { return nil }
        let old = umask(0o177)                    // the socket is created 0600
        let bound = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        umask(old)
        guard bound == 0, Darwin.listen(s, 128) == 0 else { close(s); return nil }
        chmod(path, 0o600)
        return s
    }

    static func connect(_ path: String) -> Int32? {
        guard var addr = address(path) else { return nil }
        let s = socket(AF_UNIX, SOCK_STREAM, 0)
        guard s >= 0 else { return nil }
        let ok = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(s, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        guard ok == 0 else { close(s); return nil }
        return s
    }

    /// Accepts connections on a background thread until the socket is closed.
    static func acceptLoop(_ listener: Int32, _ accepted: @escaping (Int32) -> Void) {
        Thread.detachNewThread {
            while true {
                let c = accept(listener, nil, nil)
                if c < 0 {
                    if errno == EINTR || errno == ECONNABORTED || errno == EMFILE { usleep(50_000); continue }
                    break
                }
                accepted(c)
            }
        }
    }
}

final class LineConnection {
    static let maxLine = 1 << 20

    let fd: Int32
    /// Messages queued for sending beyond this: the other side isn't reading, and is disconnected.
    let maxQueued: Int
    private let out: DispatchQueue
    private let lock = NSLock()
    private var queued = 0
    private var closed = false               // no more writing: the reader ended, or the socket was shut down
    private var closing = false              // hung up: what is already queued is still sent, nothing new
    private var started = false
    /// Lines waiting under a key (`sendLatest`): a newer one replaces one not yet written.
    private var latest: [String: Data] = [:]
    /// Set when the connection was ended because the other side didn't read what was sent to it (more than
    /// `maxQueued` messages waiting): not its own fault when the sender was the one producing too much.
    private var overflowedFlag = false
    var overflowed: Bool { lock.lock(); defer { lock.unlock() }; return overflowedFlag }

    init(fd: Int32, maxQueued: Int = 256) {
        self.fd = fd
        self.maxQueued = maxQueued
        out = DispatchQueue(label: "goob.lines.out.\(fd)")
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }

    var isClosed: Bool { lock.lock(); defer { lock.unlock() }; return closed }

    /// Sends `obj`. With `passing`, that file descriptor is attached to the line's first byte (`SCM_RIGHTS`, the
    /// fast path's shared memory) and closed here once sent; the receiver must read with `receivesFds` set.
    func send(_ obj: JSON, passing fd: Int32? = nil) {
        guard JSONSerialization.isValidJSONObject(obj),
              var line = try? JSONSerialization.data(withJSONObject: obj, options: [.withoutEscapingSlashes]) else { if let fd { close(fd) }; return }
        line.append(0x0A)
        lock.lock()
        if closed || closing { lock.unlock(); if let fd { close(fd) }; return }
        queued += 1
        let over = queued > maxQueued
        lock.unlock()
        if over { if let fd { close(fd) }; lock.lock(); overflowedFlag = true; lock.unlock(); hangUp(now: true); return }   // it isn't reading: don't wait
        out.async { [self] in
            defer { lock.lock(); queued -= 1; lock.unlock() }
            write(line, passing: fd)
        }
    }

    /// Sends `obj`, unless a message under the same `key` is still waiting to be written: then that one is replaced
    /// by this. For values where only the latest matters (a player's state), so a reader that falls behind gets
    /// the newest value instead of a growing backlog.
    func sendLatest(_ key: String, _ obj: JSON) {
        guard JSONSerialization.isValidJSONObject(obj),
              var line = try? JSONSerialization.data(withJSONObject: obj, options: [.withoutEscapingSlashes]) else { return }
        line.append(0x0A)
        lock.lock()
        if closed || closing { lock.unlock(); return }
        if latest[key] != nil { latest[key] = line; lock.unlock(); return }
        latest[key] = line
        queued += 1
        lock.unlock()
        out.async { [self] in
            lock.lock(); let l = latest.removeValue(forKey: key); queued -= 1; lock.unlock()
            if let l { write(l) }
        }
    }

    /// On `out` only.
    private func write(_ line: Data, passing pass: Int32? = nil) {
        var sent = 0
        var pass = pass
        defer { if let p = pass { close(p) } }
        while sent < line.count {
            if isClosed { return }
            let n: Int
            if let p = pass {
                n = line.withUnsafeBytes { Self.sendWithFd(fd, $0.baseAddress! + sent, line.count - sent, p) }
                if n > 0 { close(p); pass = nil }
            } else {
                n = line.withUnsafeBytes { Darwin.write(fd, $0.baseAddress! + sent, line.count - sent) }
            }
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { hangUp(); return }
            sent += n
        }
    }

    /// `sendmsg` with one descriptor in an `SCM_RIGHTS` control message (cmsghdr is 12 bytes on Darwin, the
    /// descriptor follows it at 4-byte alignment).
    static func sendWithFd(_ sock: Int32, _ bytes: UnsafeRawPointer, _ count: Int, _ pass: Int32) -> Int {
        var iov = iovec(iov_base: UnsafeMutableRawPointer(mutating: bytes), iov_len: count)
        let hdr = MemoryLayout<cmsghdr>.size
        var control = [UInt8](repeating: 0, count: hdr + MemoryLayout<Int32>.size)
        control.withUnsafeMutableBytes { c in
            c.storeBytes(of: cmsghdr(cmsg_len: socklen_t(hdr + 4), cmsg_level: SOL_SOCKET, cmsg_type: SCM_RIGHTS), as: cmsghdr.self)
            c.storeBytes(of: pass, toByteOffset: hdr, as: Int32.self)
        }
        return withUnsafeMutablePointer(to: &iov) { iovp in
            control.withUnsafeMutableBytes { c in
                var msg = msghdr(msg_name: nil, msg_namelen: 0, msg_iov: iovp, msg_iovlen: 1,
                                 msg_control: c.baseAddress, msg_controllen: socklen_t(c.count), msg_flags: 0)
                return sendmsg(sock, &msg, 0)
            }
        }
    }

    /// Set before `start`: keep descriptors passed with `SCM_RIGHTS` for `takeFd()`, in the order they came (they
    /// arrive with the bytes of the line they belong to, so before that line is delivered). At most `maxFds` wait;
    /// any beyond that are closed. Without it every passed descriptor is closed at once: a socket is always read
    /// with `recvmsg`, because on Darwin a descriptor sent with `SCM_RIGHTS` lands in the receiver's table even
    /// when the receiver reads with plain `read()`, so a peer could otherwise fill the host's descriptor table.
    var receivesFds = false
    static let maxFds = 4
    private var fdQueue: [Int32] = []
    /// Descriptors received and closed because nobody expected them (for the debug dump and the checks).
    private(set) var fdsRefused = 0
    func takeFd() -> Int32? { lock.lock(); defer { lock.unlock() }; return fdQueue.isEmpty ? nil : fdQueue.removeFirst() }

    private func readSome(_ buf: inout [UInt8]) -> Int {
        let hdr = MemoryLayout<cmsghdr>.size
        // room for far more descriptors than one message can usefully carry; a truncated control message
        // (MSG_CTRUNC) means descriptors may have been installed that we can't see, so the peer is dropped
        var control = [UInt8](repeating: 0, count: 8192)
        return buf.withUnsafeMutableBytes { b -> Int in
            var iov = iovec(iov_base: b.baseAddress, iov_len: b.count)
            return withUnsafeMutablePointer(to: &iov) { iovp in
                control.withUnsafeMutableBytes { c -> Int in
                    var msg = msghdr(msg_name: nil, msg_namelen: 0, msg_iov: iovp, msg_iovlen: 1,
                                     msg_control: c.baseAddress, msg_controllen: socklen_t(c.count), msg_flags: 0)
                    let n = recvmsg(fd, &msg, 0)
                    var off = 0
                    let total = n >= 0 ? Int(msg.msg_controllen) : 0
                    while off + hdr <= total {
                        let h = c.load(fromByteOffset: off, as: cmsghdr.self)
                        let len = Int(h.cmsg_len)
                        guard len >= hdr, off + len <= total else { break }
                        if h.cmsg_level == SOL_SOCKET && h.cmsg_type == SCM_RIGHTS {
                            var p = off + hdr
                            while p + 4 <= off + len {
                                let got = c.load(fromByteOffset: p, as: Int32.self)
                                lock.lock()
                                if receivesFds && fdQueue.count < Self.maxFds { fdQueue.append(got) }
                                else { Darwin.close(got); fdsRefused += 1 }
                                lock.unlock()
                                p += 4
                            }
                        }
                        off += (len + 3) & ~3
                    }
                    if n > 0 && msg.msg_flags & MSG_CTRUNC != 0 { return -1 }
                    return n
                }
            }
        }
    }

    /// Closes descriptors still waiting (the connection is over).
    private func closeWaitingFds() { lock.lock(); for f in fdQueue { Darwin.close(f) }; fdQueue = []; lock.unlock() }

    /// A limit on what the other side may send: `perSecond` messages (and `bytesPerSecond`) sustained, `burst` at
    /// once. Lines over the limit are dropped unread, on the reading thread, so they cost the receiver almost
    /// nothing. A sender that keeps going over the limit (drops with no drop-free second between them) for
    /// `disconnectAfter` seconds is disconnected.
    struct RateLimit {
        var perSecond: Double, burst: Double, bytesPerSecond: Double, byteBurst: Double, disconnectAfter: Double
    }
    /// Set before `start`. Called on the reading thread with the number of lines dropped so far, once per second
    /// while dropping and once when the sender is disconnected for it.
    var rateLimit: RateLimit?
    var onDropped: ((_ dropped: Int, _ disconnected: Bool) -> Void)?
    /// Set before `start`: run on the reading thread on each message before it is delivered (cleaning, say).
    var transform: ((JSON) -> JSON)?
    /// Set before `start`: messages for which this gives a key are coalesced on the reading thread: only the
    /// latest under each key is kept, delivered at most once per `interval` seconds, and only that one goes
    /// through `transform` (off the main thread, so a flood costs a parse each and little else). Other messages wait their
    /// turn: at most `backlog` of them are on their way to `queue` at once, after which the reading thread waits
    /// (and so stops reading, which holds the sender back).
    var coalesce: ((JSON) -> (key: String, interval: Double)?)?
    var backlog = 64
    /// Lines at least this long are first looked at with `peek` (a byte scan of the top level) rather than parsed,
    /// so that a coalesced one that is replaced before its turn is never parsed at all.
    static let peekFrom = 64 * 1024

    /// The top level of a JSON object line, by scanning its bytes: the `type` (when it is a plain string) and
    /// whether there is a key `re`. Nil when the line isn't an object or can't be read this simply (escapes in the
    /// type, say); the caller then parses it in full.
    static func peek(_ d: Data) -> (type: String, hasRe: Bool)? {
        d.withUnsafeBytes { (b: UnsafeRawBufferPointer) -> (String, Bool)? in
            let n = b.count
            var i = 0
            func ws() { while i < n, b[i] == 0x20 || b[i] == 0x0A || b[i] == 0x0D || b[i] == 0x09 { i += 1 } }
            // a string starting at b[i] == '"': returns its raw bytes' range (escapes left as they are) and whether it had any
            func str() -> (Range<Int>, Bool)? {
                guard i < n, b[i] == 0x22 else { return nil }
                i += 1; let start = i; var esc = false
                while i < n {
                    if b[i] == 0x5C { esc = true; i += 2; continue }
                    if b[i] == 0x22 { let r = start..<i; i += 1; return (r, esc) }
                    i += 1
                }
                return nil
            }
            func skipValue() -> Bool {
                ws(); guard i < n else { return false }
                if b[i] == 0x22 { return str() != nil }
                if b[i] == 0x7B || b[i] == 0x5B {
                    var depth = 0
                    while i < n {
                        let c = b[i]
                        if c == 0x22 { guard str() != nil else { return false }; continue }
                        if c == 0x7B || c == 0x5B { depth += 1 } else if c == 0x7D || c == 0x5D { depth -= 1; if depth == 0 { i += 1; return true } }
                        i += 1
                    }
                    return false
                }
                while i < n, b[i] != 0x2C, b[i] != 0x7D { i += 1 }      // number, true, false, null
                return true
            }
            func equals(_ r: Range<Int>, _ s: StaticString) -> Bool {
                r.count == s.utf8CodeUnitCount && (0..<r.count).allSatisfy { b[r.lowerBound + $0] == s.utf8Start[$0] }
            }
            ws(); guard i < n, b[i] == 0x7B else { return nil }
            i += 1
            var type: String?, hasRe = false
            while true {
                ws(); guard i < n else { return nil }
                if b[i] == 0x7D { break }
                guard let (k, kEsc) = str() else { return nil }
                if kEsc { return nil }                                   // a key written with escapes: parse in full
                ws(); guard i < n, b[i] == 0x3A else { return nil }; i += 1; ws()
                if equals(k, "type") {
                    guard let (v, vEsc) = str(), !vEsc else { return nil }
                    type = String(decoding: UnsafeRawBufferPointer(rebasing: b[v]), as: UTF8.self)
                } else {
                    if equals(k, "re") { hasRe = true }
                    guard skipValue() else { return nil }
                }
                ws(); guard i < n else { return nil }
                if b[i] == 0x2C { i += 1; continue }
                if b[i] == 0x7D { break }
                return nil
            }
            return type.map { ($0, hasRe) }
        }
    }

    /// Reads until the other end goes away or breaks the framing. Messages and the end are delivered on `queue`.
    func start(on queue: DispatchQueue = .main, _ message: @escaping (JSON) -> Void, ended: @escaping () -> Void) {
        lock.lock(); started = true; lock.unlock()
        Thread.detachNewThread { [self] in
            var pending = Data()
            var scanned = 0                                   // bytes at the start of `pending` known to hold no newline
            var buf = [UInt8](repeating: 0, count: 64 * 1024)
            // token buckets (messages, bytes), refilled from the monotonic clock
            let lim = rateLimit
            var tokens = lim?.burst ?? 0, byteTokens = lim?.byteBurst ?? 0
            var last = DispatchTime.now().uptimeNanoseconds
            var overSince: UInt64?, lastDrop: UInt64 = 0, lastReport: UInt64 = 0
            var dropped = 0
            let gate = DispatchSemaphore(value: backlog)
            let pendingLock = NSLock()
            var waitingLatest: [String: Any] = [:]          // a parsed message, or a long line's bytes
            var deliveredAt: [String: UInt64] = [:]
            let transform = self.transform, coalesce = self.coalesce
            let latestQueue = DispatchQueue(label: "goob.lines.latest.\(fd)", qos: .utility)
            func deliverLatest(_ key: String) {
                pendingLock.lock()
                let m = waitingLatest.removeValue(forKey: key)
                deliveredAt[key] = DispatchTime.now().uptimeNanoseconds
                pendingLock.unlock()
                var o = m as? JSON
                if o == nil, let d = m as? Data { o = try? JSONSerialization.jsonObject(with: d) as? JSON }
                guard let o, o["type"] is String else { return }      // broken after all: dropped (it was peeked at)
                let t = transform.map { $0(o) } ?? o
                queue.async { message(t) }
            }
            reading: while true {
                let n = readSome(&buf)
                if n < 0 && errno == EINTR { continue }
                if n <= 0 { break }
                pending.append(buf, count: n)
                // split every complete line out of what has arrived, then drop them from `pending` in one go; bytes
                // already searched for a newline aren't searched again (a long line arrives in many reads)
                let base = pending.startIndex
                var cut = base
                while true {
                    let from = max(cut, base + scanned)
                    let found: Int? = pending.withUnsafeBytes { p in
                        let off = from - base
                        guard off < p.count, let r = memchr(p.baseAddress! + off, 0x0A, p.count - off) else { return nil }
                        return base + (UnsafeRawPointer(r) - p.baseAddress!)
                    }
                    guard let nl = found else { scanned = pending.count; break }
                    let range = cut..<nl
                    cut = nl + 1
                    if range.count > LineConnection.maxLine { break reading }
                    if let lim {
                        let now = DispatchTime.now().uptimeNanoseconds
                        let dt = Double(now - last) / 1e9; last = now
                        tokens = min(lim.burst, tokens + dt * lim.perSecond)
                        byteTokens = min(lim.byteBurst, byteTokens + dt * lim.bytesPerSecond)
                        if tokens < 1 || byteTokens < Double(range.count) {
                            dropped += 1
                            // a drop-free second ends a spell of dropping; a spell longer than the limit disconnects
                            if overSince == nil || now - lastDrop > 1_000_000_000 { overSince = now }
                            lastDrop = now
                            if Double(now - overSince!) / 1e9 > lim.disconnectAfter { onDropped?(dropped, true); break reading }
                            if now - lastReport > 1_000_000_000 { lastReport = now; onDropped?(dropped, false) }
                            continue
                        }
                        tokens -= 1; byteTokens -= Double(range.count)
                    }
                    // a long line of a coalesced kind is kept unparsed: only the one whose turn comes is parsed
                    if range.count >= LineConnection.peekFrom, let coalesce, let p = LineConnection.peek(pending.subdata(in: range)),
                       !p.hasRe, let c = coalesce(["type": p.type]) {
                        let raw = pending.subdata(in: range)
                        pendingLock.lock()
                        let scheduled = waitingLatest[c.key] != nil
                        waitingLatest[c.key] = raw
                        let since = Double(DispatchTime.now().uptimeNanoseconds - (deliveredAt[c.key] ?? 0)) / 1e9
                        pendingLock.unlock()
                        if !scheduled { latestQueue.asyncAfter(deadline: .now() + max(0, c.interval - since)) { deliverLatest(c.key) } }
                        continue
                    }
                    // in a pool of its own: this thread has no run loop to drain autoreleased objects, which would
                    // otherwise pile up for as long as the connection lasts
                    let parsed: JSON? = autoreleasepool { try? JSONSerialization.jsonObject(with: pending.subdata(in: range)) as? JSON }
                    guard var o = parsed, o["type"] is String else { break reading }
                    if let c = coalesce?(o) {
                        pendingLock.lock()
                        let scheduled = waitingLatest[c.key] != nil
                        waitingLatest[c.key] = o
                        let since = Double(DispatchTime.now().uptimeNanoseconds - (deliveredAt[c.key] ?? 0)) / 1e9
                        pendingLock.unlock()
                        if !scheduled {
                            let wait = max(0, c.interval - since)
                            latestQueue.asyncAfter(deadline: .now() + wait) { deliverLatest(c.key) }
                        }
                        continue
                    }
                    if let transform { o = transform(o) }
                    gate.wait()
                    queue.async { message(o); gate.signal() }
                }
                if cut > base { pending.removeSubrange(base..<cut); scanned = max(0, scanned - (cut - base)) }
                if pending.count > LineConnection.maxLine { break }          // no newline within 1 MiB
            }
            lock.lock(); closed = true; let left = fdQueue; fdQueue = []; lock.unlock()
            left.forEach { close($0) }                                         // passed but never taken
            closeWaitingFds()
            out.async { close(self.fd) }                                     // after anything already being written
            queue.async(execute: ended)
        }
    }

    /// Ends the connection after what is already queued has been written (`now`: at once); the reading thread
    /// notices and reports the end.
    func hangUp(now: Bool = false) {
        lock.lock()
        let already = closed || (closing && !now)
        closing = true
        lock.unlock()
        if already { return }
        let finish = { [self] in
            lock.lock()
            let was = closed, wasStarted = started
            closed = true
            lock.unlock()
            if was { return }
            shutdown(fd, SHUT_RDWR)
            if !wasStarted { close(fd) }
        }
        if now { finish() } else { out.async(execute: finish) }
    }
}

// Small readers for loosely typed JSON.
extension Dictionary where Key == String, Value == Any {
    func str(_ k: String) -> String? { self[k] as? String }
    /// A number, only when it is finite (the JSON parser turns `-1e400` into -inf).
    func num(_ k: String) -> Double? {
        (self[k] as? NSNumber).flatMap { CFGetTypeID($0) == CFBooleanGetTypeID() ? nil : $0.doubleValue }.flatMap { $0.isFinite ? $0 : nil }
    }
    /// A finite number clamped to `r`.
    func num(_ k: String, in r: ClosedRange<Double>) -> Double? { num(k).map { Swift.min(r.upperBound, Swift.max(r.lowerBound, $0)) } }
    func bool(_ k: String) -> Bool? { (self[k] as? NSNumber).flatMap { CFGetTypeID($0) == CFBooleanGetTypeID() ? $0.boolValue : nil } }
    func obj(_ k: String) -> JSON? { self[k] as? JSON }
    func list(_ k: String) -> [Any]? { self[k] as? [Any] }
    func objs(_ k: String) -> [JSON] { (self[k] as? [Any])?.compactMap { $0 as? JSON } ?? [] }
}

/// Unix time in milliseconds, the contract's clock.
func nowMs() -> Double { (Date().timeIntervalSince1970 * 1000).rounded() }

/// An Int from a number that may be anything (huge, negative, NaN): clamped to `lo...hi` first, so it can't trap.
func clampedInt(_ d: Double?, _ lo: Int, _ hi: Int) -> Int? {
    guard let d, d.isFinite else { return nil }
    return Int(Swift.min(Double(hi), Swift.max(Double(lo), d.rounded(.towardZero))))
}

/// Cuts text to `max` UTF-8 bytes at a character boundary and replaces control characters (the contract's caps).
func capped(_ s: String, _ max: Int) -> String {
    var out = ""
    var bytes = 0
    for ch in s {
        let c: Character = ch.unicodeScalars.allSatisfy({ $0.properties.generalCategory == .control }) ? " " : ch
        let n = String(c).utf8.count
        if bytes + n > max { break }
        out.append(c); bytes += n
    }
    return out
}
