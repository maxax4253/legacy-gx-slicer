import Foundation
import Testing
@testable import JustPrintCore

@Test func discoveryFindsTheSimulatedPrinter() async throws {
    let mock = MockPeripherals(name: "Voxel (test)")
    try mock.start()
    defer { mock.stop() }
    let found = await PrinterDiscovery.search(seconds: 0.6, targets: [.init(host: "127.0.0.1", port: mock.discoveryPort)],
                                              scanSubnet: false)
    #expect(found == [FoundPrinter(host: "127.0.0.1", name: "Voxel (test)", port: VoxelProtocol.port)])
}

@Test func discoveryNamesIgnoreJunk() {
    #expect(PrinterDiscovery.printerName(in: Array("Voxel\0\0\0".utf8)) == "Voxel")
    #expect(PrinterDiscovery.printerName(in: [0, 0, 0]) == nil)
    #expect(PrinterDiscovery.printerName(in: [0xFF, 0x01, 0]) == nil)
}

@Test func splitterFindsFramesAcrossChunks() {
    var s = MJPEGFrameSplitter()
    let a = Data([0xFF, 0xD8, 1, 2, 3, 0xFF, 0xD9]), b = Data([0xFF, 0xD8, 9, 0xFF, 0xD9])
    let stream = Data("--b\r\nContent-Type: image/jpeg\r\n\r\n".utf8) + a + Data("\r\n--b\r\n\r\n".utf8) + b
    var frames = [Data]()
    // Feed it a few bytes at a time.
    var i = stream.startIndex
    while i < stream.endIndex {
        let j = min(i + 3, stream.endIndex)
        frames += s.add(stream.subdata(in: i..<j))
        i = j
    }
    #expect(frames == [a, b])
}

@Test func cameraSnapshotAndStreamFromTheSimulatedPrinter() async throws {
    let mock = MockPeripherals()
    try mock.start()
    defer { mock.stop() }
    let jpeg = try await PrinterCamera.snapshot(host: "127.0.0.1", port: mock.cameraPort)
    #expect(jpeg.starts(with: [0xFF, 0xD8]))

    // Read a little of the stream and split out frames.
    let url = try #require(PrinterCamera.streamURL(host: "127.0.0.1", port: mock.cameraPort))
    let (bytes, _) = try await URLSession.shared.bytes(from: url)
    var splitter = MJPEGFrameSplitter()
    var frames = 0
    var chunk = Data()
    for try await b in bytes {
        chunk.append(b)
        if chunk.count >= 4096 { frames += splitter.add(chunk).count; chunk.removeAll() }
        if frames >= 2 { break }
    }
    #expect(frames >= 2)
}

@Test func timelapseMakesAVideo() async throws {
    let mock = MockPeripherals()
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("jp-tl-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    let rec = try TimelapseRecorder(folder: dir.appendingPathComponent("frames"))
    for _ in 0..<6 { try rec.add(jpeg: mock.frame()) }
    let video = try await rec.makeVideo(to: dir.appendingPathComponent("t.mp4"))
    let size = try FileManager.default.attributesOfItem(atPath: video.path)[.size] as? Int ?? 0
    #expect(size > 1000)
}
