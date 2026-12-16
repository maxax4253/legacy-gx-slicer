import Foundation
import Testing
@testable import GXSlicerCore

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

@Test func machineInfoParsesTheM115Reply() {
    let reply = "CMD M115 Received.\r\nMachine Type: Monoprice Voxel\r\nMachine Name: Garage Voxel\r\nFirmware: v2.2.1\r\nok\r\n"
    let info = MachineInfo.parse(reply)
    #expect(info?.type == "Monoprice Voxel")
    #expect(info?.name == "Garage Voxel")
    #expect(info?.firmware == "v2.2.1")
    #expect(info?.displayName == "Garage Voxel")
    #expect(MachineInfo.parse("CMD M115 Received.\r\nok\r\n") == nil)
    #expect(MachineInfo.parse("HTTP/1.1 400 Bad Request\r\n") == nil)
}

@Test func identifyAsksTheSimulatedPrinterItsName() async throws {
    let mock = MockVoxel()
    mock.machineName = "Voxel (test)"
    try mock.start()
    defer { mock.stop() }
    let port = mock.port
    let info = await Task.detached { VoxelClient.identify(host: "127.0.0.1", port: port) }.value
    #expect(info?.name == "Voxel (test)")
    #expect(info?.type == "Monoprice Voxel")
    // Read-only: only taking control, asking and letting go.
    #expect(mock.commands == ["M601 S1", "M115", "M602"])
    let found = await PrinterDiscovery.lookUp(host: "127.0.0.1", port: port)
    #expect(found?.name == "Voxel (test)")
}

@Test func identifyIgnoresThingsThatArentPrinters() async {
    // Nothing listens on port 1.
    let info = await Task.detached { VoxelClient.identify(host: "127.0.0.1", port: 1, timeout: 0.5) }.value
    #expect(info == nil)
}

@Test func controllerReadsThePrinterName() async throws {
    let mock = MockVoxel()
    mock.machineName = "Workbench Voxel"
    try mock.start()
    defer { mock.stop() }
    let c = await PrinterController()
    await c.connect(host: "127.0.0.1", port: mock.port)
    #expect(await c.machine?.displayName == "Workbench Voxel")
    await c.disconnect()
}

@Test func cameraNeverUsesTheControlPort() async throws {
    #expect(!PrinterCamera.isUsable(port: 8899))
    #expect(PrinterCamera.isUsable(port: 8080))
    #expect(!PrinterCamera.isUsable(port: 0))
    let mock = MockPeripherals()
    try mock.start()
    defer { mock.stop() }
    // Finds the camera's port among several, and skips 8899 even if asked.
    let found = await PrinterCamera.find(host: "127.0.0.1", ports: [1, 8899, mock.cameraPort], timeout: 2)
    #expect(found == mock.cameraPort)
    let none = await PrinterCamera.find(host: "127.0.0.1", ports: [1], timeout: 1)
    #expect(none == nil)
}

@Test func busyPrinterIsRecognisedAndRecovers() async throws {
    let mock = MockVoxel()
    mock.controlHeldElsewhere = true
    try mock.start()
    defer { mock.stop() }
    let c = await PrinterController()
    await c.connect(host: "127.0.0.1", port: mock.port)
    #expect(await c.isBusy)
    #expect(await !c.isOnline)
    // Nothing but M601 was sent while busy: no M602 that could take control from someone else.
    // (The status question after it is asked without control, so it can't take any.)
    #expect(mock.commands.first == "M601 S1")
    #expect(!mock.commands.contains("M602"))
    // Still listed by discovery, without a name.
    let port = mock.port
    #expect(await Task.detached { VoxelClient.identify(host: "127.0.0.1", port: port) }.value != nil)
    // Once the printer is free (restarted), the app reconnects by itself.
    mock.controlHeldElsewhere = false
    await c.refresh()
    #expect(await c.isOnline)
    #expect(await !c.isBusy)
    #expect(await c.machine?.name == "Voxel (simulated)")
    await c.disconnect()
}

