import AppKit
import Foundation
import GXSlicerCore
import UserNotifications

// MARK: - Simulated printer

extension AppState {
    /// Starts the pretend printer (and its discovery answer and camera) if it isn't running.
    @discardableResult
    func startSimulatedPrinter() throws -> MockVoxel {
        let m = mock ?? MockVoxel()
        if mock == nil { try m.start(); mock = m }
        if mockPeripherals == nil {
            let p = MockPeripherals()
            p.job = { [weak m] in m?.simulatedJob }
            try p.start()
            mockPeripherals = p
        }
        return m
    }

    /// Sets up what happens on printer events, and reconnects to the remembered printer.
    /// Called once at launch.
    func watchPrinter() {
        printer.onEvent = { [weak self] e in self?.handle(e) }
        printer.onStarted = { [weak self] name, gx, seconds in self?.recordPrintStarted(name: name, gx: gx, seconds: seconds) }
        // The print this app started, so reopening mid-print shows its name, time and finish estimate.
        if let data = UserDefaults.standard.data(forKey: "runningPrint") {
            printer.savedJob = try? JSONDecoder().decode(SavedJob.self, from: data)
        }
        printer.onSavedJobChange = { job in
            if let job, let data = try? JSONEncoder().encode(job) {
                UserDefaults.standard.set(data, forKey: "runningPrint")
            } else {
                UserDefaults.standard.removeObject(forKey: "runningPrint")
            }
        }
        reconnectAtLaunch()
    }

    /// Like other slicers: the last printer comes back by itself. Connecting only reads its status.
    /// If it isn't at its old address (a router can hand out a new one), look for it by name.
    func reconnectAtLaunch() {
        guard !useSimulatedPrinter, remembersPrinter, VoxelClient.isIPv4(printerIP) else { return }
        Task {
            await printer.connect(host: printerIP)
            checkForCamera()          // the camera has its own port: it works even if control doesn't
            if printer.isOnline, let name = printer.machine?.displayName { rememberedPrinterName = name }
            keepLookingForPrinter()
        }
    }

    /// While the saved address leads nowhere (or to some other device), searches the network for
    /// the printer every so often and switches to it once found. Searching only asks devices that
    /// answer on the printer's port for their name; it never controls anything.
    func keepLookingForPrinter() {
        findPrinterTask?.cancel()
        findPrinterTask = Task { [weak self] in
            var pause: Duration = .seconds(3)
            while !Task.isCancelled {
                guard let self, !self.useSimulatedPrinter, self.remembersPrinter else { return }
                if self.printer.link != .off, !self.printer.isOnline, self.printer.addressLooksWrong,
                   !self.isSearchingPrinters, await self.findMovedPrinter() {
                    pause = .seconds(3)
                } else if !self.printer.isOnline, self.printer.addressLooksWrong {
                    pause = min(pause * 2, .seconds(60))
                } else {
                    pause = .seconds(5)
                }
                try? await Task.sleep(for: pause)
            }
        }
    }

    /// One search; true if the printer was found at a new address and the app switched to it.
    private func findMovedPrinter() async -> Bool {
        let old = printerIP
        isSearchingPrinters = true
        PrinterLog.write("Looking for \(rememberedPrinterName ?? "the printer") on the network (\(old) doesn't lead to it)")
        let found = await PrinterDiscovery.search(skipAsking: [old])
        isSearchingPrinters = false
        searchedOnce = true
        guard !Task.isCancelled, printerIP == old, !printer.isOnline else { return false }
        let elsewhere = found.filter { $0.host != old }
        foundPrinters = found
        // Its saved name first. Otherwise the one printer around, if it has no other name (a
        // printer busy with another program can't say its name).
        let match = elsewhere.first { $0.name != nil && $0.name == rememberedPrinterName }
            ?? (elsewhere.count == 1 && (elsewhere[0].name == nil || rememberedPrinterName == nil) ? elsewhere.first : nil)
        guard let match else {
            PrinterLog.write("Not found yet (\(found.count) printer(s) answered)")
            return false
        }
        PrinterLog.write("Found it at \(match.host); switching from \(old)")
        connect(to: match)
        return true
    }

