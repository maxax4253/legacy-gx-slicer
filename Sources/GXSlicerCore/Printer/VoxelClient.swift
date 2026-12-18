import Darwin
import Foundation

public enum PrinterError: Error, LocalizedError, Equatable {
    case badAddress(String)
    case unreachable(String)
    case timedOut(String)
    case closed
    case refused(command: String, reply: String)
    case uploadFailed(block: Int)
    case unsafe(String)
    case notReady(String)
    case cancelled
    /// M601 answered "Control failed": another program has the printer.
    case busy
    /// Something answered at the address but turned the connection down: a different device
    /// has that address now (routers hand addresses out again), or the printer is still starting.
    case wrongDevice(String)

    public var errorDescription: String? {
        switch self {
        case .badAddress(let a): "“\(a)” isn't an IP address. It looks like 10.10.100.254 and is shown in the printer's network settings."
        case .unreachable(let why): "Can't reach the printer. \(why)"
        case .timedOut(let what): "The printer stopped answering (\(what))."
        case .closed: "The printer closed the connection."
        case .refused(let c, let r): "The printer refused \(c): \(r.isEmpty ? "no reply" : r)"
        case .uploadFailed(let n): "The upload failed at block \(n + 1)."
        case .unsafe(let why): "Not sent: \(why)"
        case .notReady(let why): why
        case .cancelled: "Cancelled."
        case .wrongDevice(let a): "Something else is at \(a) now, so the printer has probably been given a new address. Legacy GX Slicer is looking for it on the network."
        case .busy: "The printer isn't taking connections right now (it says another program has control). Legacy GX Slicer keeps trying and switches to live status by itself."
        }
    }
}

/// One TCP conversation with the printer, using blocking sockets with timeouts.
/// Used only from VoxelClient's serial queue.
final class VoxelConnection {
    private let fd: Int32
    private var buffer = Data()

    init(host: String, port: UInt16, connectTimeout: TimeInterval = 8, ioTimeout: TimeInterval = 30) throws {
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        guard inet_pton(AF_INET, host, &addr.sin_addr) == 1 else { throw PrinterError.badAddress(host) }

        fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw PrinterError.unreachable(String(cString: strerror(errno))) }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))

        // Connect without blocking so a missing printer fails after `connectTimeout`, not minutes later.
        let flags = fcntl(fd, F_GETFL)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        let r = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if r != 0 && errno == ECONNREFUSED { throw PrinterError.wrongDevice(host) }
        if r != 0 && errno != EINPROGRESS {
            let why = String(cString: strerror(errno))
            throw PrinterError.unreachable("\(host):\(port) (\(why))")
        }
        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        let ready = poll(&pfd, 1, Int32(connectTimeout * 1000))
        var err: Int32 = 0
        var len = socklen_t(MemoryLayout<Int32>.size)
        getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len)
        if ready > 0 && err == ECONNREFUSED { throw PrinterError.wrongDevice(host) }
        if ready <= 0 || err != 0 {
            let why = ready <= 0 ? "no answer from \(host):\(port)" : "\(host):\(port) (\(String(cString: strerror(err))))"
            throw PrinterError.unreachable(why + ". Check the printer is on and on the same Wi-Fi.")
        }
        _ = fcntl(fd, F_SETFL, flags)

        var tv = timeval(tv_sec: Int(ioTimeout), tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    }

    /// Changes how long sends and replies may take from now on.
    func setTimeout(_ seconds: TimeInterval) {
        var tv = timeval(tv_sec: Int(seconds), tv_usec: Int32((seconds - Double(Int(seconds))) * 1_000_000))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    }

    /// Gives control back (M602) and waits for the printer to confirm, with time to spare.
    /// A connection closed before the printer has read M602 can leave the Voxel locked until
    /// it's restarted, so this never hurries, even when the conversation used short timeouts.
    @discardableResult
    func releaseControl() -> Bool {
        setTimeout(VoxelConnection.releaseTimeout)
        do {
            _ = try command("M602")
            return true
        } catch {
            PrinterLog.write("  M602 not confirmed: \(error.localizedDescription)")
            return false
        }
    }
    static let releaseTimeout: TimeInterval = 12

    // Also runs when init throws after `fd` is set, so init never closes it itself
    // (closing twice could close another connection's freshly reused descriptor).
    deinit { if fd >= 0 { Darwin.close(fd) } }

    func send(_ data: Data) throws {
        try data.withUnsafeBytes { raw in
            var sent = 0
            while sent < raw.count {
                let n = Darwin.send(fd, raw.baseAddress! + sent, raw.count - sent, 0)
                if n < 0 {
                    if errno == EINTR { continue }
                    throw errno == EAGAIN ? PrinterError.timedOut("sending") : PrinterError.closed
                }
                sent += n
            }
        }
    }

    /// Reads whatever arrives next (at most 1024 bytes), like Python's recv(1024).
    func receiveSome() throws -> Data {
        if !buffer.isEmpty {
            defer { buffer.removeAll() }
            return buffer
        }
        var bytes = [UInt8](repeating: 0, count: 1024)
        while true {
            let n = recv(fd, &bytes, bytes.count, 0)
            if n > 0 { return Data(bytes[0..<n]) }
            if n == 0 { return Data() }
            if errno == EINTR { continue }
            throw errno == EAGAIN ? PrinterError.timedOut("waiting for a reply") : PrinterError.closed
        }
    }

    /// Sends one command and collects everything the printer sends back until it goes quiet,
    /// for replies (like the file list) that carry more after their "ok".
    func commandCollectingAll(_ text: String, quiet: TimeInterval = 1.5) throws -> Data {
        try send(VoxelProtocol.command(text))
        var reply = Data()
        setTimeout(15)
        while !VoxelProtocol.isComplete(String(decoding: reply, as: UTF8.self)) {
            let part = try receiveSome()
            if part.isEmpty { return reply }
            reply.append(part)
        }
        setTimeout(quiet)
        defer { setTimeout(15) }
        while true {
            guard let part = try? receiveSome(), !part.isEmpty else { break }
            reply.append(part)
        }
        // Only the text part before the "ok" says whether it worked; binary data follows it.
        let text = VoxelProtocol.lf(String(decoding: reply.prefix(300), as: UTF8.self))
        let head = text.components(separatedBy: "\nok\n").first ?? text
        guard head.range(of: "error|failed", options: [.regularExpression, .caseInsensitive]) == nil else {
            throw PrinterError.refused(command: text, reply: String(decoding: reply.prefix(120), as: UTF8.self))
        }
        return reply
    }

    /// Sends one command and waits for its "ok", as voxel_app.py does.
    @discardableResult
    func command(_ text: String) throws -> String {
        try send(VoxelProtocol.command(text))
        var reply = Data()
        while !VoxelProtocol.isComplete(String(decoding: reply, as: UTF8.self)) {
            let part = try receiveSome()
            if part.isEmpty { break }
            reply.append(part)
        }
        let out = String(decoding: reply, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("M601"), out.range(of: "Control failed", options: .caseInsensitive) != nil {
            throw PrinterError.busy
        }
        guard VoxelProtocol.isSuccess(out) else {
            throw PrinterError.refused(command: String(text.split(separator: " ").first ?? ""), reply: out)
        }
        return out
    }
}

