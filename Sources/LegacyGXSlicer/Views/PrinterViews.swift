import GXSlicerCore
import SwiftUI

// MARK: - Connect panel

/// Pick a printer from the ones found on the network, like other modern slicers: click it and
/// it's connected, and it comes back by itself next time. Typing an address is a fallback.
struct ConnectPanel: View {
    @Environment(AppState.self) private var state
    @State private var ipDraft = ""
    @State private var showAddress = false
    @State private var showCamera = false
    @State private var showReplies = false

    var body: some View {
        @Bindable var state = state
        let printer = state.printer
        VStack(alignment: .leading, spacing: 10) {
            PrinterList()

            if let m = printer.message, printer.link != .online, !printer.isBusy {
                Text(m).font(.caption).foregroundStyle(Theme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if printer.isBusy {
                BusyNote()
            }

            if printer.isOnline {
                Divider()
                PrinterFilesSection()
            }
            Button { state.showHistory = true } label: { Label("Print History…", systemImage: "clock.arrow.circlepath") }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .help("Past prints, with their settings; print one again (⌘Y)")
            Divider()

            if !state.useSimulatedPrinter {
                DisclosureGroup("Add by IP address", isExpanded: $showAddress) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            TextField("192.168.1.20", text: $ipDraft)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 13).monospacedDigit())
                                .onSubmit { state.connect(toAddress: ipDraft) }
                            Button("Add") { state.connect(toAddress: ipDraft) }
                                .disabled(!VoxelClient.isIPv4(ipDraft.trimmingCharacters(in: .whitespaces)))
                        }
                        Text("Only needed if your printer isn't listed. The Voxel shows its address under Settings (gear) › Wi-Fi.")
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.top, 4)
                }
                .font(.caption)
            }

            DisclosureGroup("Camera", isExpanded: $showCamera) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text("Port").font(.caption).foregroundStyle(.secondary)
                        TextField("Automatic", text: cameraPortText)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 90)
                            .disabled(state.useSimulatedPrinter)
                        if let p = state.foundCameraPort, state.cameraPort == 0 {
                            Text("found on \(String(p))").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if state.cameraAvailability == .none {
                        HStack(spacing: 6) {
                            Text("No camera found. If your printer has one, switch it on in the printer's own settings (it can switch off after a restart). The camera button comes back by itself within a minute.")
                                .font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Button("Check Again") { state.checkForCamera(force: true) }
                        }
                        if let r = state.cameraReport {
                            Text(r.prefix(1).uppercased() + r.dropFirst() + ".")
                                .font(.caption).foregroundStyle(.secondary)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    } else if state.cameraAvailability == .checking {
                        Text("Looking for a camera…").font(.caption).foregroundStyle(.secondary)
                    }
                    Text("Leave empty to find it automatically. Port 8899 is the printer's control port and is never used for the camera.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 4)
            }
            .font(.caption)

            if printer.canShowStatus, let s = printer.status {
                DisclosureGroup("Printer replies", isExpanded: $showReplies) {
                    ScrollView {
                        Text(([printer.machine?.raw].compactMap { $0 } + [s.raw]).joined(separator: "\n\n"))
                            .font(.system(size: 10, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(6)
                    }
                    .frame(height: 160)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
                }
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
                .help("What the printer last said to M115, M119, M105 and M27. Useful for checking a new printer.")
            }

            Divider()

            HStack {
                if state.developerMode {
                    Toggle("Simulated printer", isOn: $state.useSimulatedPrinter)
                        .toggleStyle(.checkbox)
                        .help("Development only: a pretend Voxel inside Legacy GX Slicer. Nothing is sent anywhere.")
                }
                Spacer()
                if printer.link != .off {
                    Button("Disconnect") { state.disconnectPrinter() }
                }
                if !state.useSimulatedPrinter && state.remembersPrinter {
                    Button("Forget") { state.forgetPrinter() }
                        .help("Stop reconnecting to \(state.printerAddressLabel) when the app opens")
                }
            }

            Text("Connecting only reads the printer's status. Legacy GX Slicer asks before it starts, resumes or cancels a print.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .controlSize(.small)
        .onAppear { ipDraft = state.printerIP }
    }

    /// The camera port as text: empty means Automatic.
    private var cameraPortText: Binding<String> {
        Binding(
            get: { state.cameraPort == 0 ? "" : String(state.cameraPort) },
            set: { text in
                let t = text.trimmingCharacters(in: .whitespaces)
                if t.isEmpty || t.lowercased() == "automatic" { state.cameraPort = 0 }
                else if let n = Int(t) { state.cameraPort = n }
            })
    }
}

extension PrinterController.Link {
    var color: Color {
        switch self {
        case .off: .secondary.opacity(0.6)
        case .connecting: .yellow
        case .online: Theme.accent
        case .lost: Theme.warning
        }
    }

    var title: String {
        switch self {
        case .off: "Not connected"
        case .connecting: "Connecting…"
        case .online: "Connected"
        case .lost: "Can't reach the printer"
        }
    }
}

/// The printers on the network. Click one to connect. Looks again every few seconds while open
/// and not connected, so a printer that's just been switched on shows up by itself.
private struct PrinterList: View {
    @Environment(AppState.self) private var state

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Printers").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                Spacer()
                if state.isSearchingPrinters {
                    ProgressView().controlSize(.mini)
                } else {
                    Button { state.searchPrinters() } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(.borderless)
                        .help("Look for printers again")
                }
            }
            ForEach(rows) { p in row(p) }
            if rows.isEmpty {
                Text(state.isSearchingPrinters || !state.searchedOnce
                     ? "Looking for printers on your Wi-Fi…"
                     : "No printers found yet. Check the printer is switched on and on the same Wi-Fi as this Mac.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, 4)
            }
        }
        .task(id: state.useSimulatedPrinter) {
            if state.useSimulatedPrinter { state.foundPrinters = [] }
            while !Task.isCancelled {
                if !state.printer.isOnline || !state.searchedOnce { state.searchPrinters() }
                try? await Task.sleep(for: .seconds(15))
            }
        }
    }

    /// Found printers, with the connected one first even if the search didn't list it.
    private var rows: [FoundPrinter] {
        var list = state.foundPrinters
        if !state.useSimulatedPrinter, let host = state.printer.host, state.printer.link != .off,
           !list.contains(where: { $0.host == host }) {
            list.insert(FoundPrinter(host: host, name: state.printer.machine?.displayName ?? state.rememberedPrinterName,
                                     type: state.printer.machine?.type, port: state.printer.port), at: 0)
        }
        return list
    }

    private func isCurrent(_ p: FoundPrinter) -> Bool {
        state.printer.link != .off && (state.useSimulatedPrinter || state.printer.host == p.host)
    }

    @ViewBuilder private func row(_ p: FoundPrinter) -> some View {
        let current = isCurrent(p)
        let link = current ? state.printer.link : .off
        Button {
            if !current || !state.printer.isOnline { state.connect(to: p) }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "printer.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(current ? Theme.accent : .secondary)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 1) {
                    Text(p.name ?? "Printer").font(.system(size: 12, weight: .semibold))
                    Text(subtitle(p, current: current))
                        .font(.system(size: 10).monospacedDigit()).foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                switch link {
                case .online: Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.accent)
                case .connecting: ProgressView().controlSize(.mini)
                case .lost: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning)
                case .off: Text("Connect").font(.caption.weight(.medium)).foregroundStyle(Theme.accent)
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .contentShape(Rectangle())
            .background(current ? AnyShapeStyle(Theme.accent.opacity(0.12)) : AnyShapeStyle(.quaternary.opacity(0.4)),
                        in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .help(current ? state.printer.link.title : "Connect to \(p.name ?? p.host)")
    }

    private func subtitle(_ p: FoundPrinter, current: Bool) -> String {
        var parts = [state.useSimulatedPrinter ? "on this Mac" : p.host]
        if current, let s = state.printer.status, state.printer.isOnline { parts.append(s.state.title) }
        else if current, let s = state.printer.status, state.printer.isWatchOnly { parts.append("\(s.state.title) · watching only") }
        else if current, let e = state.printer.estimate() { parts.append(e.probablyDone ? "probably finished" : "printing · \(Int(e.fraction * 100)) % (estimated)") }
        else if current, state.printer.isBusy { parts.append("not taking connections · retrying") }
        else if current, case .lost = state.printer.link { parts.append("can't reach it") }
        else if let t = p.type, t != p.name { parts.append(t) }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Printer button (bottom left)

struct PrinterButton: View {
    @Environment(AppState.self) private var state

    var body: some View {
        Button {
            state.select(.connect)
        } label: {
            Image(systemName: "printer.fill")
                .font(.system(size: 17, weight: .medium))
                .frame(width: 44, height: 44)
                .contentShape(Circle())
                .overlay(alignment: .topTrailing) {
                    Circle().fill(state.printer.link.color)
                        .frame(width: 9, height: 9)
                        .offset(x: -7, y: 7)
                }
        }
        .buttonStyle(.plain)
        .floatingPanel(Circle())
        .help("Printer: \(state.printer.link.title)")
        .accessibilityLabel("Printer")
    }
}

// MARK: - Status bar (bottom)

struct StatusBar: View {
    @Environment(AppState.self) private var state

    var body: some View {
        // Ticks so an estimated progress keeps moving while the printer isn't answering.
        TimelineView(.periodic(from: .now, by: 10)) { _ in bar }
    }

    private var bar: some View {
        let printer = state.printer
        let s = printer.status
        return HStack(spacing: 16) {
            HStack(spacing: 7) {
                Circle().fill(dotColor).frame(width: 8, height: 8)
                Text(headline)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(minWidth: 150, alignment: .leading)
            Divider().frame(height: 16)
            TempReadout(symbol: "flame", label: "Nozzle", value: s?.nozzle, target: s?.nozzleTarget)
            TempReadout(symbol: "square.fill", label: "Bed", value: s?.bed, target: s?.bedTarget)
            Divider().frame(height: 16)
            ProgressView(value: progress ?? 0)
                .frame(minWidth: 120, maxWidth: 260)
                .tint(Theme.accent)
            Text(progressText)
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
            if let e = printer.estimate(), let done = e.finish, !e.probablyDone {
                Text("done ≈ \(done.formatted(date: .omitted, time: .shortened))")
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .lineLimit(1)
                    .help("Estimated from when the print started; live status comes back when the printer answers.")
            } else if let done = printer.finishDate {
                Text("done ≈ \(done.formatted(date: .omitted, time: .shortened))")
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .lineLimit(1)
                    .help(printer.remainingSeconds.map { "About \(duration(Int($0))) left" } ?? "")
            }
            Spacer(minLength: 0)
            if state.hasCamera || state.showCamera {
                Button { state.toggleCamera() } label: {
                    Image(systemName: state.showCamera ? "video.fill" : "video")
                }
                .help(state.showCamera ? "Hide the camera" : "Show the printer's camera")
                .disabled(state.cameraAddressHost == nil && !state.showCamera)
            }
            if state.printer.isOnline, state.printer.status?.state.isActive == true {
                SpeedButton()
            }
            pauseResumeButton
            cancelButton
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 16)
        .frame(height: 44)
        .floatingPanel(Capsule())
    }

    private var dotColor: Color {
        let p = state.printer
        if !p.canShowStatus, p.estimate() != nil { return Theme.accent.opacity(0.6) }
        guard p.canShowStatus else { return p.link.color }
        if p.isWatchOnly { return .orange }
        switch p.status?.state {
        case .printing, .heating: return Theme.accent
        case .paused: return .yellow
        default: return Theme.accent.opacity(0.6)
        }
    }

    private var headline: String {
        let p = state.printer
        switch p.activity {
        case .uploading(let name, _): return "Sending \(name)"
        case .sending(let what): return what
        case .idle: break
        }
        guard p.canShowStatus, let s = p.status else {
            if let e = p.estimate() {
                let what = e.probablyDone ? "Probably finished" : e.paused ? "Paused" : "Printing"
                return [what, e.name].compactMap { $0 }.joined(separator: " · ")
            }
            if p.isBusy { return "Printer not taking connections · retrying" }
            return p.link == .off ? "No printer connected" : p.link.title
        }
        let watching = p.isWatchOnly ? " · watching only" : ""
        switch s.state {
        case .printing, .heating, .paused:
            if let f = p.jobName { return "\(s.state.title) · \(f)\(watching)" }
            return s.state.title + watching
        default:
            return "\(s.state.title) · \(state.printerAddressLabel)\(watching)"
        }
    }

    private var progress: Double? {
        let p = state.printer
        if case .uploading(_, let v) = p.activity { return v }
        if let e = p.estimate() { return e.fraction }
        guard let s = p.status, [.printing, .heating, .paused].contains(s.state) else { return nil }
        return s.progress
    }

    private var progressText: String {
        let p = state.printer
        if case .uploading(_, let v) = p.activity { return "\(Int(v * 100)) % sent" }
        if let e = p.estimate() {
            var parts = ["≈ \(Int(e.fraction * 100)) %"]
            if e.elapsed >= 60 { parts.append("\(duration(Int(e.elapsed))) in") }
            return parts.joined(separator: " · ")
        }
        guard let s = p.status, [.printing, .heating, .paused].contains(s.state) else { return "—" }
        var parts: [String] = []
        if let v = s.progress { parts.append("\(Int(v * 100)) %") }
        if let l = s.layer, let t = s.layerTotal, t > 0 { parts.append("layer \(l) of \(t)") }
        if let e = p.elapsedSeconds, e >= 60 { parts.append("\(duration(Int(e))) in") }
        return parts.isEmpty ? "—" : parts.joined(separator: " · ")
    }

    @ViewBuilder private var pauseResumeButton: some View {
        let p = state.printer
        if p.status?.state == .paused {
            Button { p.requestResume() } label: { Image(systemName: "play.fill") }
                .help("Resume (asks first: the nozzle reheats and the head moves)")
                .disabled(p.activity != .idle)
        } else {
            Button { Task { await p.pause() } } label: { Image(systemName: "pause.fill") }
                .help("Pause now")
                .disabled(!(p.status?.state == .printing || p.status?.state == .heating) || p.activity != .idle || !p.isOnline)
        }
    }

    @ViewBuilder private var cancelButton: some View {
        let p = state.printer
        if case .uploading = p.activity {
            Button { p.cancelUpload() } label: { Image(systemName: "xmark") }
                .help("Stop sending (nothing will be started)")
        } else {
            Button { p.requestCancel() } label: { Image(systemName: "xmark") }
                .help("Cancel the print (asks first)")
                .disabled(!p.isOnline || ![.printing, .heating, .paused].contains(p.status?.state ?? .ready) || p.activity != .idle)
        }
    }
}

private struct TempReadout: View {
    let symbol: String
    let label: String
    let value: Double?
    let target: Double?

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).font(.system(size: 11)).foregroundStyle(.secondary)
            Text(text).font(.system(size: 12).monospacedDigit())
        }
        .help(label)
    }

    private var text: String {
        guard let v = value else { return "—°" }
        if let t = target, t > 0 { return "\(Int(v.rounded()))/\(Int(t.rounded()))°" }
        return "\(Int(v.rounded()))°"
    }
}

// MARK: - Messages and confirmations

/// A small message above the status bar for printer results and errors.
struct PrinterMessage: View {
    @Environment(AppState.self) private var state

    var body: some View {
        if let m = state.printer.message, state.printer.link == .online {
            HStack(spacing: 8) {
                Image(systemName: "info.circle").foregroundStyle(.secondary)
                Text(m).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                Button { state.printer.message = nil } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
            }
            .frame(maxWidth: 520)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .floatingPanel(Capsule())
        }
    }
}

extension View {
    /// The questions Legacy GX Slicer must ask before it starts, resumes or cancels.
    func printerConfirmations(_ state: AppState) -> some View {
        let p = state.printer
        return self.alert(
            alertTitle(p.pending),
            // SwiftUI closes the alert (calls this setter) before running the button's action,
            // so the setter must not clear `pending`: each button confirms or dismisses itself.
            isPresented: Binding(get: { p.pending != nil }, set: { _ in }),
            presenting: p.pending
        ) { c in
            switch c {
            case .print(let r):
                Button("Print") { p.confirmPrint(r, start: true) }
                Button("Send Without Starting") { p.confirmPrint(r, start: false) }
                Button("Cancel", role: .cancel) { p.dismissPending() }
            case .startStored(let name):
                Button("Print") { Task { await p.confirmStartStored(name) } }
                Button("Cancel", role: .cancel) { p.dismissPending() }
            case .resume:
                Button("Resume") { Task { await p.confirmResume() } }
                Button("Stay Paused", role: .cancel) { p.dismissPending() }
            case .cancel:
                Button("Cancel Print", role: .destructive) { Task { await p.confirmCancel() } }
                Button("Keep Printing", role: .cancel) { p.dismissPending() }
            }
        } message: { c in
            switch c {
            case .print(let r):
                Text("""
                \(state.printerAddressLabel) will heat the nozzle to \(r.nozzleTemp) °C and the bed to \(r.bedTemp) °C, \
                home, and print for about \(duration(r.printSeconds)).

                Make sure the bed is clear and filament is loaded.
                """)
            case .startStored:
                Text("""
                \(state.printerAddressLabel) will heat up, home and print this file from its own storage, \
                with the temperatures it was sliced with.

                Make sure the bed is clear and filament is loaded.
                """)
            case .resume:
                Text("The nozzle will heat up again and the head will move back to the print.")
            case .cancel:
                Text("The print stops and can't be resumed.")
            }
        }
    }
}

private func alertTitle(_ c: PrinterController.Confirmation?) -> String {
    switch c {
    case .print(let r): "Print “\(r.name)”?"
    case .startStored(let n): "Print “\(n)” from the printer?"
    case .resume: "Resume printing?"
    case .cancel: "Cancel this print?"
    case nil: ""
    }
}

func duration(_ s: Int) -> String {
    let h = s / 3600, m = (s % 3600 + 30) / 60
    return h > 0 ? "\(h) h \(m) min" : "\(max(m, 1)) min"
}

/// Shown while the printer refuses connections: what's going on, calmly, and what to do.
private struct BusyNote: View {
    @Environment(AppState.self) private var state
    @State private var showWhy = false

    var body: some View {
        let p = state.printer
        VStack(alignment: .leading, spacing: 6) {
            if p.isWatchOnly {
                Label("Watching only: live status shows, but nothing can be sent until the printer is free.", systemImage: "eye")
                    .font(.caption.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
            } else if p.estimate() != nil {
                Label("The printer isn't answering right now, so progress is estimated from when the print started. Live status comes back by itself.",
                      systemImage: "clock")
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Label("The printer isn't taking connections right now. Legacy GX Slicer keeps trying.", systemImage: "arrow.clockwise")
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
            }
            DisclosureGroup("Why, and how to fix it", isExpanded: $showWhy) {
                Text("The Voxel lets one program control it at a time, and it says another one has control. Close FlashPrint or a phone app if one is connected. If nothing else is, the printer is holding on to an old connection: it lets go only when it's switched off and on. Wait until the print has finished before doing that. The camera doesn't need control, so it keeps working.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
            }
            .font(.caption)
        }
    }
}

/// Turns the running print's speed down or up. The change is sent when the slider is let go.
private struct SpeedButton: View {
    @Environment(AppState.self) private var state
    @State private var open = false
    @State private var draft = 100.0
    @State private var sendTask: Task<Void, Never>?

    var body: some View {
        let p = state.printer
        Button { draft = Double(p.speedPercent); open.toggle() } label: {
            HStack(spacing: 3) {
                Image(systemName: "gauge.with.dots.needle.50percent")
                if p.speedPercent != 100 {
                    Text("\(p.speedPercent) %").font(.system(size: 11, weight: .medium).monospacedDigit())
                }
            }
        }
        .help("Print speed: \(p.speedPercent) %")
        .disabled(p.activity != .idle)
        .popover(isPresented: $open, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Print speed").font(.headline)
                    Spacer()
                    Text("\(Int(draft)) %").font(.system(size: 13, weight: .semibold).monospacedDigit())
                }
                Slider(value: $draft,
                       in: Double(PrinterController.liveSpeedRange.lowerBound)...Double(PrinterController.liveSpeedRange.upperBound),
                       step: 10)
                    .onChange(of: draft) { _, v in
                        // Sent once the slider has been still for a moment (mouse or keyboard),
                        // so a drag sends one change, not one for every step passed.
                        sendTask?.cancel()
                        sendTask = Task {
                            try? await Task.sleep(for: .milliseconds(600))
                            guard !Task.isCancelled, Int(v) != p.speedPercent else { return }
                            await p.setSpeed(Int(v))
                        }
                    }
                HStack {
                    Button("Normal (100 %)") { draft = 100 }
                        .disabled(p.speedPercent == 100 && draft == 100)
                    Spacer()
                    if p.activity != .idle { ProgressView().controlSize(.small) }
                }
                .controlSize(.small)
                Text("Changes only this print, straight away. Same path and temperatures, just faster or slower. Going much faster can make prints rougher.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
            .frame(width: 280)
        }
    }
}