    /// Stop reconnecting at launch and drop the saved printer.
    func forgetPrinter() {
        findPrinterTask?.cancel()
        findPrinterTask = nil
        cameraRecheckTask?.cancel()
        cameraRecheckTask = nil
        printer.disconnect()
        remembersPrinter = false
        rememberedPrinterName = nil
        foundCameraPort = nil
    }
}

// MARK: - Finding printers

extension AppState {
    func searchPrinters() {
        guard !isSearchingPrinters else { return }
        isSearchingPrinters = true
        Task {
            defer { isSearchingPrinters = false; searchedOnce = true }
            if useSimulatedPrinter {
                do {
                    try startSimulatedPrinter()
                    guard let port = mockPeripherals?.discoveryPort else { return }
                    foundPrinters = await PrinterDiscovery.search(seconds: 0.8, targets: [.init(host: "127.0.0.1", port: port)],
                                                                  scanSubnet: false)
                } catch {
                    printer.message = "The simulated printer couldn't start. \(error.localizedDescription)"
                }
            } else {
                // Don't send questions to the printer already connected; it's listed anyway.
                let connected: Set<String> = printer.link != .off ? Set([printer.host].compactMap { $0 }) : []
                var found = await PrinterDiscovery.search(skipAsking: connected)
                if let host = printer.host, printer.isOnline, let i = found.firstIndex(where: { $0.host == host }),
                   found[i].name == nil {
                    found[i].name = printer.machine?.displayName
                    found[i].type = printer.machine?.type
                }
                // A printer busy with another program can't say its name; use the saved one.
                for i in found.indices where found[i].name == nil && found[i].host == printerIP {
                    found[i].name = rememberedPrinterName
                }
                foundPrinters = found
            }
        }
    }

    func connect(to found: FoundPrinter) {
        if !useSimulatedPrinter {
            printerIP = found.host
            if let name = found.name { rememberedPrinterName = name }
        }
        connectPrinter()
        if findPrinterTask == nil { keepLookingForPrinter() }
    }

    /// "Add by IP address": checks a printer answers there, then connects.
    func connect(toAddress ip: String) {
        let ip = ip.trimmingCharacters(in: .whitespaces)
        guard VoxelClient.isIPv4(ip) else { return }
        Task {
            if let p = await PrinterDiscovery.lookUp(host: ip) {
                if !foundPrinters.contains(where: { $0.host == p.host }) { foundPrinters.insert(p, at: 0) }
                connect(to: p)
            } else {
                printer.message = "No printer answered at \(ip). Check the address on the printer's screen (Settings › Wi-Fi) and that this Mac is on the same Wi-Fi."
            }
        }
    }
}

// MARK: - Camera

extension AppState {
    /// Where the camera is: the pretend one, or the printer's address on the camera port.
    var cameraAddress: (host: String, port: UInt16)? {
        if useSimulatedPrinter {
            guard let p = mockPeripherals?.cameraPort, p != 0 else { return nil }
            return ("127.0.0.1", p)
        }
        guard let host = printer.host ?? (VoxelClient.isIPv4(printerIP) ? printerIP : nil) else { return nil }
        if cameraPort != 0 {
            guard PrinterCamera.isUsable(port: cameraPort), let p = UInt16(exactly: cameraPort) else { return nil }
            return (host, p)
        }
        guard let p = foundCameraPort else { return nil }
        return (host, p)
    }

    /// The printer's address, for looking for its camera.
    private var cameraHost: String? {
        useSimulatedPrinter ? nil : printer.host ?? (VoxelClient.isIPv4(printerIP) ? printerIP : nil)
    }