/// Talks to one printer. Like voxel_app.py, every action is its own short conversation
/// (connect, M601 S1, commands, M602, close), and only one runs at a time.
public final class VoxelClient: Sendable {
    public let host: String
    public let port: UInt16
    private let queue: DispatchQueue

    public init(host: String, port: UInt16 = VoxelProtocol.port) throws {
        guard VoxelClient.isIPv4(host) else { throw PrinterError.badAddress(host) }
        self.host = host
        self.port = port
        queue = VoxelClient.queue(host: host, port: port)
    }

    /// One queue per printer, shared by every client and by discovery, so this app never has two
    /// conversations with the same printer at once (it has one control slot; a second
    /// conversation gets "Control failed" or, cut off, can leave the printer stuck).
    private static let queues = NSLock()
    nonisolated(unsafe) private static var byAddress: [String: DispatchQueue] = [:]
    static func queue(host: String, port: UInt16) -> DispatchQueue {
        queues.withLock {
            let key = "\(host):\(port)"
            if let q = byAddress[key] { return q }
            let q = DispatchQueue(label: "legacygxslicer.printer.\(key)")
            byAddress[key] = q
            return q
        }
    }

    /// When this app's last conversation with each printer ended. The Voxel turns down a new
    /// conversation that follows the last one too closely ("Control failed", as if another
    /// program had it), so each one waits for `gap` after the previous.
    nonisolated(unsafe) private static var lastEnd: [String: Date] = [:]
    public nonisolated(unsafe) static var gap: TimeInterval = 1.2
    /// How long to wait before asking again once when the printer says "Control failed".
    public nonisolated(unsafe) static var busyRetryDelay: TimeInterval = 2.5
    static func waitForGap(host: String, port: UInt16) {
        let last = queues.withLock { lastEnd["\(host):\(port)"] }
        guard let last else { return }
        let wait = gap - Date().timeIntervalSince(last)
        if wait > 0 { Thread.sleep(forTimeInterval: wait) }
    }
    static func noteEnd(host: String, port: UInt16) {
        queues.withLock { lastEnd["\(host):\(port)"] = Date() }
    }

