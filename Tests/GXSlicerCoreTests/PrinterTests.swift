import Foundation
import Testing
@testable import GXSlicerCore

private let projectRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
private let rodCover = projectRoot.appendingPathComponent("reference/rod_cover.gx")

/// rod_cover.gx with only its first ~40 kB of G-code (start block and first moves), so
/// controller tests upload quickly. Same header, so same temperatures and times.
private let smallGX: Data = {
    let f = try! GX.read(Data(contentsOf: rodCover))
    let cut = f.gcode.prefix(40_000)
    let g = cut.prefix(through: cut.lastIndex(of: 0x0A)!)
    return GX.write(header: f.header, preview: f.preview, gcode: Data(g))
}()

/// Commands that heat, move or start the printer.
private let actingCommands: Set<String> = ["M23", "M24", "M26", "M104", "M140", "G1", "G28"]
private func acting(_ log: [String]) -> [String] {
    log.filter { actingCommands.contains(String($0.split(separator: " ").first ?? "")) }
}

private func startMock(heat: Double = 0.3, print: Double = 1.0) throws -> MockVoxel {
    // Shorter than in the app, so the tests stay quick (the same for every test).
    VoxelClient.gap = 0.3
    VoxelClient.busyRetryDelay = 0.3
    let m = MockVoxel()
    m.timing = .init(heatSeconds: heat, printSeconds: print)
    try m.start()
    return m
}

// MARK: Protocol pieces

@Test func crcMatchesZlib() {
    #expect(CRC32.checksum(Data("123456789".utf8)) == 0xCBF4_3926)
    #expect(CRC32.checksum(Data()) == 0)
}

@Test func blockLayoutMatchesVoxelApp() {
    let b = VoxelProtocol.block(2, Data([1, 2, 3]))
    #expect(b.count == 16 + 4096)
    #expect(Array(b.prefix(16)) == [0x5A, 0x5A, 0xA5, 0xA5, 0, 0, 0, 2, 0, 0, 0, 3] + withUnsafeBytes(of: CRC32.checksum(Data([1, 2, 3])).bigEndian, Array.init))
    #expect(b[16...18] == Data([1, 2, 3]))
    #expect(b.suffix(4093).allSatisfy { $0 == 0 })
}

@Test func replyDetection() {
    #expect(VoxelProtocol.isComplete("CMD M119 Received.\r\nok\r\n"))
    #expect(!VoxelProtocol.isComplete("CMD M119 Received.\r\nLED: ok"))
    #expect(VoxelProtocol.isSuccess("CMD M601 Received.\r\nControl Success.\r\nok\r\n"))
    #expect(!VoxelProtocol.isSuccess("CMD M23 Received.\r\nError: file not found\r\nok"))
}

@Test func fileNamesAreSafe() {
    #expect(VoxelProtocol.safeFileName("rod cover (2)") == "rod_cover__2_.gx")
    #expect(VoxelProtocol.safeFileName("cube.gx") == "cube.gx")
    #expect(VoxelProtocol.safeFileName("../../etc") == ".._.._etc.gx")
}

@Test func addressesAreValidated() {
    #expect(VoxelClient.isIPv4("10.10.100.254"))
    #expect(!VoxelClient.isIPv4("10.10.100"))
    #expect(!VoxelClient.isIPv4("10.10.100.256"))
    #expect(!VoxelClient.isIPv4("printer.local"))
    #expect(throws: PrinterError.self) { try VoxelClient(host: "nope") }
}

