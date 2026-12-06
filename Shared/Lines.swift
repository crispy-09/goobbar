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
        guard bound == 0, Darwin.listen(s, 16) == 0 else { close(s); return nil }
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

    init(fd: Int32, maxQueued: Int = 256) {
        self.fd = fd
        self.maxQueued = maxQueued
        out = DispatchQueue(label: "goob.lines.out.\(fd)")
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }

    var isClosed: Bool { lock.lock(); defer { lock.unlock() }; return closed }

    func send(_ obj: JSON) {
        guard JSONSerialization.isValidJSONObject(obj),
              var line = try? JSONSerialization.data(withJSONObject: obj, options: [.withoutEscapingSlashes]) else { return }
        line.append(0x0A)
        lock.lock()
        if closed || closing { lock.unlock(); return }
        queued += 1
        let over = queued > maxQueued
        lock.unlock()
        if over { hangUp(now: true); return }        // it isn't reading: writes may be blocked, so don't wait
        out.async { [self] in
            defer { lock.lock(); queued -= 1; lock.unlock() }
            var sent = 0
            while sent < line.count {
                if isClosed { return }
                let n = line.withUnsafeBytes { write(fd, $0.baseAddress! + sent, line.count - sent) }
                if n < 0 && errno == EINTR { continue }
                if n <= 0 { hangUp(); return }
                sent += n
            }
        }
    }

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

    /// Reads until the other end goes away or breaks the framing. Messages and the end are delivered on `queue`.
    func start(on queue: DispatchQueue = .main, _ message: @escaping (JSON) -> Void, ended: @escaping () -> Void) {
        lock.lock(); started = true; lock.unlock()
        Thread.detachNewThread { [self] in
            var pending = Data()
            var buf = [UInt8](repeating: 0, count: 64 * 1024)
            // token buckets (messages, bytes), refilled from the monotonic clock
            let lim = rateLimit
            var tokens = lim?.burst ?? 0, byteTokens = lim?.byteBurst ?? 0
            var last = DispatchTime.now().uptimeNanoseconds
            var overSince: UInt64?, lastDrop: UInt64 = 0, lastReport: UInt64 = 0
            var dropped = 0
            reading: while true {
                let n = read(fd, &buf, buf.count)
                if n < 0 && errno == EINTR { continue }
                if n <= 0 { break }
                pending.append(buf, count: n)
                // split every complete line out of what has arrived, then drop them from `pending` in one go
                var cut = pending.startIndex
                while let nl = pending[cut...].firstIndex(of: 0x0A) {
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
                    guard let o = try? JSONSerialization.jsonObject(with: pending.subdata(in: range)) as? JSON, o["type"] is String else { break reading }
                    queue.async { message(o) }
                }
                if cut > pending.startIndex { pending.removeSubrange(pending.startIndex..<cut) }
                if pending.count > LineConnection.maxLine { break }          // no newline within 1 MiB
            }
            lock.lock(); closed = true; lock.unlock()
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
