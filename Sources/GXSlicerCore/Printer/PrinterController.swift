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
        case resume
        case cancel

        public var id: String {
            switch self {
            case .print(let r): "print-\(r.id)"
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
    public private(set) var port: UInt16 = VoxelProtocol.port
    /// Shown to the user; the latest error or result.
    public var message: String?
    /// The question the app must put to the user before acting.
    public var pending: Confirmation?
    /// When the last print request was made.
    public private(set) var lastFileName: String?

    /// Called on the main actor for each event.
    public var onEvent: (@MainActor (Event) -> Void)?

    /// The running print's clock, for the finish-time estimate.
    private struct JobClock {
        var start: Date
        var startProgress: Double
        var fromStart: Bool
        var estimate: Int?
        var pausedTotal: TimeInterval = 0
        var pausedAt: Date?
    }
    private var clock: JobClock?
    /// Print time from the .gx header of the file Legacy GX Slicer just started.
    private var startedEstimate: (name: String, seconds: Int)?
    private var cancelRequested = false

    private var client: VoxelClient?
    private var pollTask: Task<Void, Never>?
    private var uploadTask: Task<Void, Never>?
    private var failures = 0
    public var pollInterval: Duration = .seconds(2)

    public init() {}

    public var isOnline: Bool { link == .online }

    // MARK: Connecting

    /// Checks the printer answers, then keeps reading its status.
    public func connect(host: String, port: UInt16 = VoxelProtocol.port) async {
        disconnect()
        let host = host.trimmingCharacters(in: .whitespaces)
        do {
            let c = try VoxelClient(host: host, port: port)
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
            machine = try? await c.machineInfo()
            guard client === c else { return }
            startPolling()
        } catch {
            message = error.localizedDescription
            if case .badAddress = error as? PrinterError { client = nil; link = .off; return }
            link = .lost(error.localizedDescription)
            isBusy = error as? PrinterError == .busy
            // Keep trying: a printer that's busy, rebooting or briefly off Wi-Fi comes back by itself.
            startPolling()
        }
    }

    /// For a printer stuck on "Control failed" after a program quit without letting go: sends
    /// M602 (release control) and tries again. Doesn't move or heat anything.
    public func releaseControl() async {
        guard let c = client else { return }
        try? await c.releaseControl()
        await refresh()
    }

    public func disconnect() {
        pollTask?.cancel()
        pollTask = nil
        uploadTask?.cancel()
        uploadTask = nil
        client = nil
        link = .off
        isBusy = false
        machine = nil
        status = nil
        activity = .idle
        pending = nil
        clock = nil
    }

    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                try? await Task.sleep(for: self.failures > 2 ? .seconds(5) : self.pollInterval)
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
            update(s)
            failures = 0
            isBusy = false
            if link != .online {
                link = .online
                message = nil
                if machine == nil { machine = try? await c.machineInfo() }
            }
        } catch {
            guard client === c else { return }
            failures += 1
            if error as? PrinterError == .busy {
                // Definite answer, not a dropped packet: say so straight away.
                isBusy = true
                message = error.localizedDescription
                if link != .online || failures >= 3 { link = .lost(error.localizedDescription) }
                return
            }
            if failures >= 3, link == .online {
                link = .lost(error.localizedDescription)
                if status?.state.isActive == true { onEvent?(.lostDuringPrint) }
            } else if failures >= 3 {
                link = .lost(error.localizedDescription)
            }
        }
    }

    /// Stores a new status and reports what changed.
    private func update(_ new: PrinterStatus) {
        let old = status
        status = new
        let was = old?.state, now = new.state
        let file = new.currentFile.flatMap { $0.isEmpty ? nil : $0 } ?? old?.currentFile ?? lastFileName
        let wasActive = was?.isActive ?? false
        if now.isActive && !wasActive {
            // A print began (or Legacy GX Slicer connected to one already running).
            let fromStart = old != nil || (new.progress ?? 0) < 0.01
            var est: Int?
            if let e = startedEstimate, file == nil || e.name == file || e.name.hasPrefix(file ?? "") { est = e.seconds }
            clock = JobClock(start: Date(), startProgress: new.progress ?? 0, fromStart: fromStart, estimate: est)
            startedEstimate = nil
            cancelRequested = false
            if old != nil { onEvent?(.started(name: file)) }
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

    public func requestResume() {
        guard isOnline, status?.state == .paused else { return }
        pending = .resume
    }

    public func requestCancel() {
        guard isOnline, let s = status?.state, [.printing, .heating, .paused].contains(s) else { return }
        pending = .cancel
    }

    public func dismissPending() { pending = nil }

    // MARK: Pause (acts at once)

    public func pause() async {
        guard let c = client, status?.state == .printing || status?.state == .heating else { return }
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
                try await c.start(name: request.name)
                await self.refresh()
                self.message = nil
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
