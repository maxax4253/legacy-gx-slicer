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
