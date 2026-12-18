import Foundation
import Observation

/// Everything the app does with the printer goes through here, and so do the safety rules:
///
/// - Start (heats, homes, prints), resume (reheats, moves) and cancel (can't be undone) only
///   happen through `confirm…` after the app has shown `pending` to the user.
/// - Pause acts at once: it only stops things.
/// - A file is safety-checked (temperatures, coordinates, commands) when it's requested and
///   again just before it's sent. An unsafe file is never sent.
/// - Status polling only reads (M119, M105, M27).
@MainActor
@Observable
public final class PrinterController {
    public enum Link: Equatable {
        case off
        case connecting
        case online
        case lost(String)
    }

    /// A print waiting for the user to say yes.
    public struct PrintRequest: Equatable, Identifiable, Sendable {
        public let id = UUID()
        public let name: String
        public let gx: Data
        public let nozzleTemp: Int
        public let bedTemp: Int
        public let printSeconds: Int
    }

    public enum Confirmation: Equatable, Identifiable {
        case print(PrintRequest)
        /// Print a file already stored on the printer.
        case startStored(String)
        case resume
        case cancel

        public var id: String {
            switch self {
            case .print(let r): "print-\(r.id)"
            case .startStored(let n): "stored-\(n)"
            case .resume: "resume"
            case .cancel: "cancel"
            }
        }
    }

    /// Things worth telling the user about, found by comparing one status reading with the next.
    public enum Event: Equatable, Sendable {
        case started(name: String?)
        case finished(name: String?)
        case cancelled(name: String?)
        case paused, resumed
        case layer(Int, of: Int)
        /// The connection dropped while a print was running.
        case lostDuringPrint
    }

    public enum Activity: Equatable {
        case idle
        case uploading(name: String, progress: Double)
        case sending(String)
    }

    public private(set) var link: Link = .off
    public private(set) var status: PrinterStatus?
    public private(set) var activity: Activity = .idle
    public private(set) var host: String?
    /// The printer's type and name (M115), read once when connecting.
    public private(set) var machine: MachineInfo?
    /// The printer answered "Control failed": another program has it. Retried every few seconds.
    public private(set) var isBusy = false
    /// While busy: the printer still answers status questions without control, so its status,
    /// temperatures and progress are shown. Nothing can be sent until control is free.
    public private(set) var isWatchOnly = false

    /// Status can be shown: connected, or watching a printer another program controls.
    public var canShowStatus: Bool { status != nil && (isOnline || isWatchOnly) }
    public private(set) var port: UInt16 = VoxelProtocol.port
    /// Shown to the user; the latest error or result.
    public var message: String?
    /// The question the app must put to the user before acting.
    public var pending: Confirmation?
    /// When the last print request was made.
    public private(set) var lastFileName: String?

    /// Called on the main actor for each event.
    public var onEvent: (@MainActor (Event) -> Void)?
    /// Called once a print this app started is under way: its name, the file sent (nil for a
    /// file already on the printer) and the slicer's time estimate.
    public var onStarted: (@MainActor (_ name: String, _ gx: Data?, _ seconds: Int?) -> Void)?

    /// The running print's clock, for the finish-time estimate.
    private struct JobClock {
        var name: String?
        var start: Date
        var startProgress: Double
        var fromStart: Bool
        var estimate: Int?
        var pausedTotal: TimeInterval = 0
        var pausedAt: Date?
    }
    private var clock: JobClock? {
        didSet { if oldValue != nil || clock != nil { saveJob() } }
    }

    /// The print Legacy GX Slicer last watched start, kept by the app between launches so that
    /// reopening it during a print shows the same name, start time and finish estimate.
    /// Set it before connecting; `onSavedJobChange` reports every change to store.
    public var savedJob: SavedJob?
    public var onSavedJobChange: ((SavedJob?) -> Void)?

    private func saveJob() {
        let new: SavedJob?
        if let c = clock, c.fromStart, let host {
            new = SavedJob(host: host, name: c.name, started: c.start, estimate: c.estimate,
                           pausedTotal: c.pausedTotal, pausedAt: c.pausedAt)
        } else if clock == nil, status?.state.isActive == true {
            return   // disconnecting mid-print: keep the record for next time
        } else {
            new = nil
        }
        guard new != savedJob else { return }
        savedJob = new
        onSavedJobChange?(new)
    }
    /// Print time from the .gx header of the file Legacy GX Slicer just started.
    private var startedEstimate: (name: String, seconds: Int)?
    /// Print time of a stored file about to be started, when known.
    private var storedEstimate: Int?
    private var cancelRequested = false

