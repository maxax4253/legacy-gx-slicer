import Darwin
import Foundation

/// A pretend Voxel on 127.0.0.1 that speaks the same protocol as the real one, so the app can be
/// tested without a printer. It stores uploads (checking every block's CRC), "heats" and "prints"
/// in sped-up time, and records every command it receives.
///
/// Its replies follow the Flashforge Adventurer 3 format. The real Voxel's exact wording is
/// still to be checked (see docs/real-printer-checklist.md).
public final class MockVoxel: @unchecked Sendable {
    public struct Timing: Sendable {
        /// Seconds the pretend printer takes to heat up.
        public var heatSeconds: Double = 8
        /// A whole print, whatever its real length, is squeezed into this many seconds.
        public var printSeconds: Double = 90
        public init(heatSeconds: Double = 8, printSeconds: Double = 90) {
            self.heatSeconds = heatSeconds
            self.printSeconds = printSeconds
        }
    }

    public private(set) var port: UInt16 = 0
    /// The name it gives in reply to M115. Set before `start()`.
    public var machineName = "Voxel (simulated)"
    /// Another program has control: M601 answers "Control failed." Like the real Voxel, only a
    /// restart (here: setting this to false) frees it, and a connection cut off after M601
    /// without M602 sets it.
    public var controlHeldElsewhere: Bool {
        get { lock.withLock { _held } }
        set { lock.withLock { _held = newValue } }
    }
    private var _held = false
    /// Whether status questions (M115, M119, M105, M27) are answered without M601 first.
    /// Unknown for the real Voxel, so both ways are tested.
    public var answersStatusWithoutControl: Bool {
        get { lock.withLock { _peek } }
        set { lock.withLock { _peek = newValue } }
    }
    private var _peek = false
    /// Seconds before each reply, like a real printer that's busy printing.
    public var replyDelay: Double {
        get { lock.withLock { _delay } }
        set { lock.withLock { _delay = newValue } }
    }
    private var _delay = 0.0
    /// Like the real Voxel: for a moment after M602 a new M601 gets "Control failed".
    public var settleTime: Double {
        get { lock.withLock { _settle } }
        set { lock.withLock { _settle = newValue } }
    }
    private var _settle = 0.0
    private var settlesAt = Date.distantPast
    /// For tests: the next this many M601s get "Control failed", whatever the timing.
    public var refuseNextControl: Int {
        get { lock.withLock { _refuse } }
        set { lock.withLock { _refuse = newValue } }
    }
    private var _refuse = 0
    /// The last speed factor set with M220, in percent.
    public var speedPercent: Int { lock.withLock { _speed } }
    private var _speed = 100
    public var timing: Timing {
        get { lock.withLock { _timing } }
        set { lock.withLock { _timing = newValue } }
    }

    /// Every command received, in order, without the leading "~".
    public var commands: [String] { lock.withLock { log } }
    public var files: [String: Data] { lock.withLock { stored } }
    /// Make the next upload block fail, to test error handling.
    public var failNextBlock: Bool {
        get { lock.withLock { _failNextBlock } }
        set { lock.withLock { _failNextBlock = newValue } }
    }

    private let lock = NSLock()
    private var _timing = Timing()
    private var log: [String] = []
    private var stored: [String: Data] = [:]
    private var _failNextBlock = false
    private var job: Job?
    private var lastNozzle = 24.0, lastBed = 23.0
    private var cooledAt = Date.distantPast
    private var listener: Int32 = -1
    private var running = false

    private struct Job {
        var name: String
        var size: Int
        var layers: Int
        var nozzle: Double
        var bed: Double
        var started: Date
        var pausedAt: Date?
        var pausedTotal: Double = 0
        var cancelled = false
    }

    private static let ambient = 23.0

    public init() {}

    deinit { stop() }