@Test func parsesFlashforgeStyleStatus() {
    let s = PrinterStatus.parse(
        m119: "CMD M119 Received.\r\nEndstop: X-max:1 Y-max:0 Z-max:0\r\nMachineStatus: BUILDING_FROM_SD\r\nMoveMode: MOVING\r\nStatus: S:1 L:0 J:0 F:0\r\nLED: 1\r\nCurrentFile: cube.gx\r\nok",
        m105: "CMD M105 Received.\r\nT0:208/210 T1:0/0 B:50/50\r\nok",
        m27: "CMD M27 Received.\r\nSD printing byte 3456/12000\r\nLayer: 12/111\r\nok")
    #expect(s.state == .printing)
    #expect(s.nozzle == 208 && s.nozzleTarget == 210 && s.bed == 50 && s.bedTarget == 50)
    #expect(s.layer == 12 && s.layerTotal == 111)
    #expect(abs((s.progress ?? 0) - 0.288) < 0.001)
    #expect(s.currentFile == "cube.gx")

    let paused = PrinterStatus.parse(m119: "MachineStatus: BUILDING_FROM_SD\nMoveMode: PAUSED", m105: "", m27: "")
    #expect(paused.state == .paused)
    let odd = PrinterStatus.parse(m119: "something new", m105: "garbage", m27: "")
    #expect(odd.state == .unknown("") && odd.nozzle == nil)
}

// MARK: Client against the mock

@Test func statusOpensAndClosesSession() async throws {
    let mock = try startMock()
    defer { mock.stop() }
    let c = try VoxelClient(host: "127.0.0.1", port: mock.port)
    let s = try await c.status()
    #expect(s.state == .ready)
    #expect(s.nozzle == 23 && s.bed == 23)
    #expect(mock.commands == ["M601 S1", "M119", "M105", "M27", "M602"])
}

@Test func uploadStoresIdenticalFile() async throws {
    let mock = try startMock()
    defer { mock.stop() }
    let gx = try Data(contentsOf: rodCover)
    let c = try VoxelClient(host: "127.0.0.1", port: mock.port)
    let seen = ProgressLog()
    try await c.upload(name: "rod cover", gx: gx) { seen.add($0) }
    #expect(mock.files["rod_cover.gx"] == gx)
    #expect(seen.last == 1)
    #expect(acting(mock.commands).isEmpty)          // uploading never heats or starts
    #expect(mock.commands.first == "M601 S1" && mock.commands.contains("M29") && mock.commands.last == "M602")
}

@Test func uploadRefusesUnsafeFile() async throws {
    let mock = try startMock()
    defer { mock.stop() }
    var f = try GX.read(Data(contentsOf: rodCover))
    f.header.nozzleTemp = 280
    let bad = GX.write(header: f.header, preview: f.preview, gcode: f.gcode)
    let c = try VoxelClient(host: "127.0.0.1", port: mock.port)
    await #expect(throws: PrinterError.self) { try await c.upload(name: "bad", gx: bad) { _ in } }
    await #expect(throws: PrinterError.self) { try await c.upload(name: "stl", gx: Data("solid x".utf8)) { _ in } }
    #expect(mock.commands.isEmpty)                   // nothing was even connected
}

@Test func uploadReportsBadBlock() async throws {
    let mock = try startMock()
    defer { mock.stop() }
    mock.failNextBlock = true
    let c = try VoxelClient(host: "127.0.0.1", port: mock.port)
    await #expect(throws: PrinterError.uploadFailed(block: 0)) {
        try await c.upload(name: "x", gx: Data(contentsOf: rodCover)) { _ in }
    }
    #expect(mock.files.isEmpty)
}

@Test func unreachablePrinterFailsQuickly() async throws {
    let c = try VoxelClient(host: "127.0.0.1", port: 1)   // nothing listens on port 1
    let t0 = Date()
    await #expect(throws: PrinterError.self) { _ = try await c.status() }
    #expect(Date().timeIntervalSince(t0) < 9)
}

@Test func mockRefusesCommandsWithoutControl() async throws {
    let mock = try startMock()
    defer { mock.stop() }
    let conn = try VoxelConnection(host: "127.0.0.1", port: mock.port)
    #expect(throws: PrinterError.self) { try conn.command("M23 0:/user/x.gx") }
}

// MARK: Controller: the safety rules

@MainActor
private func onlineController(_ mock: MockVoxel) async -> PrinterController {
    let p = PrinterController()
    p.pollInterval = .milliseconds(100)
    p.printingPollInterval = nil
    await p.connect(host: "127.0.0.1", port: mock.port)
    return p
}

