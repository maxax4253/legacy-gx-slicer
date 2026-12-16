import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import Network

/// The printer's camera. Flashforge-family printers serve it the mjpg-streamer way:
/// a stream at `/?action=stream` and single pictures at `/?action=snapshot`, on port 8080.
///
/// FlashPrint reads the stream over a plain connection and pulls JPEG frames out of whatever comes
/// back, rather than as a strict web request. These printers' camera servers aren't always proper
/// web servers, so this does the same: it never depends on the reply's headers being valid.
public enum PrinterCamera {
    public static let defaultPort: UInt16 = 8080
    /// Ports tried, in order, when the camera port is left on Automatic.
    public static let usualPorts: [UInt16] = [8080, 80, 8081, 8000]

    /// The printer's control port must never be used for the camera: it takes one connection at a
    /// time, so a web request there blocks the app's status checks and looks like a disconnect.
    public static func isUsable(port: Int) -> Bool {
        port > 0 && port <= 65535 && port != Int(VoxelProtocol.port)
    }

    /// What one port did when asked for the camera stream.
    public enum Probe: Sendable, Equatable {
        case picture(Data)
        /// Nothing is listening on that port (the printer turned the connection down).
        case refused
        /// No reply in time, or the printer couldn't be reached.
        case noAnswer
        /// Something answered, but sent no picture. Holds the start of what it sent.
        case notAPicture(String)

        public var isPicture: Bool { if case .picture = self { return true } else { return false } }

        public var summary: String {
            switch self {
            case .picture: return "sends pictures"
            case .refused: return "turned the connection down (nothing listening)"
            case .noAnswer: return "no answer"
            case .notAPicture(let start): return start.isEmpty ? "answered with nothing" : "answered without a picture: \"\(start)\""
            }
        }
    }

    /// Asks every port at once for the camera stream and returns the first, in the order of `ports`,
    /// that sends a picture, with what each port did. Only reads; skips the control port.
    public static func search(host: String, ports: [UInt16] = usualPorts, timeout: Double = 4) async
        -> (found: UInt16?, results: [(port: UInt16, probe: Probe)]) {
        let candidates = ports.filter { isUsable(port: Int($0)) }
        let all = await withTaskGroup(of: (UInt16, Probe).self) { group in
            for p in candidates { group.addTask { (p, await probe(host: host, port: p, timeout: timeout)) } }
            var r = [UInt16: Probe]()
            for await (p, pr) in group { r[p] = pr }
            return r
        }
        let ordered = candidates.compactMap { p in all[p].map { (port: p, probe: $0) } }
        return (ordered.first { $0.probe.isPicture }?.port, ordered)
    }

    /// The first port that sends a picture, or nil.
    public static func find(host: String, ports: [UInt16] = usualPorts, timeout: Double = 4) async -> UInt16? {
        await search(host: host, ports: ports, timeout: timeout).found
    }

    /// One line per port, for telling the user what happened.
    public static func describe(_ results: [(port: UInt16, probe: Probe)]) -> String {
        results.map { "port \($0.port): \($0.probe.summary)" }.joined(separator: "; ")
    }

    public static func streamURL(host: String, port: UInt16) -> URL? {
        URL(string: "http://\(host):\(port)/?action=stream")
    }

    public static func snapshotURL(host: String, port: UInt16) -> URL? {
        URL(string: "http://\(host):\(port)/?action=snapshot")
    }

    static func request(host: String, port: UInt16, path: String) -> Data {
        Data("GET \(path) HTTP/1.1\r\nHost: \(host):\(port)\r\nUser-Agent: LegacyGXSlicer\r\nAccept: */*\r\nConnection: close\r\n\r\n".utf8)
    }

    /// Opens the camera stream on one port and waits for the first whole picture.
    public static func probe(host: String, port: UInt16, timeout: Double = 4) async -> Probe {
        guard isUsable(port: Int(port)) else { return .refused }
        return await withCheckedContinuation { (cont: CheckedContinuation<Probe, Never>) in
            let reader = CameraReader(host: host, port: port)
            let done = OnceBox<Probe>(cont)
            let head = HeadBox()
            reader.start(
                onBytes: { data in head.add(data) },
                onFrame: { frame in done.resume(.picture(frame)); return false },
                onEnd: { why in
                    switch why {
                    case .refused: done.resume(.refused)
                    case .unreachable: done.resume(.noAnswer)
                    case .closed, .failed: done.resume(head.isEmpty ? .noAnswer : .notAPicture(head.preview))
                    }
                })
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                done.resume(head.isEmpty ? .noAnswer : .notAPicture(head.preview))
                reader.stop()
            }
        }
    }

    /// One picture from the camera, as JPEG data: the first frame of the stream, or else the
    /// snapshot address.
    public static func snapshot(host: String, port: UInt16, timeout: Double = 5) async throws -> Data {
        if case .picture(let jpeg) = await probe(host: host, port: port, timeout: timeout) { return jpeg }
        guard isUsable(port: Int(port)), let url = snapshotURL(host: host, port: port) else { throw URLError(.badURL) }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await URLSession.shared.data(for: req)
        guard (response as? HTTPURLResponse)?.statusCode == 200, data.starts(with: [0xFF, 0xD8]) else {
            throw URLError(.cannotDecodeContentData)
        }
        return data
    }
}