@Test func shuttingDownFinishesTheConversation() async throws {
    let mock = MockVoxel()
    try mock.start()
    defer { mock.stop() }
    let c = await PrinterController()
    await c.connect(host: "127.0.0.1", port: mock.port)
    #expect(await c.isOnline)
    // Quit while a status check is under way: it must still end with M602.
    let poll = Task { await c.refresh() }
    await c.shutDown()
    _ = await poll.value
    try await Task.sleep(for: .milliseconds(100))
    #expect(!mock.controlHeldElsewhere)
    #expect(mock.commands.last == "M602")
}

@MainActor @Test func busyPrinterCanStillBeWatched() async throws {
    let mock = MockVoxel()
    mock.timing = .init(heatSeconds: 0.1, printSeconds: 600)
    try mock.start()
    defer { mock.stop() }
    // Something else started a print and holds control; the printer answers status without control.
    mock.startFromPrinterScreen(name: "other.gx", gx: try Data(contentsOf: URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("samples/cube_20mm.gx")))
    mock.controlHeldElsewhere = true
    mock.answersStatusWithoutControl = true
    let c = PrinterController()
    await c.connect(host: "127.0.0.1", port: mock.port)
    #expect(c.isBusy)
    #expect(c.isWatchOnly)
    #expect(c.canShowStatus)
    #expect(!c.isOnline)
    #expect(c.status?.state.isActive == true)
    #expect(c.jobName == "other.gx")
    // Nothing that needs control is offered or sent.
    c.requestCancel()
    #expect(c.pending == nil)
    await c.pause()
    #expect(!mock.commands.contains("M25"))
    #expect(!mock.commands.contains("M602"))   // never "lets go" of someone else's control
    // When control is free again, it's a normal connection.
    mock.controlHeldElsewhere = false
    await c.refresh()
    #expect(c.isOnline)
    #expect(!c.isWatchOnly)
    c.disconnect()
}

@MainActor @Test func busyPrinterThatWontAnswerShowsNoStatus() async throws {
    let mock = MockVoxel()
    try mock.start()
    defer { mock.stop() }
    mock.controlHeldElsewhere = true
    mock.answersStatusWithoutControl = false
    let c = PrinterController()
    await c.connect(host: "127.0.0.1", port: mock.port)
    #expect(c.isBusy)
    #expect(!c.isWatchOnly)
    #expect(!c.canShowStatus)
    c.disconnect()
}

// MARK: - Camera servers that aren't proper web servers

/// A one-port server that sends `reply` to whoever connects, after reading their request.
private final class RawServer: @unchecked Sendable {
    let fd: Int32
    let port: UInt16
    init(reply: @escaping @Sendable () -> Data) throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = 0
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard ok == 0, listen(fd, 4) == 0 else { throw POSIXError(.EADDRINUSE) }
        var bound = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &bound) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) }
        }
        port = UInt16(bigEndian: bound.sin_port)
        self.fd = fd
        Thread.detachNewThread {
            while true {
                let c = accept(fd, nil, nil)
                guard c >= 0 else { return }
                var buf = [UInt8](repeating: 0, count: 2048)
                _ = read(c, &buf, buf.count)
                let d = reply()
                _ = d.withUnsafeBytes { write(c, $0.baseAddress, d.count) }
                Thread.sleep(forTimeInterval: 0.2)
                close(c)
            }
        }
    }
    func stop() { close(fd) }
}

@Test func cameraWithoutProperHeadersStillGivesPictures() async throws {
    // Frames back to back with only a length line, no HTTP status line at all.
    let jpeg = Data([0xFF, 0xD8, 1, 2, 3, 0xFF, 0xD9])
    let server = try RawServer { Data("Content-Length: 7\r\nX-Timestamp: 1\r\n\r\n".utf8) + jpeg + jpeg }
    defer { server.stop() }
    let probe = await PrinterCamera.probe(host: "127.0.0.1", port: server.port, timeout: 2)
    #expect(probe == .picture(jpeg))
    let found = await PrinterCamera.search(host: "127.0.0.1", ports: [server.port], timeout: 2)
    #expect(found.found == server.port)
}