@MainActor
private func waitUntil(_ what: String, _ p: PrinterController? = nil, timeout: Double = 10, _ cond: () -> Bool) async throws {
    let t0 = Date()
    while !cond() {
        if Date().timeIntervalSince(t0) > timeout {
            Issue.record("timed out waiting for \(what): \(String(describing: p?.link)) \(p?.message ?? "-") \(String(describing: p?.status?.state)) \(String(describing: p?.activity))")
            return
        }
        try await Task.sleep(for: .milliseconds(50))
    }
}

@MainActor
@Test func requestingAPrintOnlyAsks() async throws {
    let mock = try startMock()
    defer { mock.stop() }
    let p = await onlineController(mock)
    #expect(p.link == .online)
    p.requestPrint(name: "rod_cover", gx: smallGX)
    guard case .print(let r) = p.pending else { Issue.record("no confirmation asked: \(p.link) \(p.message ?? "-") \(String(describing: p.status?.state))"); return }
    #expect(r.nozzleTemp == 215 && r.bedTemp == 50 && r.printSeconds == 8659)
    try await Task.sleep(for: .milliseconds(300))
    #expect(acting(mock.commands).isEmpty)
    #expect(mock.files.isEmpty)
    p.dismissPending()
    #expect(p.pending == nil)
    p.disconnect()
}

@MainActor
@Test func unsafeFileIsNeverOffered() async throws {
    let mock = try startMock()
    defer { mock.stop() }
    let p = await onlineController(mock)
    var f = try GX.read(Data(contentsOf: rodCover))
    f.header.bedTemp = 120
    p.requestPrint(name: "hot", gx: GX.write(header: f.header, preview: f.preview, gcode: f.gcode))
    #expect(p.pending == nil)
    #expect(p.message?.contains("safety check") == true)
    p.disconnect()
}

@MainActor
@Test func confirmedPrintRunsPauseResumeCancel() async throws {
    let mock = try startMock(heat: 0.3, print: 30)
    defer { mock.stop() }
    let p = await onlineController(mock)

    p.requestPrint(name: "rod_cover", gx: smallGX)
    guard case .print(let r) = p.pending else { Issue.record("no confirmation asked: \(p.link) \(p.message ?? "-") \(String(describing: p.status?.state))"); return }
    p.confirmPrint(r, start: true)
    try await waitUntil("printing", p) { p.status?.state == .printing }
    #expect(mock.commands.contains("M23 0:/user/rod_cover.gx"))
    #expect(p.status?.nozzleTarget == 215)

    // Pause acts straight away.
    await p.pause()
    #expect(p.status?.state == .paused)

    // Resume and cancel only ask until confirmed.
    p.requestResume()
    #expect(p.pending == .resume)
    #expect(!mock.commands.contains("M24"))
    await p.confirmResume()
    #expect(mock.commands.contains("M24"))
    #expect(p.status?.state == .printing)

    p.requestCancel()
    #expect(p.pending == .cancel)
    #expect(!mock.commands.contains("M26"))
    await p.confirmCancel()
    #expect(mock.commands.contains("M26"))
    #expect(p.status?.state == .ready)
    p.disconnect()
}

@MainActor
@Test func uploadOnlyDoesNotStart() async throws {
    let mock = try startMock()
    defer { mock.stop() }
    let p = await onlineController(mock)
    p.requestPrint(name: "rod_cover", gx: smallGX)
    guard case .print(let r) = p.pending else { Issue.record("no confirmation asked: \(p.link) \(p.message ?? "-") \(String(describing: p.status?.state))"); return }
    p.confirmPrint(r, start: false)
    try await waitUntil("upload", p) { mock.files["rod_cover.gx"] != nil && p.activity == .idle }
    #expect(acting(mock.commands).isEmpty)
    #expect(p.status?.state == .ready)
    p.disconnect()
}

@MainActor
@Test func busyPrinterIsNotOfferedAnotherPrint() async throws {
    let mock = try startMock(heat: 0.1, print: 30)
    defer { mock.stop() }
    let p = await onlineController(mock)
    p.requestPrint(name: "a", gx: smallGX)
    guard case .print(let r) = p.pending else { Issue.record("no confirmation asked: \(p.link) \(p.message ?? "-") \(String(describing: p.status?.state))"); return }
    p.confirmPrint(r, start: true)
    try await waitUntil("printing", p) { p.status?.state == .printing }
    p.requestPrint(name: "b", gx: smallGX)
    #expect(p.pending == nil)
    #expect(p.message?.contains("printing") == true)
    p.disconnect()
}