    private var client: VoxelClient?
    private var pollTask: Task<Void, Never>?
    private var uploadTask: Task<Void, Never>?
    private var failures = 0
    /// Nothing that looks like this printer is at its address: something else answered there,
    /// or nothing did. The app then looks for the printer elsewhere on the network.
    public private(set) var addressLooksWrong = false
    private func noteFailure(_ error: Error) {
        switch error as? PrinterError {
        case .wrongDevice: addressLooksWrong = true
        case .unreachable: addressLooksWrong = failures >= 3 || link != .online
        default: addressLooksWrong = false
        }
    }
    /// How often the status is read. Each read is a whole conversation (connect, take control,
    /// ask, give control back), and the Voxel's firmware copes badly with many of them, so this
    /// is unhurried, more so during a print: progress there moves slowly anyway.
    public var pollInterval: Duration = .seconds(5)
    public var printingPollInterval: Duration? = .seconds(10)
    /// When the log last said the printer was fine.
    private var lastHeartbeat = Date.distantPast

    public init() {}

    public var isOnline: Bool { link == .online }

    // MARK: Connecting

    /// Checks the printer answers, then keeps reading its status.
    public func connect(host: String, port: UInt16 = VoxelProtocol.port) async {
        disconnect()
        let host = host.trimmingCharacters(in: .whitespaces)
        PrinterLog.write("Connecting to \(host):\(port)")
        var attempt: VoxelClient?
        do {
            let c = try VoxelClient(host: host, port: port)
            attempt = c
            client = c
            self.host = host
            self.port = port
            link = .connecting
            message = nil
            let s = try await c.status()
            guard client === c else { return }
            update(s)
            link = .online
            failures = 0
            addressLooksWrong = false
            machine = try? await c.machineInfo()
            guard client === c else { return }
            startPolling()
        } catch {
            // Replaced meanwhile (Disconnect, or connecting somewhere else): leave the new state alone.
            if let attempt, client !== attempt { return }
            message = error.localizedDescription
            noteFailure(error)
            if case .badAddress = error as? PrinterError { client = nil; link = .off; return }
            link = .lost(error.localizedDescription)
            isBusy = error as? PrinterError == .busy
            if isBusy, let c = client { await watch(c) }
            // Keep trying: a printer that's busy, rebooting or briefly off Wi-Fi comes back by itself.
            startPolling()
        }
    }

    /// Whether a conversation with the printer is under way or queued.
    public var isTalking: Bool { client?.isTalking ?? false }

    /// For quitting without freezing the window: stops now and returns a wait, to run off the
    /// main thread, that ends once the conversation in progress has given control back.
    /// Waits on the printer's own queue, so it also covers a conversation started for a client
    /// that's already been replaced or dropped.
    public func stopForQuit(timeout: TimeInterval = 40) -> @Sendable () -> Void {
        let host = client?.host ?? host, port = client?.port ?? port
        disconnect()
        return {
            guard let host, VoxelClient.isIPv4(host) else { return }
            VoxelClient.waitUntilIdle(host: host, port: port, timeout: timeout)
        }
    }

    /// For quitting: stops, then waits for a conversation in progress to end properly (with
    /// M602), so the printer isn't left thinking a vanished program still controls it.
    public func shutDown(timeout: TimeInterval = 40) {
        stopForQuit(timeout: timeout)()
    }