@Test func cameraPortsSayWhatWentWrong() async throws {
    let page = try RawServer { Data("HTTP/1.1 404 Not Found\r\n\r\nnope".utf8) }
    defer { page.stop() }
    let closedPort: UInt16 = 1            // nothing listens there
    let (found, results) = await PrinterCamera.search(host: "127.0.0.1", ports: [closedPort, page.port], timeout: 2)
    #expect(found == nil)
    #expect(results.first { $0.port == closedPort }?.probe == .refused)
    #expect(results.first { $0.port == page.port }?.probe == .notAPicture("HTTP/1.1 404 Not Found"))
    let text = PrinterCamera.describe(results)
    #expect(text.contains("port 1: turned the connection down"))
    #expect(text.contains("404 Not Found"))
}

@Test @MainActor func liveStreamFromTheSimulatedCamera() async throws {
    let mock = MockPeripherals()
    try mock.start()
    defer { mock.stop() }
    final class Got: @unchecked Sendable { var frames = 0; var states: [MJPEGStream.State] = [] }
    let got = Got()
    let stream = MJPEGStream(onFrame: { _ in got.frames += 1 }, onState: { got.states.append($0) })
    stream.start(host: "127.0.0.1", port: mock.cameraPort)
    for _ in 0..<40 where got.frames < 2 { try await Task.sleep(for: .milliseconds(100)) }
    stream.stop()
    #expect(got.frames >= 2)
    #expect(got.states.contains(.live))

    // A closed port reports why.
    let dead = MJPEGStream(onFrame: { _ in }, onState: { got.states.append($0) })
    got.states = []
    dead.start(host: "127.0.0.1", port: 1)
    for _ in 0..<40 where !got.states.contains(where: { if case .failed = $0 { true } else { false } }) {
        try await Task.sleep(for: .milliseconds(100))
    }
    #expect(got.states.contains(.failed("The camera turned the connection down. Nothing is listening on port 1.")))
}

// MARK: - Never leaving the printer locked

@Test func slowPrinterAlwaysGetsControlBack() async throws {
    let mock = MockVoxel()
    try mock.start()
    defer { mock.stop() }
    // Slower than discovery's 2-second check: it used to hang up before control was given back.
    mock.replyDelay = 2.5
    let info = VoxelClient.identify(host: "127.0.0.1", port: mock.port, timeout: 2)
    #expect(info?.name == mock.machineName)
    #expect(mock.commands.last == "M602")
    #expect(!mock.controlHeldElsewhere)
    mock.replyDelay = 0
    let c = try VoxelClient(host: "127.0.0.1", port: mock.port)
    _ = try await c.status()            // still free for the next program
}

@MainActor @Test func lockedPrinterShowsEstimatedProgress() async throws {
    let mock = MockVoxel()
    try mock.start()
    defer { mock.stop() }
    mock.controlHeldElsewhere = true
    let c = PrinterController()
    let started = Date().addingTimeInterval(-1800)
    c.savedJob = SavedJob(host: "127.0.0.1", name: "bracket.gx", started: started, estimate: 3600,
                          pausedTotal: 0, pausedAt: nil)
    await c.connect(host: "127.0.0.1", port: mock.port)
    #expect(c.isBusy)
    let e = try #require(c.estimate())
    #expect(abs(e.fraction - 0.5) < 0.01)
    #expect(e.name == "bracket.gx")
    #expect(abs(e.remaining - 1800) < 5)
    #expect(!e.probablyDone)
    // Disconnecting keeps the estimate; reconnecting to a free printer shows live status instead.
    c.disconnect()
    #expect(c.estimate() != nil)
    mock.controlHeldElsewhere = false
    await c.connect(host: "127.0.0.1", port: mock.port)
    #expect(c.canShowStatus)
    #expect(c.estimate() == nil)
    c.disconnect()
    // Long past its estimate: no more guessing.
    c.savedJob = SavedJob(host: "127.0.0.1", name: "old.gx", started: Date().addingTimeInterval(-6 * 3600),
                          estimate: 3600, pausedTotal: 0, pausedAt: nil)
    #expect(c.estimate() == nil)
}