    public static func isIPv4(_ s: String) -> Bool {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { p in
            !p.isEmpty && p.count <= 3 && p.allSatisfy(\.isASCII) && p.allSatisfy(\.isNumber) && Int(p)! <= 255
        }
    }

    // MARK: Safe to call at any time

    /// State, temperatures and progress (M119, M105, M27). Doesn't change anything on the printer.
    public func status() async throws -> PrinterStatus {
        let replies = try await session { c in [try c.command("M119"), try c.command("M105"), try c.command("M27")] }
        return PrinterStatus.parse(m119: replies[0], m105: replies[1], m27: replies[2])
    }

    /// The same status, asked without taking control (no M601/M602), for watching a printer
    /// that another program has control of. Throws if the printer won't answer that way.
    public func statusWithoutControl() async throws -> PrinterStatus {
        let host = host, port = port
        return try await withCheckedThrowingContinuation { cont in
            queue.async {
                cont.resume(with: Result {
                    VoxelClient.waitForGap(host: host, port: port)
                    defer { VoxelClient.noteEnd(host: host, port: port) }
                    let c = try VoxelConnection(host: host, port: port, connectTimeout: 5, ioTimeout: 5)
                    let r = [try c.command("M119"), try c.command("M105"), try c.command("M27")]
                    return PrinterStatus.parse(m119: r[0], m105: r[1], m27: r[2])
                })
            }
        }
    }

    /// The printer's type and name (M115). Doesn't change anything on the printer.
    public func machineInfo() async throws -> MachineInfo? {
        let reply = try await session { c in try c.command("M115") }
        return MachineInfo.parse(reply)
    }

    /// Asks whatever answers on `host:port` what it is, with short timeouts, for discovery.
    /// Read-only (M601 S1, M115, M602). nil if it isn't a printer.
    /// A printer that another program has control of still counts (with no name).
    public static func identify(host: String, port: UInt16 = VoxelProtocol.port, timeout: TimeInterval = 2) -> MachineInfo? {
        queue(host: host, port: port).sync { identifyNow(host: host, port: port, timeout: timeout) }
    }

    private static func identifyNow(host: String, port: UInt16, timeout: TimeInterval) -> MachineInfo? {
        waitForGap(host: host, port: port)
        defer { noteEnd(host: host, port: port) }
        // Short timeout to find out whether anything answers; once it does, normal timeouts,
        // because a printer that's busy printing can be slow to reply.
        guard let c = try? VoxelConnection(host: host, port: port, connectTimeout: timeout, ioTimeout: 8) else { return nil }
        do {
            try c.command("M601 S1")
        } catch PrinterError.busy {
            return MachineInfo(type: nil, name: nil, firmware: nil, raw: "busy")
        } catch {
            c.releaseControl()   // in case it took control but answered late
            return nil
        }
        defer { c.releaseControl() }
        return (try? c.command("M115")).flatMap(MachineInfo.parse)
    }

    /// The files stored on the printer (M661). Doesn't change anything on the printer.
    public func storedFiles() async throws -> [String] {
        let data = try await session { c in try c.commandCollectingAll("M661") }
        return VoxelProtocol.parseFileList(data)
    }

    /// Pause stops the print where it is, so it doesn't need a confirmation.
    public func pause() async throws { try await session { c in _ = try c.command("M25") } }

    // MARK: Only through PrinterController, after the user confirms

    /// Stores a .gx file on the printer. Doesn't heat or move anything, but it is always
    /// checked first: a file that fails the safety check is never sent.
    func upload(name: String, gx: Data, progress: @escaping @Sendable (Double) -> Void) async throws {
        let report: GCodeCheck.Report
        do { report = try GCodeCheck.check(gx: gx) } catch { throw PrinterError.unsafe(error.localizedDescription) }
        guard report.ok else { throw PrinterError.unsafe(report.issues.first?.description ?? "safety check failed") }
        let name = VoxelProtocol.safeFileName(name)
        let flag = CancelFlag()
        try await withTaskCancellationHandler {
            try await session { c in
                c.setTimeout(30)
                try c.command("M28 \(gx.count) 0:/user/\(name)")
                var index = 0
                var offset = 0
                while offset < gx.count {
                    if flag.isSet { throw PrinterError.cancelled }
                    let chunk = gx.subdata(in: offset..<min(offset + VoxelProtocol.blockSize, gx.count))
                    try c.send(VoxelProtocol.block(index, chunk))
                    let reply = try c.receiveSome()
                    if reply.isEmpty || String(decoding: reply, as: UTF8.self).lowercased().contains("error") {
                        throw PrinterError.uploadFailed(block: index)
                    }
                    offset += chunk.count
                    index += 1
                    progress(Double(offset) / Double(gx.count))
                }
                try c.command("M29")
            }
        } onCancel: { flag.set() }
    }