    public func disconnect() {
        if client != nil { PrinterLog.write("Disconnecting") }
        addressLooksWrong = false
        message = nil
        pollTask?.cancel()
        pollTask = nil
        uploadTask?.cancel()
        uploadTask = nil
        client = nil
        link = .off
        isBusy = false
        isWatchOnly = false
        machine = nil
        activity = .idle
        pending = nil
        clock = nil      // keeps savedJob: the status still says a print was running
        status = nil
    }

    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let active = self.status?.state.isActive ?? false
                let normal = active ? (self.printingPollInterval ?? self.pollInterval) : self.pollInterval
                // Busy with another program: ask gently, it frees up by itself or not at all.
                let wait = self.isBusy ? max(normal, .seconds(15)) : self.failures > 2 ? max(normal, .seconds(5)) : normal
                try? await Task.sleep(for: wait)
                if Task.isCancelled { return }
                await self.refresh()
            }
        }
    }

    /// Reads the status once.
    public func refresh() async {
        guard let c = client else { return }
        do {
            let s = try await c.status()
            guard client === c else { return }
            let before = status?.state
            if failures > 0 { PrinterLog.write("Printer answering again after \(failures) failed check(s)") }
            update(s)
            if s.state != before {
                PrinterLog.write("Printer is \(s.state.title.lowercased())\(s.currentFile.map { ": \($0)" } ?? "")")
            }
            if Date().timeIntervalSince(lastHeartbeat) >= 300 {
                lastHeartbeat = Date()
                var parts = ["Still fine: \(s.state.title.lowercased())"]
                if let p = s.progress, s.state.isActive { parts.append("\(Int(p * 100)) %") }
                if let l = s.layer, let n = s.layerTotal, s.state.isActive { parts.append("layer \(l) of \(n)") }
                if let t = s.nozzle { parts.append("nozzle \(Int(t)) °C") }
                if let b = s.bed { parts.append("bed \(Int(b)) °C") }
                PrinterLog.write(parts.joined(separator: ", "))
            }
            failures = 0
            addressLooksWrong = false
            isBusy = false
            isWatchOnly = false
            if link != .online {
                link = .online
                message = nil
                if machine == nil { machine = try? await c.machineInfo() }
            }
        } catch {
            guard client === c else { return }
            failures += 1
            if failures == 1 || failures % 20 == 0 {
                PrinterLog.write("Status check failed (\(failures) in a row): \(error.localizedDescription)")
            }
            noteFailure(error)
            if case .wrongDevice = error as? PrinterError { message = error.localizedDescription }
            if error as? PrinterError == .busy {
                // Definite answer, not a dropped packet: say so straight away.
                isBusy = true
                message = error.localizedDescription
                if link != .online || failures >= 3 { link = .lost(error.localizedDescription) }
                await watch(c)
                return
            }
            if failures >= 3 { isWatchOnly = false }
            if failures >= 3, link == .online {
                link = .lost(error.localizedDescription)
                if status?.state.isActive == true { onEvent?(.lostDuringPrint) }
            } else if failures >= 3 {
                link = .lost(error.localizedDescription)
            }
        }
    }

    /// The printer is busy with another program: read its status without control, if it allows that.
    private func watch(_ c: VoxelClient) async {
        do {
            let s = try await c.statusWithoutControl()
            guard client === c, isBusy else { return }
            if case .unknown = s.state {
                if isWatchOnly || failures == 1 { PrinterLog.write("Status without control: no answer the app understands") }
                isWatchOnly = false
                return
            }
            if !isWatchOnly { PrinterLog.write("Watching only: the printer answers status without control") }
            update(s)
            isWatchOnly = true
        } catch {
            guard client === c else { return }
            if isWatchOnly || failures == 1 { PrinterLog.write("Status without control refused: \(error.localizedDescription)") }
            isWatchOnly = false
        }
    }

    /// Stores a new status and reports what changed.
    private func update(_ new: PrinterStatus) {
        let old = status
        status = new
        let was = old?.state, now = new.state
        let file = new.currentFile.flatMap { $0.isEmpty ? nil : $0 } ?? old?.currentFile ?? lastFileName
        let wasActive = was?.isActive ?? false
        if old == nil, let saved = savedJob, !now.isActive || !saved.matches(host: host, file: file) {
            // Connected after a print we were watching ended (or to a different one).
            if now == .completed, saved.matches(host: host, file: file) { onEvent?(.finished(name: saved.name)) }
            savedJob = nil
            onSavedJobChange?(nil)
        }
        if now.isActive && !wasActive {
            if old == nil, let saved = savedJob {
                // Reopened during a print this app watched start: carry on where it left off.
                clock = JobClock(name: saved.name, start: saved.started, startProgress: 0, fromStart: true,
                                 estimate: saved.estimate, pausedTotal: saved.pausedTotal,
                                 pausedAt: now == .paused ? (saved.pausedAt ?? Date()) : nil)
                if now != .paused, let at = saved.pausedAt { clock?.pausedTotal += Date().timeIntervalSince(at) }
                lastFileName = lastFileName ?? saved.name
            } else {
                // A print began (or Legacy GX Slicer connected to one already running).
                let fromStart = old != nil || (new.progress ?? 0) < 0.01
                var est: Int?
                if let e = startedEstimate, file == nil || e.name == file || e.name.hasPrefix(file ?? "") { est = e.seconds }
                clock = JobClock(name: file ?? startedEstimate?.name, start: Date(), startProgress: new.progress ?? 0,
                                 fromStart: fromStart, estimate: est)
                if old != nil { onEvent?(.started(name: file)) }
            }
            startedEstimate = nil
            cancelRequested = false
            if old != nil { speedPercent = 100 }
        } else if wasActive && !now.isActive {
            if cancelRequested { onEvent?(.cancelled(name: file)) } else { onEvent?(.finished(name: file)) }
            cancelRequested = false
            clock = nil
        }
        if was == .printing || was == .heating, now == .paused {
            clock?.pausedAt = Date()
            onEvent?(.paused)
        }
        if was == .paused, now == .printing || now == .heating {
            if let at = clock?.pausedAt { clock?.pausedTotal += Date().timeIntervalSince(at) }
            clock?.pausedAt = nil
            onEvent?(.resumed)
        }
        if now.isActive, let l = new.layer, let t = new.layerTotal, t > 0, l != old?.layer {
            onEvent?(.layer(l, of: t))
        }
    }

    /// The running print's file name, from the printer or from when it was started.
    public var jobName: String? {
        guard status?.state.isActive == true else { return nil }
        return status?.currentFile ?? clock?.name
    }

    /// How long the running print has been going, pauses included, when known from its start.
    public var elapsedSeconds: Double? {
        guard status?.state.isActive == true, let c = clock, c.fromStart else { return nil }
        return Date().timeIntervalSince(c.start)
    }

    /// Seconds left in the running print, or nil if there's nothing to go on yet.
    public var remainingSeconds: Double? {
        guard let s = status, s.state.isActive, let c = clock else { return nil }
        let p = s.progress ?? 0
        let now = c.pausedAt ?? Date()
        let elapsed = now.timeIntervalSince(c.start) - c.pausedTotal
        return FinishEstimate.remaining(progress: p, startProgress: c.startProgress, elapsed: elapsed,
                                        estimate: c.fromStart ? c.estimate : nil)
    }

    /// When the running print should finish.
    public var finishDate: Date? {
        guard let r = remainingSeconds, status?.state != .paused else { return nil }
        return Date().addingTimeInterval(r)
    }

    /// Progress worked out from when the print started, for when the printer can't be asked:
    /// it's busy, unreachable, or disconnected. Only for a print Legacy GX Slicer started.
    public struct Estimate: Equatable, Sendable {
        public var name: String?
        public var fraction: Double
        public var elapsed: TimeInterval
        public var remaining: TimeInterval
        public var paused: Bool
        public var finish: Date? { paused ? nil : Date().addingTimeInterval(remaining) }
        /// Past its estimated time: probably done.
        public var probablyDone: Bool { remaining <= 0 }
    }

    public func estimate(now: Date = Date()) -> Estimate? {
        guard !canShowStatus, let j = savedJob, let total = j.estimate, total > 0 else { return nil }
        if let host, host != j.host { return nil }
        let pausedNow = j.pausedAt.map { now.timeIntervalSince($0) } ?? 0
        let elapsed = max(0, now.timeIntervalSince(j.started) - j.pausedTotal - pausedNow)
        // Long past the estimate: it's over, whatever happened. Don't guess any more.
        guard elapsed < Double(total) * 1.5 + 3600 else { return nil }
        return Estimate(name: j.name, fraction: min(elapsed / Double(total), 1), elapsed: elapsed,
                        remaining: max(Double(total) - elapsed, 0), paused: j.pausedAt != nil)
    }

    // MARK: Requests (these only ask)

    /// Checks a sliced file and asks the user to confirm printing it.
    public func requestPrint(name: String, gx: Data) {
        guard isOnline else { message = "Connect to the printer first."; return }
        if let s = status, s.state != .ready, s.state != .completed {
            message = "The printer is \(s.state.title.lowercased()). Wait until it's ready."
            return
        }
        do {
            let f = try GX.read(gx)
            let report = try GCodeCheck.check(gx: gx)
            guard report.ok else {
                message = "Not sent: the safety check found a problem. \(report.issues.first?.description ?? "")"
                return
            }
            pending = .print(PrintRequest(name: VoxelProtocol.safeFileName(name), gx: gx,
                                          nozzleTemp: max(report.maxNozzleTemp, Int(f.header.nozzleTemp)),
                                          bedTemp: max(report.maxBedTemp, Int(f.header.bedTemp)),
                                          printSeconds: Int(f.header.printSeconds)))
        } catch {
            message = "Not sent: \(error.localizedDescription)"
        }
    }

    /// Asks the user to confirm printing a file that's already stored on the printer.
    public func requestStartStored(name: String, seconds: Int? = nil) {
        guard isOnline else { message = "Connect to the printer first."; return }
        guard VoxelProtocol.isSendableStoredName(name) else {
            message = "“\(name)” can't be started from Legacy GX Slicer. Start it from the printer's screen."
            return
        }
        storedEstimate = seconds
        if let s = status, s.state != .ready, s.state != .completed {
            message = "The printer is \(s.state.title.lowercased()). Wait until it's ready."
            return
        }
        pending = .startStored(name)
    }

    /// The files stored on the printer. Read-only.
    public func storedFiles() async throws -> [String] {
        guard isOnline, let c = client else { throw PrinterError.notReady("Connect to the printer first.") }
        return try await c.storedFiles()
    }

    /// The user said yes to printing a stored file: checks the printer is still free, then starts it.
    public func confirmStartStored(_ name: String) async {
        guard pending == .startStored(name), let c = client else { return }
        pending = nil
        activity = .sending("Starting…")
        defer { activity = .idle }
        do {
            let s = try await c.status()
            update(s)
            guard s.state == .ready || s.state == .completed else {
                message = "Not started: the printer is \(s.state.title.lowercased())."
                return
            }
            lastFileName = name
            startedEstimate = storedEstimate.map { (name, $0) }
            try await c.start(storedName: name)
            await refresh()
            message = nil
            onStarted?(name, nil, storedEstimate)
        } catch {
            message = "Couldn't start \(name). \(error.localizedDescription)"
        }
    }

    public func requestResume() {
        guard isOnline, status?.state == .paused else { return }
        pending = .resume
    }

    public func requestCancel() {
        guard isOnline, let s = status?.state, [.printing, .heating, .paused].contains(s) else { return }
        pending = .cancel
    }

    public func dismissPending() { pending = nil }

    // MARK: Speed during a print (acts when the user lets go of the control)

    /// How far the running print's speed can be turned down or up, in percent.
    public nonisolated static let liveSpeedRange = 50...150
    /// The speed factor this app last set for the running print. Back to 100 for each new print.
    public private(set) var speedPercent = 100

    /// Changes the running print's speed. Only for a print under way; the printer keeps the
    /// same path and temperatures, it just moves faster or slower.
    public func setSpeed(_ percent: Int) async {
        let percent = min(max(percent, Self.liveSpeedRange.lowerBound), Self.liveSpeedRange.upperBound)
        guard isOnline, let c = client, status?.state.isActive == true else {
            message = "The speed can only be changed during a print."
            return
        }
        guard percent != speedPercent else { return }
        activity = .sending("Changing speed…")
        defer { activity = .idle }
        do {
            try await c.setSpeed(percent: percent)
            speedPercent = percent
            PrinterLog.write("Speed set to \(percent) %")
            message = nil
        } catch PrinterError.refused(_, let reply) {
            PrinterLog.write("Speed change refused: \(reply)")
            message = "The printer didn't accept the speed change. Its firmware may not support it; change the speed on the printer's screen instead."
        } catch {
            message = "Couldn't change the speed. \(error.localizedDescription)"
        }
    }

    // MARK: Pause (acts at once)

    public func pause() async {
        guard isOnline, let c = client, status?.state == .printing || status?.state == .heating else { return }
        activity = .sending("Pausing…")
        defer { activity = .idle }
        do {
            try await c.pause()
            await refresh()
        } catch {
            message = "Pause failed. \(error.localizedDescription)"
        }
    }

    // MARK: Confirmed actions

    /// The user said yes to `request`. Uploads it, then starts it if `start` is true.
    public func confirmPrint(_ request: PrintRequest, start: Bool) {
        guard pending == .print(request), let c = client else { return }
        pending = nil
        lastFileName = request.name
        uploadTask = Task { [weak self] in
            guard let self else { return }
            self.activity = .uploading(name: request.name, progress: 0)
            defer { self.activity = .idle }
            do {
                try await c.upload(name: request.name, gx: request.gx) { p in
                    Task { @MainActor [weak self] in
                        if case .uploading = self?.activity { self?.activity = .uploading(name: request.name, progress: p) }
                    }
                }
                guard start else {
                    self.message = "\(request.name) is on the printer. Start it from the printer's screen or from Legacy GX Slicer."
                    return
                }
                // The upload took a while: make sure the printer is still free before starting.
                let s = try await c.status()
                self.update(s)
                guard s.state == .ready || s.state == .completed else {
                    self.message = "Uploaded, but not started: the printer is \(s.state.title.lowercased())."
                    return
                }
                self.activity = .sending("Starting…")
                self.startedEstimate = (request.name, request.printSeconds)
                PrinterLog.write("Starting \(request.name)")
                try await c.start(name: request.name)
                await self.refresh()
                self.message = nil
                self.onStarted?(request.name, request.gx, request.printSeconds)
            } catch PrinterError.cancelled {
                self.message = "Upload stopped. Nothing was started."
            } catch is CancellationError {
                self.message = "Upload stopped. Nothing was started."
            } catch {
                self.message = error.localizedDescription
            }
        }
    }

    public func cancelUpload() { uploadTask?.cancel() }

    public func confirmResume() async {
        guard pending == .resume, let c = client else { return }
        pending = nil
        activity = .sending("Resuming…")
        defer { activity = .idle }
        do { try await c.resume(); await refresh() } catch { message = "Resume failed. \(error.localizedDescription)" }
    }

    public func confirmCancel() async {
        guard pending == .cancel, let c = client else { return }
        pending = nil
        activity = .sending("Cancelling…")
        defer { activity = .idle }
        cancelRequested = true
        do { try await c.cancel(); await refresh() } catch { message = "Cancel failed. \(error.localizedDescription)" }
    }
}