@MainActor
@Test func confirmationCannotBeForged() async throws {
    let mock = try startMock()
    defer { mock.stop() }
    let p = await onlineController(mock)
    // Nothing pending: these do nothing.
    await p.confirmResume()
    await p.confirmCancel()
    p.requestPrint(name: "a", gx: smallGX)
    guard case .print(let real) = p.pending else { Issue.record("no confirmation asked: \(p.link) \(p.message ?? "-")"); return }
    p.dismissPending()
    p.confirmPrint(real, start: true)               // was dismissed: ignored
    try await Task.sleep(for: .milliseconds(300))
    #expect(acting(mock.commands).isEmpty && mock.files.isEmpty)
    p.disconnect()
}

@MainActor
@Test func lostPrinterIsReported() async throws {
    let mock = try startMock()
    let p = await onlineController(mock)
    mock.stop()
    try await waitUntil("lost", timeout: 8) { if case .lost = p.link { true } else { false } }
    p.disconnect()
}

private final class ProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Double] = []
    func add(_ v: Double) { lock.withLock { values.append(v) } }
    var last: Double? { lock.withLock { values.last } }
}

@Test func finishEstimateUsesSlicerTimeThenRealRate() {
    // Just started: the slicer's 60 min.
    #expect(FinishEstimate.remaining(progress: 0, startProgress: 0, elapsed: 5, estimate: 3600) == 3595)
    // Half done after 40 min with no estimate: 40 min more.
    #expect(FinishEstimate.remaining(progress: 0.5, startProgress: 0, elapsed: 2400, estimate: nil) == 2400)
    // Half done after 40 min, slicer said 60: the real rate wins by then.
    #expect(FinishEstimate.remaining(progress: 0.5, startProgress: 0, elapsed: 2400, estimate: 3600) == 2400)
    // Joined halfway, nothing measured yet: no guess.
    #expect(FinishEstimate.remaining(progress: 0.5, startProgress: 0.5, elapsed: 10, estimate: nil) == nil)
}

@MainActor @Test func controllerReportsPrintEvents() async throws {
    // Other tests share the main actor and can hold it for seconds, so the pretend print runs
    // long until the start has been seen, then is made to finish.
    let mock = MockVoxel()
    mock.timing = .init(heatSeconds: 0.2, printSeconds: 600)
    try mock.start()
    defer { mock.stop() }
    let pc = PrinterController()
    var events = [PrinterController.Event]()
    pc.onEvent = { events.append($0) }
    pc.pollInterval = .milliseconds(150)
    pc.printingPollInterval = nil
    await pc.connect(host: "127.0.0.1", port: mock.port)
    mock.startFromPrinterScreen(name: "cube.gx", gx: smallGX)
    for _ in 0..<100 where events.isEmpty { try await Task.sleep(for: .milliseconds(200)) }
    #expect(events.first == .started(name: "cube.gx"))
    #expect(pc.remainingSeconds == nil || pc.remainingSeconds! >= 0)
    mock.timing = .init(heatSeconds: 0.2, printSeconds: 0.01)
    for _ in 0..<100 where !events.contains(.finished(name: "cube.gx")) { try await Task.sleep(for: .milliseconds(200)) }
    pc.disconnect()
    #expect(events.contains(.finished(name: "cube.gx")))
}