/// Resumes a continuation once; later calls do nothing.
final class OnceBox<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var cont: CheckedContinuation<T, Never>?
    init(_ c: CheckedContinuation<T, Never>) { cont = c }
    func resume(_ value: T) {
        lock.lock(); let c = cont; cont = nil; lock.unlock()
        c?.resume(returning: value)
    }
}

/// The first bytes a port sent back, for the error message.
final class HeadBox: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    func add(_ d: Data) { lock.lock(); if data.count < 120 { data.append(d.prefix(120 - data.count)) }; lock.unlock() }
    var isEmpty: Bool { lock.lock(); defer { lock.unlock() }; return data.isEmpty }
    var preview: String {
        lock.lock(); defer { lock.unlock() }
        let line = data.prefix { $0 != 13 && $0 != 10 }
        let text = String(decoding: line.prefix(60), as: UTF8.self)
        return text.unicodeScalars.allSatisfy { $0.value >= 32 && $0.value < 127 } ? text : "\(data.count)+ bytes of data"
    }
}

/// A plain connection to the camera that asks for the stream and hands back each JPEG frame,
/// whatever the reply's headers look like.
final class CameraReader: @unchecked Sendable {
    enum End: Sendable { case refused, unreachable, closed, failed(String) }

    private let host: String
    private let port: UInt16
    private let queue = DispatchQueue(label: "LegacyGXSlicer.camera")
    private var conn: NWConnection?
    private var splitter = MJPEGFrameSplitter()
    private var ended = false

    init(host: String, port: UInt16) { self.host = host; self.port = port }
    var portNumber: UInt16 { port }

    /// `onFrame` returns whether to keep reading.
    func start(onBytes: @escaping @Sendable (Data) -> Void,
               onFrame: @escaping @Sendable (Data) -> Bool,
               onEnd: @escaping @Sendable (End) -> Void) {
        guard let p = NWEndpoint.Port(rawValue: port) else { onEnd(.failed("bad port")); return }
        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = 5
        let c = NWConnection(host: NWEndpoint.Host(host), port: p, using: NWParameters(tls: nil, tcp: tcp))
        conn = c
        let end: @Sendable (End) -> Void = { [weak self] why in
            guard let self else { return }
            self.queue.async {
                guard !self.ended else { return }
                self.ended = true
                self.conn?.cancel()
                onEnd(why)
            }
        }
        c.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                c.send(content: PrinterCamera.request(host: self.host, port: self.port, path: "/?action=stream"),
                       completion: .contentProcessed { _ in })
                self.receive(c, onBytes: onBytes, onFrame: onFrame, end: end)
            case .waiting(let e), .failed(let e):
                end(Self.classify(e))
            default:
                break
            }
        }
        c.start(queue: queue)
    }

    private func receive(_ c: NWConnection, onBytes: @escaping @Sendable (Data) -> Void,
                         onFrame: @escaping @Sendable (Data) -> Bool, end: @escaping @Sendable (End) -> Void) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, complete, error in
            guard let self, !self.ended else { return }
            if let data, !data.isEmpty {
                onBytes(data)
                for frame in self.splitter.add(data) where !onFrame(frame) {
                    end(.closed)
                    return
                }
            }
            if let error { end(.failed(error.localizedDescription)); return }
            if complete { end(.closed); return }
            self.receive(c, onBytes: onBytes, onFrame: onFrame, end: end)
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.ended = true
            self.conn?.cancel()
        }
    }

    static func classify(_ e: NWError) -> End {
        if case .posix(let code) = e {
            switch code {
            case .ECONNREFUSED, .ECONNRESET: return .refused
            case .ETIMEDOUT, .EHOSTUNREACH, .ENETUNREACH, .EHOSTDOWN, .ENETDOWN: return .unreachable
            default: break
            }
        }
        return .failed(e.localizedDescription)
    }
}

