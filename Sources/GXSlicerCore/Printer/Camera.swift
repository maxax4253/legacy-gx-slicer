import AVFoundation
import CoreGraphics
import Foundation
import ImageIO

/// The printer's camera. Flashforge-family printers serve it the mjpg-streamer way:
/// a stream at `/?action=stream` and single pictures at `/?action=snapshot`, on port 8080.
/// (The port is on the real-printer checklist; it can be changed in the app.)
public enum PrinterCamera {
    public static let defaultPort: UInt16 = 8080
    /// Ports tried, in order, when the camera port is left on Automatic.
    public static let usualPorts: [UInt16] = [8080, 80, 8081, 8000]

    /// The printer's control port must never be used for the camera: it takes one connection at a
    /// time, so a web request there blocks the app's status checks and looks like a disconnect.
    public static func isUsable(port: Int) -> Bool {
        port > 0 && port <= 65535 && port != Int(VoxelProtocol.port)
    }

    /// Tries each port for a camera picture (all at once, a few seconds each) and returns the first
    /// that answers with a JPEG, in the order of `ports`. Only reads.
    public static func find(host: String, ports: [UInt16] = usualPorts, timeout: Double = 3) async -> UInt16? {
        let candidates = ports.filter { isUsable(port: Int($0)) }
        let working = await withTaskGroup(of: UInt16?.self) { group in
            for p in candidates {
                group.addTask { (try? await snapshot(host: host, port: p, timeout: timeout)) != nil ? p : nil }
            }
            var ok = Set<UInt16>()
            for await p in group { if let p { ok.insert(p) } }
            return ok
        }
        return candidates.first { working.contains($0) }
    }

    public static func streamURL(host: String, port: UInt16) -> URL? {
        URL(string: "http://\(host):\(port)/?action=stream")
    }

    public static func snapshotURL(host: String, port: UInt16) -> URL? {
        URL(string: "http://\(host):\(port)/?action=snapshot")
    }

    /// One picture from the camera, as JPEG data.
    public static func snapshot(host: String, port: UInt16, timeout: Double = 5) async throws -> Data {
        guard let url = snapshotURL(host: host, port: port) else { throw URLError(.badURL) }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await URLSession.shared.data(for: req)
        guard (response as? HTTPURLResponse)?.statusCode == 200, data.starts(with: [0xFF, 0xD8]) else {
            throw URLError(.cannotDecodeContentData)
        }
        return data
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
public final class MJPEGStream: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    public enum State: Equatable, Sendable { case connecting, live, failed(String), stopped }

    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var splitter = MJPEGFrameSplitter()
    private let onFrame: @MainActor (Data) -> Void
    private let onState: @MainActor (State) -> Void
    private var sawFrame = false

    public init(onFrame: @escaping @MainActor (Data) -> Void, onState: @escaping @MainActor (State) -> Void) {
        self.onFrame = onFrame
        self.onState = onState
    }

    public func start(url: URL) {
        stop()
        sawFrame = false
        splitter = MJPEGFrameSplitter()
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let s = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        session = s
        task = s.dataTask(with: url)
        task?.resume()
        let report = onState
        Task { @MainActor in report(.connecting) }
    }

    public func stop() {
        task?.cancel()
        session?.invalidateAndCancel()
        task = nil
        session = nil
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard session === self.session else { return }
        let frames = splitter.add(data)
        guard let last = frames.last else { return }
        let first = !sawFrame
        sawFrame = true
        let deliver = onFrame, report = onState
        Task { @MainActor in
            if first { report(.live) }
            deliver(last)
        }
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard session === self.session else { return }
        let report = onState
        let message: String
        if let e = error as? URLError, e.code == .cancelled { return }
        if let error { message = error.localizedDescription } else { message = "The camera stopped sending pictures." }
        Task { @MainActor in report(.failed(message)) }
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