extension PrinterStatus.State {
    /// Heating, printing or paused: a print is under way.
    public var isActive: Bool { self == .printing || self == .heating || self == .paused }
}

/// How long a print has left.
public enum FinishEstimate {
    /// - progress: fraction done now; startProgress: fraction done when the clock started.
    /// - elapsed: seconds since the clock started, not counting pauses.
    /// - estimate: the slicer's print time, when the print was watched from its start.
    public static func remaining(progress p: Double, startProgress p0: Double, elapsed: Double, estimate: Int?) -> Double? {
        let p = min(max(p, 0), 1)
        let done = p - p0
        let byRate: Double? = done > 0.01 && elapsed > 30 ? elapsed * (1 - p) / done : nil
        switch (estimate, byRate) {
        case let (e?, r?):
            // Trust the slicer early on, the measured rate as the print goes.
            let w = min(1, done / 0.3)
            return Double(e) * (1 - p) * (1 - w) + r * w
        case let (e?, nil):
            return p < 0.01 ? max(Double(e) - elapsed, 0) : Double(e) * (1 - p)
        case let (nil, r?):
            return r
        default:
            return nil
        }
    }
}

/// A print Legacy GX Slicer watched from its start, remembered between launches.
public struct SavedJob: Codable, Equatable, Sendable {
    public var host: String
    public var name: String?
    public var started: Date
    public var estimate: Int?
    public var pausedTotal: TimeInterval
    public var pausedAt: Date?

    public init(host: String, name: String?, started: Date, estimate: Int?, pausedTotal: TimeInterval, pausedAt: Date?) {
        self.host = host; self.name = name; self.started = started; self.estimate = estimate
        self.pausedTotal = pausedTotal; self.pausedAt = pausedAt
    }

    /// The same printer, the same file (when the printer says which), and not impossibly old.
    public func matches(host: String?, file: String?) -> Bool {
        guard host == self.host, Date().timeIntervalSince(started) < 4 * 24 * 3600 else { return false }
        guard let file, let name else { return true }
        return file == name || name.hasPrefix(file) || file.hasPrefix(name)
    }
}