/// Pulls JPEG frames out of a motion-JPEG byte stream (whatever the multipart headers say,
/// each frame starts with FF D8 and ends with FF D9).
public struct MJPEGFrameSplitter {
    private var buffer = Data()
    public init() {}

    public mutating func add(_ data: Data) -> [Data] {
        buffer.append(data)
        var frames = [Data]()
        while true {
            guard let start = find([0xFF, 0xD8], from: buffer.startIndex) else {
                // Keep a possible half marker only.
                if buffer.count > 1 { buffer = buffer.suffix(1) }
                break
            }
            guard let end = find([0xFF, 0xD9], from: start + 2) else {
                if start > buffer.startIndex { buffer = buffer[start...] }
                if buffer.count > 8_000_000 { buffer.removeAll() }      // runaway: drop it
                break
            }
            frames.append(Data(buffer[start..<(end + 2)]))
            buffer = buffer[(end + 2)...]
        }
        if buffer.isEmpty { buffer = Data() }
        return frames
    }

    private func find(_ marker: [UInt8], from: Data.Index) -> Data.Index? {
        guard from < buffer.endIndex else { return nil }
        return buffer[from...].firstRange(of: marker)?.lowerBound
    }
}

/// A live camera stream. Calls `onFrame` (on the main actor) with each JPEG.
public final class MJPEGStream: @unchecked Sendable {
    public enum State: Equatable, Sendable { case connecting, live, failed(String), stopped }

    private let lock = NSLock()
    private var reader: CameraReader?
    private let onFrame: @MainActor (Data) -> Void
    private let onState: @MainActor (State) -> Void

    public init(onFrame: @escaping @MainActor (Data) -> Void, onState: @escaping @MainActor (State) -> Void) {
        self.onFrame = onFrame
        self.onState = onState
    }

    public func start(host: String, port: UInt16) {
        stop()
        let r = CameraReader(host: host, port: port)
        lock.lock(); reader = r; lock.unlock()
        let deliver = onFrame, report = onState
        let seen = HeadBox()          // non-empty once a frame has arrived
        Task { @MainActor in report(.connecting) }
        r.start(
            onBytes: { _ in },
            onFrame: { [weak self, weak r] frame in
                guard let self, let r, self.isCurrent(r) else { return false }
                let first = seen.isEmpty
                if first { seen.add(Data([1])) }
                Task { @MainActor in
                    if first { report(.live) }
                    deliver(frame)
                }
                return true
            },
            onEnd: { [weak self, weak r] why in
                guard let self, let r, self.isCurrent(r) else { return }
                let message: String
                switch why {
                case .refused: message = "The camera turned the connection down. Nothing is listening on port \(r.portNumber)."
                case .unreachable: message = "The camera didn't answer on port \(r.portNumber)."
                case .closed: message = seen.isEmpty ? "The camera answered but sent no picture." : "The camera stopped sending pictures."
                case .failed(let e): message = e
                }
                Task { @MainActor in report(.failed(message)) }
            })
    }

    private func isCurrent(_ r: CameraReader) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return reader === r
    }

    public func stop() {
        lock.lock(); let r = reader; reader = nil; lock.unlock()
        r?.stop()
    }
}

/// Collects one picture per layer during a print and turns them into a video.
public final class TimelapseRecorder: @unchecked Sendable {
    public let folder: URL
    public private(set) var frameCount = 0

    public init(folder: URL) throws {
        self.folder = folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    public func add(jpeg: Data) throws {
        try jpeg.write(to: folder.appendingPathComponent(String(format: "frame-%05d.jpg", frameCount)))
        frameCount += 1
    }

    /// Writes an H.264 video of the frames, `fps` per second. Returns its URL.
    public func makeVideo(to url: URL, fps: Int32 = 24) async throws -> URL {
        let files = (try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil))
            .filter { $0.pathExtension == "jpg" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard let firstFile = files.first, let first = Self.image(firstFile) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        // Even dimensions, as H.264 wants.
        let w = first.width & ~1, h = first.height & ~1
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB,
            kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
        for (i, file) in files.enumerated() {
            guard let img = Self.image(file), let pool = adaptor.pixelBufferPool else { continue }
            var pb: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb)
            guard let buffer = pb else { continue }
            CVPixelBufferLockBaseAddress(buffer, [])
            if let ctx = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: w, height: h, bitsPerComponent: 8,
                                   bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(),
                                   bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue) {
                ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: fps))
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        return url
    }

    static func image(_ url: URL) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }
}