@MainActor @Test func reopeningDuringAPrintPicksUpWhereItLeftOff() async throws {
    let mock = MockVoxel()
    mock.timing = .init(heatSeconds: 0.2, printSeconds: 600)
    try mock.start()
    defer { mock.stop() }
    let gx = try Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("samples/cube_20mm.gx"))

    // First run: start a print and remember it.
    var stored: SavedJob?
    let first = PrinterController()
    do { first.onSavedJobChange = { stored = $0 } }
    await first.connect(host: "127.0.0.1", port: mock.port)
    first.requestPrint(name: "cube", gx: gx)
    guard case .print(let request)? = first.pending else { Issue.record("no request"); return }
    first.confirmPrint(request, start: true)
    for _ in 0..<100 where first.status?.state.isActive != true { try await Task.sleep(for: .milliseconds(50)) }
    #expect(stored?.name == "cube.gx" || stored?.name == "cube")
    #expect(stored?.estimate != nil)
    // Quit.
    first.shutDown()
    #expect(stored != nil)
    let started = try #require(stored).started

    // Reopen: the same name, start time and estimate come back.
    let second = PrinterController()
    do { second.savedJob = stored; second.onSavedJobChange = { stored = $0 } }
    await second.connect(host: "127.0.0.1", port: mock.port)
    #expect(second.jobName != nil)
    #expect(second.elapsedSeconds != nil)
    #expect(second.remainingSeconds != nil)
    #expect(stored?.started == started)
    second.disconnect()

    // Reopen after it ended (here: a printer that's idle again): the record is cleared.
    let idle = MockVoxel()
    try idle.start(port: 0)
    defer { idle.stop() }
    stored?.host = "127.0.0.1"
    let third = PrinterController()
    do { third.savedJob = stored; third.onSavedJobChange = { stored = $0 } }
    await third.connect(host: "127.0.0.1", port: idle.port)
    #expect(third.status?.state == .ready)
    #expect(stored == nil)
    // Nothing was started again by reconnecting.
    #expect(mock.commands.filter { $0.hasPrefix("M23") }.count == 1)

    third.disconnect()
}

