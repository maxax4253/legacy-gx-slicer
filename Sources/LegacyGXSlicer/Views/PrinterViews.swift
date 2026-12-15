import GXSlicerCore
import SwiftUI

// MARK: - Connect panel

struct ConnectPanel: View {
    @Environment(AppState.self) private var state
    @State private var ipDraft = ""
    @State private var showReplies = false

    var body: some View {
        @Bindable var state = state
        let printer = state.printer
        VStack(alignment: .leading, spacing: 10) {
            FoundPrintersList()
            VStack(alignment: .leading, spacing: 4) {
                Text("Printer IP address").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                TextField("10.10.100.254", text: $ipDraft)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 13).monospacedDigit())
                    .disabled(state.useSimulatedPrinter)
                    .onSubmit(connect)
                Text("If it isn't found above: on the Voxel, Settings (gear) › Wi-Fi shows the address.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Toggle("Use a simulated printer", isOn: $state.useSimulatedPrinter)
                .toggleStyle(.checkbox)
                .help("A pretend Voxel inside Legacy GX Slicer, for trying everything without a printer. Nothing is sent anywhere.")

            HStack {
                LinkBadge(link: printer.link)
                Spacer()
                if printer.link == .off || isLost {
                    Button("Connect", action: connect)
                        .keyboardShortcut(.defaultAction)
                        .disabled(!state.useSimulatedPrinter && !VoxelClient.isIPv4(ipDraft.trimmingCharacters(in: .whitespaces)))
                } else {
                    Button("Disconnect") { state.disconnectPrinter() }
                }
            }

            if let m = printer.message, printer.link != .online {
                Text(m).font(.caption).foregroundStyle(Theme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if printer.isOnline, let s = printer.status {
                Divider()
                DisclosureGroup("Printer replies", isExpanded: $showReplies) {
                    ScrollView {
                        Text(s.raw)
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
                .help("What the printer last said to M119, M105 and M27. Useful for checking a new printer.")
            }

            HStack(spacing: 6) {
                Text("Camera port").font(.caption).foregroundStyle(.secondary)
                TextField("8080", value: $state.cameraPort, format: .number.grouping(.never))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 60)
                    .disabled(state.useSimulatedPrinter)
            }
            .help("The printer's camera is usually on port 8080.")

            Text("Connecting only reads the printer's status. Legacy GX Slicer asks before it starts, resumes or cancels a print.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .controlSize(.small)
        .onAppear { ipDraft = state.printerIP }
    }

    private var isLost: Bool { if case .lost = state.printer.link { true } else { false } }

    private func connect() {
        if !state.useSimulatedPrinter {
            let ip = ipDraft.trimmingCharacters(in: .whitespaces)
            guard VoxelClient.isIPv4(ip) else { return }
            state.printerIP = ip
        }
        state.connectPrinter()
    }
}

private struct LinkBadge: View {
    let link: PrinterController.Link
    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(link.color).frame(width: 8, height: 8)
            Text(link.title).font(.system(size: 12, weight: .medium))
        }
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

/// Printers found on the network, with a button to look again.
private struct FoundPrintersList: View {
    @Environment(AppState.self) private var state

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Printers on your network").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                Spacer()
                if state.isSearchingPrinters {
                    ProgressView().controlSize(.mini)
                } else {
                    Button { state.searchPrinters() } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(.borderless)
                        .help("Look for printers again")
                }
            }
            if state.foundPrinters.isEmpty {
                Text(state.isSearchingPrinters ? "Looking…" : state.searchedOnce ? "None found. Is the printer on and on the same Wi-Fi?" : "")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(state.foundPrinters) { p in
                let current = state.printer.isOnline && (state.useSimulatedPrinter || state.printer.host == p.host)
                HStack(spacing: 6) {
                    Image(systemName: "printer").foregroundStyle(Theme.accent)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(p.name ?? "Printer").font(.system(size: 12, weight: .medium))
                        Text(p.host).font(.system(size: 10).monospacedDigit()).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if current {
                        Label("Connected", systemImage: "checkmark").font(.caption).foregroundStyle(Theme.accent)
                    } else {
                        Button("Connect") { state.connect(to: p) }
                    }
                }
                .padding(6)
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
            }
        }
        .onAppear {
            if !state.searchedOnce && !state.printer.isOnline { state.searchPrinters() }
        }
        .onChange(of: state.useSimulatedPrinter) { _, _ in
            state.foundPrinters = []
            state.searchPrinters()
        }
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
        let printer = state.printer
        let s = printer.status
        HStack(spacing: 16) {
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
            if let done = printer.finishDate {
                Text("done ≈ \(done.formatted(date: .omitted, time: .shortened))")
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .lineLimit(1)
                    .help(printer.remainingSeconds.map { "About \(duration(Int($0))) left" } ?? "")
            }
            Spacer(minLength: 0)
            Button { state.toggleCamera() } label: {
                Image(systemName: state.showCamera ? "video.fill" : "video")
            }
            .help(state.showCamera ? "Hide the camera" : "Show the printer's camera")
            .disabled(!printer.isOnline && !state.showCamera)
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
        guard p.isOnline else { return p.link.color }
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
        guard p.isOnline, let s = p.status else {
            return p.link == .off ? "No printer connected" : p.link.title
        }
        switch s.state {
        case .printing, .heating, .paused:
            if let f = s.currentFile { return "\(s.state.title) · \(f)" }
            return s.state.title
        default:
            return "\(s.state.title) · \(state.printerAddressLabel)"
        }
    }

    private var progress: Double? {
        let p = state.printer
        if case .uploading(_, let v) = p.activity { return v }
        guard let s = p.status, [.printing, .heating, .paused].contains(s.state) else { return nil }
        return s.progress
    }

    private var progressText: String {
        let p = state.printer
        if case .uploading(_, let v) = p.activity { return "\(Int(v * 100)) % sent" }
        guard let s = p.status, [.printing, .heating, .paused].contains(s.state) else { return "—" }
        var parts: [String] = []
        if let v = s.progress { parts.append("\(Int(v * 100)) %") }
        if let l = s.layer, let t = s.layerTotal, t > 0 { parts.append("layer \(l) of \(t)") }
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
    case .resume: "Resume printing?"
    case .cancel: "Cancel this print?"
    case nil: ""
    }
}

func duration(_ s: Int) -> String {
    let h = s / 3600, m = (s % 3600 + 30) / 60
    return h > 0 ? "\(h) h \(m) min" : "\(max(m, 1)) min"
}