    /// After connecting: is there a camera? Only reads (asks the usual camera ports for a picture,
    /// never the printer's control port). Printers without one get no camera button.
    func checkForCamera(force: Bool = false) {
        if useSimulatedPrinter || cameraPort != 0 { cameraAvailability = .available; return }
        if !force, cameraAvailability == .available || cameraAvailability == .checking { return }
        guard let host = cameraHost else { return }
        // A recheck while none is found stays quiet, so the camera button doesn't flicker.
        if cameraAvailability != .none { cameraAvailability = .checking }
        Task {
            let (port, results) = await PrinterCamera.search(host: host)
            guard cameraHost == host else { return }
            cameraReport = PrinterCamera.describe(results)
            if let port { foundCameraPort = port } else { cameraAvailability = .none; recheckCameraLater() }
        }
    }

    /// The camera can be switched on at the printer at any time (and some printers switch it off
    /// when restarted), so while none is found, look again every minute. Asking a port nothing
    /// listens on costs the printer nothing; the control port is never touched.
    private func recheckCameraLater() {
        guard cameraRecheckTask == nil else { return }
        cameraRecheckTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard let self, !Task.isCancelled else { return }
                guard self.cameraAvailability == .none, self.cameraHost != nil,
                      self.printer.isOnline || self.printer.isWatchOnly else { break }
                self.checkForCamera(force: true)
            }
            self?.cameraRecheckTask = nil
        }
    }

    var hasCamera: Bool { cameraAvailability != .none }

    /// The printer's address for the camera, whether or not the app has control of the printer.
    var cameraAddressHost: String? { useSimulatedPrinter ? "127.0.0.1" : cameraHost }

    func toggleCamera() {
        if showCamera { closeCamera() } else { openCamera(auto: false) }
    }

    func openCamera(auto: Bool) {
        if showCamera { return }
        showCamera = true
        cameraAutoShown = auto
        startCamera()
    }

    func closeCamera() {
        showCamera = false
        cameraAutoShown = false
        stopCamera()
    }

    func startCamera() {
        if cameraPort != 0 && !PrinterCamera.isUsable(port: cameraPort) {
            cameraState = .failed("Port \(cameraPort) is the printer's control port, not its camera. Set the camera port to Automatic.")
            return
        }
        // Automatic: find which port the camera answers on, the first time.
        if !useSimulatedPrinter, cameraPort == 0, foundCameraPort == nil {
            guard let host = cameraHost else { cameraState = .failed("Connect to the printer first."); return }
            guard !isFindingCamera else { return }
            isFindingCamera = true
            cameraState = .connecting
            Task {
                let (port, results) = await PrinterCamera.search(host: host)
                isFindingCamera = false
                cameraReport = PrinterCamera.describe(results)
                guard showCamera else { return }
                if let port {
                    foundCameraPort = port
                    startCamera()
                } else {
                    cameraAvailability = .none
                    recheckCameraLater()
                    cameraState = .failed("No picture from \(host). \(PrinterCamera.describe(results)).")
                }
            }
            return
        }
        guard let a = cameraAddress else {
            cameraState = .failed("Connect to the printer first.")
            return
        }
        let stream = cameraStream ?? MJPEGStream(
            onFrame: { [weak self] data in
                self?.cameraFrame = data
                self?.cameraImage = NSImage(data: data)
            },
            onState: { [weak self] s in self?.cameraState = s })
        cameraStream = stream
        stream.start(host: a.host, port: a.port)
    }

    func stopCamera() {
        cameraStream?.stop()
        cameraState = .stopped
    }

    /// Saves the current picture to Pictures › Legacy GX Slicer.
    func saveSnapshot() {
        Task {
            var jpeg = cameraFrame
            if jpeg == nil, let a = cameraAddress {
                jpeg = try? await PrinterCamera.snapshot(host: a.host, port: a.port)
            }
            guard let jpeg else { errorMessage = "No picture from the camera yet."; return }
            do {
                let dir = try Self.folder(in: .picturesDirectory)
                let url = dir.appendingPathComponent("\(Self.stamp()).jpg")
                try jpeg.write(to: url)
                printer.message = "Snapshot saved to Pictures › Legacy GX Slicer."
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } catch {
                errorMessage = "Couldn't save the snapshot. \(error.localizedDescription)"
            }
        }
    }

    static func folder(in dir: FileManager.SearchPathDirectory) throws -> URL {
        let base = try FileManager.default.url(for: dir, in: .userDomainMask, appropriateFor: nil, create: true)
        let url = base.appendingPathComponent("Legacy GX Slicer", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func stamp(_ d: Date = Date()) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return f.string(from: d)
    }
}