    /// Starts a stored file: the printer heats, homes and prints.
    func start(name: String) async throws {
        let name = VoxelProtocol.safeFileName(name)
        try await session { c in _ = try c.command("M23 0:/user/\(name)") }
    }

    /// Starts a file that's already stored on the printer, by its exact name as the printer
    /// listed it (files stored by other programs may have spaces or other characters).
    func start(storedName: String) async throws {
        guard VoxelProtocol.isSendableStoredName(storedName) else {
            throw PrinterError.unsafe("“\(storedName)” isn't a file name the printer can be sent")
        }
        try await session { c in _ = try c.command("M23 0:/user/\(storedName)") }
    }

    /// Changes the running print's speed (M220 S<percent>), 50–150 %. Not yet checked on a
    /// real Voxel: if its firmware doesn't take M220, the reply says so and nothing changes.
    func setSpeed(percent: Int) async throws {
        guard PrinterController.liveSpeedRange.contains(percent) else {
            throw PrinterError.unsafe("speed \(percent) % is outside \(PrinterController.liveSpeedRange.lowerBound)–\(PrinterController.liveSpeedRange.upperBound) %")
        }
        try await session { c in _ = try c.command("M220 S\(percent)") }
    }

    /// Resume reheats and moves the head.
    func resume() async throws { try await session { c in _ = try c.command("M24") } }

    /// Cancel can't be undone.
    func cancel() async throws { try await session { c in _ = try c.command("M26") } }

    /// Waits (up to `timeout`) for the conversation in progress to finish, so it ends with M602.
    /// A conversation cut off after M601 leaves the Voxel "controlled" until it's restarted.
    public var isTalking: Bool {
        let done = DispatchSemaphore(value: 0)
        queue.async { done.signal() }
        return done.wait(timeout: .now() + 0.05) == .timedOut
    }

    public static func waitUntilIdle(host: String, port: UInt16 = VoxelProtocol.port, timeout: TimeInterval) {
        let done = DispatchSemaphore(value: 0)
        queue(host: host, port: port).async { done.signal() }
        _ = done.wait(timeout: .now() + timeout)
    }

    public func waitUntilIdle(timeout: TimeInterval) {
        let done = DispatchSemaphore(value: 0)
        queue.async { done.signal() }
        _ = done.wait(timeout: .now() + timeout)
    }

    // MARK: -

    private func session<T: Sendable>(_ body: @escaping @Sendable (VoxelConnection) throws -> T) async throws -> T {
        let host = host, port = port
        return try await withCheckedThrowingContinuation { cont in
            queue.async {
                cont.resume(with: Result {
                    defer { VoxelClient.noteEnd(host: host, port: port) }
                    func open() throws -> VoxelConnection {
                        VoxelClient.waitForGap(host: host, port: port)
                        do {
                            return try VoxelConnection(host: host, port: port, ioTimeout: 15)
                        } catch {
                            PrinterLog.write("\(host): can't connect: \(error.localizedDescription)")
                            throw error
                        }
                    }
                    /// Connects and takes control. Throws `.busy` if the printer says another
                    /// program has control (the connection then just closes).
                    func takeControl() throws -> VoxelConnection {
                        let c = try open()
                        do {
                            try c.command("M601 S1")
                        } catch PrinterError.busy {
                            throw PrinterError.busy          // someone else's control: leave it alone
                        } catch {
                            PrinterLog.write("\(host): M601 failed: \(error.localizedDescription)")
                            c.releaseControl()               // a late answer may still have given us control
                            throw error
                        }
                        return c
                    }
                    let c: VoxelConnection
                    do {
                        c = try takeControl()
                    } catch PrinterError.busy {
                        // Often only the printer still finishing the last conversation: ask once
                        // more after a pause before believing another program has it.
                        PrinterLog.write("\(host): M601 refused (busy); asking once more")
                        Thread.sleep(forTimeInterval: VoxelClient.busyRetryDelay)
                        do {
                            c = try takeControl()
                        } catch PrinterError.busy {
                            PrinterLog.write("\(host): M601 refused twice: Control failed (busy)")
                            throw PrinterError.busy
                        }
                    }
                    let started = Date()
                    defer {
                        let ok = c.releaseControl()
                        let took = Date().timeIntervalSince(started)
                        if !ok || took > 5 { PrinterLog.write("\(host): session \(String(format: "%.1f", took)) s, released: \(ok)") }
                    }
                    do {
                        return try body(c)
                    } catch {
                        PrinterLog.write("\(host): command failed: \(error.localizedDescription)")
                        throw error
                    }
                })
            }
        }
    }
}

final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}