    /// Starts listening on 127.0.0.1. Port 0 picks a free port; read it back from `port`.
    public func start(port requested: UInt16 = 0) throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw PrinterError.unreachable("mock: socket failed") }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = requested.bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0, listen(fd, 4) == 0 else {
            Darwin.close(fd)
            throw PrinterError.unreachable("mock: can't listen on port \(requested)")
        }
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { _ = getsockname(fd, $0, &len) }
        }
        port = UInt16(bigEndian: addr.sin_port)
        lock.withLock { listener = fd; running = true }
        Thread.detachNewThread { [weak self] in self?.acceptLoop(fd) }
    }

    public func stop() {
        let fd = lock.withLock { () -> Int32 in
            running = false
            defer { listener = -1 }
            return listener
        }
        if fd >= 0 { shutdown(fd, SHUT_RDWR); Darwin.close(fd) }
    }

    private func acceptLoop(_ fd: Int32) {
        while lock.withLock({ running }) {
            let client = accept(fd, nil, nil)
            if client < 0 { if errno == EINTR { continue } else { return } }
            var one: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            setsockopt(client, IPPROTO_TCP, TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))
            Thread.detachNewThread { [weak self] in
                self?.serve(client)
                Darwin.close(client)
            }
        }
    }

    /// Stores a file without printing it, as another program (FlashPrint) might have.
    public func storeFile(name: String, gx: Data) {
        lock.withLock { stored[name] = gx }
    }

    /// Stores a file and starts it, as if someone pressed Print on the printer's own screen.
    public func startFromPrinterScreen(name: String, gx: Data) {
        lock.withLock {
            stored[name] = gx
            startJob(name: name, data: gx)
        }
    }

    // MARK: Conversation

    private func serve(_ fd: Int32) {
        var input = Data()
        var inSession = false
        func read(_ count: Int) -> Data? {
            while input.count < count {
                var bytes = [UInt8](repeating: 0, count: 8192)
                let n = recv(fd, &bytes, bytes.count, 0)
                if n <= 0 { return nil }
                input.append(contentsOf: bytes[0..<n])
            }
            let out = input.prefix(count)
            input.removeFirst(count)
            return Data(out)
        }
        func readLine() -> String? {
            while true {
                if let nl = input.firstIndex(of: 0x0A) {
                    let line = input[input.startIndex..<nl]
                    input.removeSubrange(input.startIndex...nl)
                    return String(decoding: line, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                }
                var bytes = [UInt8](repeating: 0, count: 4096)
                let n = recv(fd, &bytes, bytes.count, 0)
                if n <= 0 { return nil }
                input.append(contentsOf: bytes[0..<n])
            }
        }
        func reply(_ s: String) {
            let wait = lock.withLock { _delay }
            if wait > 0 { Thread.sleep(forTimeInterval: wait) }
            let d = Data(s.replacingOccurrences(of: "\n", with: "\r\n").utf8)
            _ = d.withUnsafeBytes { Darwin.send(fd, $0.baseAddress!, $0.count, 0) }
        }

        while let line = readLine() {
            guard line.hasPrefix("~") else { reply("CMD Received.\nError: commands start with ~\nok\n"); continue }
            let cmd = String(line.dropFirst())
            lock.withLock { log.append(cmd) }
            let code = String(cmd.split(separator: " ").first ?? "")

            let peeking = ["M115", "M119", "M105", "M27"].contains(code) && lock.withLock { _peek }
            if code != "M601" && !inSession && !peeking {
                reply("CMD \(code) Received.\nError: no control, send M601 first\nok\n")
                continue
            }
            switch code {
            case "M601":
                let refuse = lock.withLock { () -> Bool in
                    if _refuse > 0 { _refuse -= 1; return true }
                    return _held || Date() < settlesAt
                }
                if refuse { reply("CMD M601 Received.\nControl failed.\nok\n"); continue }
                inSession = true
                reply("CMD M601 Received.\nControl Success.\nok\n")
            case "M602":
                inSession = false
                lock.withLock { settlesAt = Date().addingTimeInterval(_settle) }
                reply("CMD M602 Received.\nControl Release.\nok\n")
                return
            case "M115": reply("CMD M115 Received.\nMachine Type: Monoprice Voxel\nMachine Name: \(machineName)\nFirmware: v2.2.1\nX: 150 Y: 150 Z: 150\nTool Count: 1\nok\n")
            case "M119": reply(statusReply())
            case "M105": reply(tempReply())
            case "M27": reply(progressReply())
            case "M28":
                // M28 <size> 0:/user/<name>
                let parts = cmd.split(separator: " ")
                guard parts.count >= 3, let size = Int(parts[1]), size > 0 else {
                    reply("CMD M28 Received.\nError: bad M28\nok\n"); continue
                }
                let name = parts[2].replacingOccurrences(of: "0:/user/", with: "")
                reply("CMD M28 Received.\nWriting to file: 0:/user/\(name)\nok\n")
                var file = Data()
                var index: UInt32 = 0
                while file.count < size {
                    guard let block = read(16 + VoxelProtocol.blockSize) else { return }
                    let header = [UInt8](block.prefix(16))
                    func be(_ at: Int) -> UInt32 { header[at..<at + 4].reduce(0) { $0 << 8 | UInt32($1) } }
                    let payload = block.subdata(in: 16..<(16 + Int(be(8))))
                    let fail = lock.withLock { () -> Bool in defer { _failNextBlock = false }; return _failNextBlock }
                    guard Array(header.prefix(4)) == VoxelProtocol.blockMagic, be(4) == index,
                          be(8) <= UInt32(VoxelProtocol.blockSize), CRC32.checksum(payload) == be(12), !fail else {
                        reply("error: bad block \(index)\n"); return
                    }
                    file.append(payload)
                    index += 1
                    reply("ok\n")
                }
                guard readLine() == "~M29" else { reply("Error: expected M29\nok\n"); return }
                lock.withLock { log.append("M29"); stored[name] = file }
                reply("CMD M29 Received.\nDone saving file.\nok\n")
            case "M661":
                // The file list, in the Flashforge layout: "D", a count, then "::" entries.
                let names = lock.withLock { stored.keys.sorted() }
                var d = Data("CMD M661 Received.\r\nok\r\n".utf8)
                func be(_ n: Int) -> [UInt8] { [UInt8(n >> 24 & 255), UInt8(n >> 16 & 255), UInt8(n >> 8 & 255), UInt8(n & 255)] }
                d.append(contentsOf: [0x44, 0xA3, 0xA3] + be(names.count))
                for n in names {
                    let path = Array("/data/\(n)".utf8)
                    d.append(contentsOf: [0x3A, 0x3A, 0xA3, 0xA3] + be(path.count) + path)
                }
                _ = d.withUnsafeBytes { Darwin.send(fd, $0.baseAddress!, $0.count, 0) }
            case "M23":
                let name = cmd.replacingOccurrences(of: "M23 0:/user/", with: "")
                let result = lock.withLock { () -> String in
                    guard let data = stored[name] else { return "Error: file not found\n" }
                    if let j = job, !j.cancelled, finishedFraction(j) < 1 { return "Error: printer busy\n" }
                    startJob(name: name, data: data)
                    return "File opened: \(name) Size: \(data.count)\nFile selected\n"
                }
                reply("CMD M23 Received.\n\(result)ok\n")
            case "M25":
                let r = lock.withLock { () -> String in
                    guard var j = job, !j.cancelled, j.pausedAt == nil, finishedFraction(j) < 1 else { return "Error: not printing\n" }
                    j.pausedAt = Date(); job = j; return ""
                }
                reply("CMD M25 Received.\n\(r)ok\n")
            case "M24":
                let r = lock.withLock { () -> String in
                    guard var j = job, let p = j.pausedAt else { return "Error: not paused\n" }
                    j.pausedTotal += Date().timeIntervalSince(p); j.pausedAt = nil; job = j; return ""
                }
                reply("CMD M24 Received.\n\(r)ok\n")
            case "M220":
                // Speed factor, as Marlin-style firmware takes it: M220 S<percent>.
                let s = cmd.split(separator: " ").first { $0.hasPrefix("S") }.flatMap { Int($0.dropFirst()) }
                if let s { lock.withLock { _speed = s } }
                reply("CMD M220 Received.\n\(s == nil ? "Error: no speed given\n" : "")ok\n")
            case "M26":
                lock.withLock {
                    if var j = job, !j.cancelled {
                        let (n, b) = temps(j)
                        lastNozzle = n; lastBed = b; cooledAt = Date()
                        j.cancelled = true; job = j
                    }
                }
                reply("CMD M26 Received.\nok\n")
            default:
                reply("CMD \(code) Received.\nok\n")
            }
        }
        // The client went away after M601 without M602: the real Voxel stays "controlled".
        if inSession { lock.withLock { _held = true } }
    }

    /// What the pretend printer is doing, for the pretend camera.
    public var simulatedJob: (name: String, fraction: Double, layer: Int, layers: Int, paused: Bool)? {
        lock.withLock {
            guard let j = job, !j.cancelled else { return nil }
            let f = finishedFraction(j)
            guard f < 1 else { return nil }
            return (j.name, f, Int(f * Double(j.layers)), j.layers, j.pausedAt != nil)
        }
    }

    // MARK: Pretend printing (call with lock held)

    private func startJob(name: String, data: Data) {
        var nozzle = 210.0, bed = 50.0, layers = 0
        if let f = try? GX.read(data) {
            nozzle = Double(f.header.nozzleTemp); bed = Double(f.header.bedTemp)
            let text = String(decoding: f.gcode, as: UTF8.self)
            if let m = text.firstMatch(of: /;LAYER_COUNT:(\d+)/) { layers = Int(m.1) ?? 0 }
            if let m = text.firstMatch(of: /M104 S(\d+) T0/) { nozzle = Double(m.1) ?? nozzle }
        }
        job = Job(name: name, size: data.count, layers: layers, nozzle: nozzle, bed: bed, started: Date())
    }

    /// Seconds of activity, not counting pauses.
    private func elapsed(_ j: Job) -> Double {
        (j.pausedAt ?? Date()).timeIntervalSince(j.started) - j.pausedTotal
    }

    private func finishedFraction(_ j: Job) -> Double {
        max(0, min(1, (elapsed(j) - _timing.heatSeconds) / _timing.printSeconds))
    }

    private func temps(_ j: Job) -> (Double, Double) {
        let heat = min(1, elapsed(j) / max(_timing.heatSeconds, 0.001))
        return (lastNozzle + (j.nozzle - lastNozzle) * heat, lastBed + (j.bed - lastBed) * heat)
    }

    private func currentTemps() -> (nozzle: Double, bed: Double, nozzleTarget: Double, bedTarget: Double) {
        if let j = job, !j.cancelled, finishedFraction(j) < 1 {
            let (n, b) = temps(j)
            return (n, b, j.nozzle, j.bed)
        }
        if let j = job, !j.cancelled, finishedFraction(j) >= 1 {
            // finished: start cooling from the print temperatures
            lastNozzle = j.nozzle; lastBed = j.bed
            cooledAt = j.started.addingTimeInterval(_timing.heatSeconds + _timing.printSeconds + j.pausedTotal)
            job?.cancelled = true
        }
        let k = min(1, Date().timeIntervalSince(cooledAt) / 20)
        return (lastNozzle + (Self.ambient - lastNozzle) * k, lastBed + (Self.ambient - lastBed) * k, 0, 0)
    }

    private func statusReply() -> String {
        lock.withLock {
            var machine = "READY", move = "READY", file = ""
            if let j = job, !j.cancelled, finishedFraction(j) < 1 {
                machine = "BUILDING_FROM_SD"
                move = j.pausedAt != nil ? "PAUSED" : "MOVING"
                file = j.name
            }
            return """
            CMD M119 Received.
            Endstop: X-max:1 Y-max:0 Z-max:0
            MachineStatus: \(machine)
            MoveMode: \(move)
            Status: S:1 L:0 J:0 F:0
            LED: 1
            CurrentFile: \(file)
            ok

            """
        }
    }

    private func tempReply() -> String {
        lock.withLock {
            let t = currentTemps()
            return String(format: "CMD M105 Received.\nT0:%.0f/%.0f T1:0/0 B:%.0f/%.0f\nok\n",
                          t.nozzle, t.nozzleTarget, t.bed, t.bedTarget)
        }
    }

    private func progressReply() -> String {
        lock.withLock {
            guard let j = job, !j.cancelled, finishedFraction(j) < 1 else {
                return "CMD M27 Received.\nSD printing byte 0/100\nLayer: 0/0\nok\n"
            }
            let f = finishedFraction(j)
            let layer = j.layers > 0 ? max(f > 0 ? 1 : 0, Int((f * Double(j.layers)).rounded(.down))) : 0
            return "CMD M27 Received.\nSD printing byte \(Int(f * 100))/100\nLayer: \(layer)/\(j.layers)\nok\n"
        }
    }
}
