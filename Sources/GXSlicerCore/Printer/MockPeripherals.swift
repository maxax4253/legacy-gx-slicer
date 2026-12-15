import CoreGraphics
import CoreText
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The pretend printer's discovery answer and camera, on 127.0.0.1, for testing without a printer.
public final class MockPeripherals: @unchecked Sendable {
    public let name: String
    public private(set) var discoveryPort: UInt16 = 0
    public private(set) var cameraPort: UInt16 = 0
    /// What the pretend camera shows.
    public var job: @Sendable () -> (name: String, fraction: Double, layer: Int, layers: Int, paused: Bool)? = { nil }

    private var udp: Int32 = -1
    private var tcp: Int32 = -1
    private let lock = NSLock()
    private var running = false

    public init(name: String = "Voxel (simulated)") { self.name = name }
    deinit { stop() }

    public func start() throws {
        udp = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        tcp = socket(AF_INET, SOCK_STREAM, 0)
        guard udp >= 0, tcp >= 0 else { throw PrinterError.unreachable("mock: socket failed") }
        var one: Int32 = 1
        setsockopt(tcp, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        discoveryPort = try Self.bind(udp)
        cameraPort = try Self.bind(tcp)
        guard listen(tcp, 8) == 0 else { throw PrinterError.unreachable("mock: listen failed") }
        lock.withLock { running = true }
        let u = udp, t = tcp
        Thread.detachNewThread { [weak self] in self?.answerDiscovery(u) }
        Thread.detachNewThread { [weak self] in self?.acceptCamera(t) }
    }

    public func stop() {
        let (u, t) = lock.withLock { () -> (Int32, Int32) in
            running = false
            defer { udp = -1; tcp = -1 }
            return (udp, tcp)
        }
        if u >= 0 { shutdown(u, SHUT_RDWR); close(u) }
        if t >= 0 { shutdown(t, SHUT_RDWR); close(t) }
    }

    private var isRunning: Bool { lock.withLock { running } }

    private static func bind(_ fd: Int32) throws -> UInt16 {
        var a = sockaddr_in()
        a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        a.sin_family = sa_family_t(AF_INET)
        a.sin_addr.s_addr = inet_addr("127.0.0.1")
        let r = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard r == 0 else { throw PrinterError.unreachable("mock: bind failed") }
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { _ = getsockname(fd, $0, &len) } }
        return UInt16(bigEndian: a.sin_port)
    }

    // MARK: Discovery: answer any datagram with a 140-byte packet starting with the name.

    private func answerDiscovery(_ fd: Int32) {
        var buf = [UInt8](repeating: 0, count: 256)
        while isRunning {
            var from = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &from) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &buf, buf.count, 0, $0, &len) } }
            guard n >= 0 else { return }
            var reply = [UInt8](repeating: 0, count: 140)
            for (i, b) in name.utf8.prefix(32).enumerated() { reply[i] = b }
            _ = withUnsafePointer(to: &from) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(fd, reply, reply.count, 0, $0, len) } }
        }
    }

    // MARK: Camera: mjpg-streamer style HTTP.

    private func acceptCamera(_ fd: Int32) {
        while isRunning {
            let c = accept(fd, nil, nil)
            guard c >= 0 else { return }
            var one: Int32 = 1
            setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            Thread.detachNewThread { [weak self] in self?.serveCamera(c) }
        }
    }

    private func serveCamera(_ fd: Int32) {
        defer { close(fd) }
        var request = Data()
        var buf = [UInt8](repeating: 0, count: 2048)
        while !request.contains("\r\n\r\n".utf8) {
            let n = read(fd, &buf, buf.count)
            guard n > 0 else { return }
            request.append(contentsOf: buf[0..<n])
        }
        let line = String(decoding: request.prefix { $0 != 13 }, as: UTF8.self)
        func send(_ d: Data) -> Bool { d.withUnsafeBytes { write(fd, $0.baseAddress, d.count) } == d.count }
        if line.contains("action=snapshot") {
            let jpeg = frame()
            _ = send(Data("HTTP/1.0 200 OK\r\nContent-Type: image/jpeg\r\nContent-Length: \(jpeg.count)\r\n\r\n".utf8) + jpeg)
        } else if line.contains("action=stream") {
            guard send(Data("HTTP/1.0 200 OK\r\nContent-Type: multipart/x-mixed-replace;boundary=boundarydonotcross\r\n\r\n".utf8)) else { return }
            while isRunning {
                let jpeg = frame()
                let part = Data("--boundarydonotcross\r\nContent-Type: image/jpeg\r\nContent-Length: \(jpeg.count)\r\n\r\n".utf8) + jpeg + Data("\r\n".utf8)
                guard send(part) else { return }
                Thread.sleep(forTimeInterval: 0.2)
            }
        } else {
            _ = send(Data("HTTP/1.0 404 Not Found\r\n\r\n".utf8))
        }
    }

    /// A drawn picture: the bed, a part growing with progress, and a caption.
    func frame() -> Data {
        let w = 640, h = 480
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return Data() }
        ctx.setFillColor(red: 0.12, green: 0.13, blue: 0.15, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setFillColor(red: 0.35, green: 0.36, blue: 0.38, alpha: 1)
        ctx.fill(CGRect(x: 80, y: 60, width: 480, height: 40))                // bed
        let j = job()
        let f = j?.fraction ?? 0
        ctx.setFillColor(red: 0.2, green: 0.74, blue: 0.67, alpha: 1)
        ctx.fill(CGRect(x: 250, y: 100, width: 140, height: 220 * f))        // the part
        ctx.setFillColor(red: 0.85, green: 0.85, blue: 0.85, alpha: 1)
        ctx.fill(CGRect(x: 300, y: 100 + 220 * f, width: 40, height: 30))   // nozzle
        let caption: String
        if let j {
            caption = "Simulated camera · \(j.name) · layer \(j.layer)/\(j.layers)" + (j.paused ? " · paused" : "")
        } else {
            caption = "Simulated camera · idle · " + Date().formatted(date: .omitted, time: .standard)
        }
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 18, nil),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 1, green: 1, blue: 1, alpha: 1)]
        let text = CTLineCreateWithAttributedString(NSAttributedString(string: caption, attributes: attrs))
        ctx.textPosition = CGPoint(x: 20, y: h - 36)
        CTLineDraw(text, ctx)
        guard let img = ctx.makeImage() else { return Data() }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return Data() }
        CGImageDestinationAddImage(dest, img, [kCGImageDestinationLossyCompressionQuality: 0.7] as CFDictionary)
        CGImageDestinationFinalize(dest)
        return out as Data
    }
}