@Test func conversationsWithOnePrinterNeverOverlap() async throws {
    let mock = MockVoxel()
    try mock.start()
    defer { mock.stop() }
    let a = try VoxelClient(host: "127.0.0.1", port: mock.port)
    let b = try VoxelClient(host: "127.0.0.1", port: mock.port)   // as after a reconnect
    let port = mock.port
    try await withThrowingTaskGroup(of: Void.self) { g in
        for i in 0..<6 {
            g.addTask { _ = try await (i % 2 == 0 ? a : b).status() }
            g.addTask { _ = VoxelClient.identify(host: "127.0.0.1", port: port) }
        }
        try await g.waitForAll()
    }
    // Every M601 S1 is closed by M602 before the next one starts.
    var open = false
    for c in mock.commands {
        if c == "M601 S1" { #expect(!open); open = true }
        if c == "M602" { #expect(open); open = false }
    }
    #expect(!open)
    #expect(!mock.controlHeldElsewhere)
}

// MARK: Files stored on the printer

@Test func fileListIsReadFromFlashforgeLayout() {
    func be(_ n: Int) -> [UInt8] { [UInt8(n >> 24 & 255), UInt8(n >> 16 & 255), UInt8(n >> 8 & 255), UInt8(n & 255)] }
    var d = Data("CMD M661 Received.\r\nok\r\n".utf8)
    d.append(contentsOf: [0x44, 0xA3, 0xA3] + be(2))
    for n in ["/data/cube 20mm.gx", "/data/rod_cover.gx"] {
        let b = Array(n.utf8)
        d.append(contentsOf: [0x3A, 0x3A, 0xA3, 0xA3] + be(b.count) + b)
    }
    #expect(VoxelProtocol.parseFileList(d) == ["cube 20mm.gx", "rod_cover.gx"])
    // Another layout: names are still found.
    let plain = Data("CMD M661 Received.\r\nok\r\n0:/user/a.gx\r\n0:/user/b.g\r\n".utf8)
    #expect(VoxelProtocol.parseFileList(plain) == ["a.gx", "b.g"])
    #expect(VoxelProtocol.parseFileList(Data("CMD M661 Received.\r\nok\r\n".utf8)).isEmpty)
}

@MainActor
@Test func storedFilesAreListedAndPrintOnlyAfterConfirming() async throws {
    let mock = try startMock(heat: 0.1, print: 30)
    defer { mock.stop() }
    let p = await onlineController(mock)
    p.requestPrint(name: "rod_cover", gx: smallGX)
    guard case .print(let r) = p.pending else { Issue.record("no confirmation asked"); return }
    p.confirmPrint(r, start: false)
    try await waitUntil("upload", p) { mock.files["rod_cover.gx"] != nil && p.activity == .idle }

    var started: [(String, Data?)] = []
    p.onStarted = { name, gx, _ in started.append((name, gx)) }
    let files = try await p.storedFiles()
    #expect(files == ["rod_cover.gx"])
    #expect(acting(mock.commands).isEmpty)
    // Listing leaves the printer free for the next conversation.
    _ = try await p.storedFiles()

    p.requestStartStored(name: "rod_cover.gx")
    #expect(p.pending == .startStored("rod_cover.gx"))
    #expect(acting(mock.commands).isEmpty)
    await p.confirmStartStored("rod_cover.gx")
    try await waitUntil("printing", p) { p.status?.state == .printing || p.status?.state == .heating }
    #expect(mock.commands.contains("M23 0:/user/rod_cover.gx"))
    #expect(started.count == 1 && started[0].0 == "rod_cover.gx" && started[0].1 == nil)
    // A second stored print isn't offered while it's busy.
    p.requestStartStored(name: "rod_cover.gx")
    #expect(p.pending == nil)
    p.disconnect()
}

@Test func storedNamesAreSentAsTheyAreButOnlyIfSafe() {
    #expect(VoxelProtocol.isSendableStoredName("cube 20mm.gx"))
    #expect(VoxelProtocol.isSendableStoredName("Teil (2).G"))
    #expect(!VoxelProtocol.isSendableStoredName("a.gx\r\n~M104 S300"))
    #expect(!VoxelProtocol.isSendableStoredName("../a.gx"))
    #expect(!VoxelProtocol.isSendableStoredName("notes.txt"))
    #expect(!VoxelProtocol.isSendableStoredName(""))
}

@MainActor
@Test func aStoredFileWithSpacesStartsByItsExactName() async throws {
    let mock = try startMock(heat: 0.1, print: 30)
    defer { mock.stop() }
    mock.storeFile(name: "cube 20mm.gx", gx: smallGX)
    let p = await onlineController(mock)
    #expect(try await p.storedFiles() == ["cube 20mm.gx"])
    p.requestStartStored(name: "cube 20mm.gx", seconds: 1200)
    await p.confirmStartStored("cube 20mm.gx")
    try await waitUntil("printing", p) { p.status?.state == .printing || p.status?.state == .heating }
    #expect(mock.commands.contains("M23 0:/user/cube 20mm.gx"))
    // A name that could smuggle in another command is never offered.
    p.disconnect()
    let q = await onlineController(mock)
    q.requestStartStored(name: "x.gx\n~M104 S300")
    #expect(q.pending == nil)
    q.disconnect()
}

@MainActor
@Test func quittingMidConversationLeavesThePrinterFree() async throws {
    let mock = try startMock(heat: 0.1, print: 30)
    defer { mock.stop() }
    let p = await onlineController(mock)
    mock.replyDelay = 0.4                       // a slow, busy printer
    let reading = Task { await p.refresh() }    // a status check is under way...
    try await Task.sleep(for: .milliseconds(150))
    let wait = p.stopForQuit(timeout: 10)       // ...when the app quits
    await Task.detached { wait() }.value
    _ = await reading.value
    #expect(!mock.controlHeldElsewhere)
    // The next copy of the app gets control straight away.
    mock.replyDelay = 0
    let q = await onlineController(mock)
    #expect(q.isOnline)
    q.disconnect()
}

@MainActor
@Test func anotherDeviceAtTheAddressIsToldApart() async throws {
    // Nothing listens on this port: the Mac turns the connection down, as a phone that has been
    // given the printer's old address would.
    let mock = try startMock()
    let port = mock.port
    mock.stop()
    let p = PrinterController()
    await p.connect(host: "127.0.0.1", port: port)
    #expect(!p.isOnline)
    #expect(p.addressLooksWrong)
    #expect(p.message?.contains("new address") == true)
    p.disconnect()
    #expect(!p.addressLooksWrong)
    // A printer that answers "busy" is the right device.
    let busy = try startMock()
    defer { busy.stop() }
    busy.controlHeldElsewhere = true
    let q = PrinterController()
    await q.connect(host: "127.0.0.1", port: busy.port)
    #expect(!q.addressLooksWrong)
    q.disconnect()
}

@MainActor
@Test func disconnectingWhileConnectingStaysDisconnected() async throws {
    // The printer is slow to answer; the user presses Disconnect meanwhile, and then the
    // connection attempt fails. The failure must not bring back an error or start retrying.
    let mock = try startMock()
    defer { mock.stop() }
    mock.replyDelay = 2
    mock.controlHeldElsewhere = true
    let p = PrinterController()
    let attempt = Task { await p.connect(host: "127.0.0.1", port: mock.port) }
    try await Task.sleep(for: .milliseconds(300))
    p.disconnect()
    await attempt.value
    #expect(p.link == .off)
    #expect(p.message == nil)
}

@MainActor
@Test func speedChangesOnlyDuringAPrintAndWithinLimits() async throws {
    let mock = try startMock(heat: 0.3, print: 30)
    defer { mock.stop() }
    let p = await onlineController(mock)
    defer { p.disconnect() }
    // Not printing: nothing is sent.
    await p.setSpeed(120)
    #expect(mock.speedPercent == 100)
    #expect(p.speedPercent == 100)
    #expect(!mock.commands.contains { $0.hasPrefix("M220") })
    mock.storeFile(name: "cube.gx", gx: smallGX)
    p.requestStartStored(name: "cube.gx")
    await p.confirmStartStored("cube.gx")
    try await waitUntil("printing", p) { p.status?.state.isActive == true }
    await p.setSpeed(120)
    #expect(mock.speedPercent == 120)
    #expect(p.speedPercent == 120)
    // Out of range is held to the limit.
    await p.setSpeed(400)
    #expect(mock.speedPercent == 150)
    await p.setSpeed(10)
    #expect(mock.speedPercent == 50)
}

@Test func speedSettingOverridesTheMaterialAndIsChecked() {
    var s = PrintSettings()
    #expect(s.printSpeed == 60)
    s.speed = 80
    #expect(s.printSpeed == 80)
    #expect(s.problems.isEmpty)
    if case .value(.number(let v))? = VoxelProfile.overrides(s)["speed_print"] { #expect(v == 80) } else { Issue.record("no speed sent to the slicer") }
    s.speed = 400
    #expect(!s.problems.isEmpty)
    s.use(nil)
    #expect(s.speed == nil)
    // Settings saved before the speed setting existed still load.
    let old = #"{"quality":"standard","material":"pla","infillPercent":15,"infillPattern":"grid","walls":2,"supports":"none","supportsFromBedOnly":true,"adhesion":"skirt"}"#
    #expect((try? JSONDecoder().decode(PrintSettings.self, from: Data(old.utf8)))?.printSpeed == 60)
}

@Test func aPrinterStillSettlingAfterTheLastConversationIsNotBusy() async throws {
    // The Voxel says "Control failed" for a moment after each M602. The next conversation must
    // wait and ask again, not report another program and drop the connection.
    let mock = try startMock()
    defer { mock.stop() }
    let c = try VoxelClient(host: "127.0.0.1", port: mock.port)
    _ = try await c.status()
    mock.refuseNextControl = 1
    _ = try await c.status()                     // refused once, then answered
    #expect(mock.commands.filter { $0 == "M601 S1" }.count == 3)
    #expect(!mock.controlHeldElsewhere)
    // Refused again on the second try: then it really is someone else's, and is reported so.
    mock.refuseNextControl = 2
    await #expect(throws: PrinterError.busy) { try await c.status() }
    #expect(mock.refuseNextControl == 0)
    // And the next conversation follows only after a pause (the Voxel needs a moment).
    let t = Date()
    _ = try await c.status()
    _ = try await c.status()
    #expect(Date().timeIntervalSince(t) >= VoxelClient.gap)
}