// MARK: - Print events: camera, timelapse, notifications

extension AppState {
    func handle(_ event: PrinterController.Event) {
        switch event {
        case .started(let name):
            if cameraAtPrintStart && hasCamera { openCamera(auto: true) }
            if timelapseOn && hasCamera { beginTimelapse(name: name ?? "print") }
        case .layer(let n, let total):
            // The first few layers are the ones to watch; then the auto-shown camera closes itself.
            if cameraAutoShown, n >= 4 { closeCamera() }
            if timelapse != nil { addTimelapseFrame() }
            _ = total
        case .finished(let name):
            Notifier.post(title: "Print finished", body: "\(name ?? "Your print") is done. Let the bed cool before removing it.")
            recordPrintEnded(.finished)
            finishTimelapse()
        case .cancelled(let name):
            Notifier.post(title: "Print cancelled", body: "\(name ?? "The print") was cancelled.")
            recordPrintEnded(.cancelled)
            finishTimelapse()
        case .paused:
            Notifier.post(title: "Print paused", body: "The printer is paused. Resume it from Legacy GX Slicer or the printer.")
        case .resumed:
            break
        case .lostDuringPrint:
            Notifier.post(title: "Lost touch with the printer",
                          body: "Legacy GX Slicer can't reach the Voxel. The print may still be running; check the printer.")
        }
    }

    private func beginTimelapse(name: String) {
        do {
            let dir = try Self.folder(in: .moviesDirectory).appendingPathComponent(".frames-\(UUID().uuidString)")
            timelapse = (try TimelapseRecorder(folder: dir), name, Date())
            addTimelapseFrame()
        } catch {
            printer.message = "Timelapse couldn't start. \(error.localizedDescription)"
        }
    }

    private func addTimelapseFrame() {
        guard let t = timelapse, let a = cameraAddress else { return }
        Task {
            let live = cameraState == .live ? cameraFrame : nil
            let jpeg: Data? = if let live { live } else { (try? await PrinterCamera.snapshot(host: a.host, port: a.port)) ?? cameraFrame }
            if let jpeg { try? t.recorder.add(jpeg: jpeg) }
        }
    }

    private func finishTimelapse() {
        guard let t = timelapse else { return }
        timelapse = nil
        guard t.recorder.frameCount >= 2 else { try? FileManager.default.removeItem(at: t.recorder.folder); return }
        isSavingTimelapse = true
        Task {
            defer { isSavingTimelapse = false }
            do {
                let base = t.name.replacingOccurrences(of: ".gx", with: "")
                let url = try Self.folder(in: .moviesDirectory).appendingPathComponent("\(base) \(Self.stamp(t.started)).mp4")
                _ = try await t.recorder.makeVideo(to: url)
                try? FileManager.default.removeItem(at: t.recorder.folder)
                Notifier.post(title: "Timelapse saved", body: "\(url.lastPathComponent) is in Movies › Legacy GX Slicer.")
                printer.message = "Timelapse saved to Movies › Legacy GX Slicer."
            } catch {
                printer.message = "The timelapse couldn't be saved. \(error.localizedDescription)"
            }
        }
    }
}

// MARK: - Notifications

enum Notifier {
    /// Notifications need a real app bundle (not a bare `swift run`).
    private static var available: Bool { Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app" }

    static func requestPermission() {
        guard available else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    static func post(title: String, body: String) {
        guard available else { return }
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        c.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }
}
