import GXSlicerCore
import SwiftUI

/// The printer's camera, floating above the status bar.
struct CameraCard: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var state = state
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Camera", systemImage: "video").font(.system(size: 12, weight: .semibold))
                if state.cameraAutoShown {
                    Text("first layers").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button { state.closeCamera() } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)) }
                    .buttonStyle(.borderless)
                    .help("Hide the camera")
            }
            ZStack {
                RoundedRectangle(cornerRadius: 8).fill(.black.opacity(0.85))
                if let img = state.cameraImage {
                    Image(nsImage: img).resizable().aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }
                if state.cameraImage == nil || state.cameraState != .live {
                    VStack(spacing: 6) {
                        switch state.cameraState {
                        case .connecting: ProgressView().controlSize(.small); Text("Connecting to the camera…")
                        case .failed(let why):
                            Image(systemName: "video.slash")
                            Text("No picture. \(why)").multilineTextAlignment(.center)
                            Button("Try Again") { state.startCamera() }.controlSize(.small)
                        case .stopped: Text("Camera off")
                        case .live: EmptyView()
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(maxWidth: 280)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(10)
                    .background(state.cameraImage == nil ? .clear : .black.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
                }
            }
            .frame(width: 320, height: 240)
            .clipped()
            HStack(spacing: 10) {
                Button { state.saveSnapshot() } label: { Label("Snapshot", systemImage: "camera") }
                    .help("Save this picture to Pictures › Legacy GX Slicer")
                Toggle("Timelapse", isOn: $state.timelapseOn)
                    .toggleStyle(.checkbox)
                    .help("Take a picture at every layer and save a video to Movies › Legacy GX Slicer when the print ends")
                if state.timelapse != nil {
                    Label("\(state.timelapse!.recorder.frameCount)", systemImage: "record.circle")
                        .font(.caption.monospacedDigit()).foregroundStyle(.red)
                        .help("Timelapse recording: pictures so far")
                }
                if state.isSavingTimelapse { ProgressView().controlSize(.mini) }
                Spacer()
                Menu {
                    Toggle("Show at the start of each print", isOn: $state.cameraAtPrintStart)
                } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
            .controlSize(.small)
        }
        .frame(width: 320)
        .padding(10)
        .fixedSize()
        .floatingPanel(RoundedRectangle(cornerRadius: 14))
    }
}

/// The menu-bar item shown while connected: progress at a glance, and the window back.
struct PrinterMenuBarContent: View {
    @Environment(AppState.self) private var state
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let p = state.printer
        let s = p.status
        VStack(alignment: .leading, spacing: 8) {
            Text(s.map { $0.state.title } ?? p.link.title).font(.headline)
            if let f = s?.currentFile, !f.isEmpty, s?.state.isActive == true {
                Text(f).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            if s?.state.isActive == true {
                ProgressView(value: s?.progress ?? 0).tint(Theme.accent)
                HStack {
                    if let v = s?.progress { Text("\(Int(v * 100)) %") }
                    if let l = s?.layer, let t = s?.layerTotal, t > 0 { Text("· layer \(l) of \(t)") }
                    Spacer()
                    if let d = p.finishDate { Text("done ≈ \(d.formatted(date: .omitted, time: .shortened))") }
                }
                .font(.caption.monospacedDigit())
            }
            if state.hasCamera && state.cameraAddressHost != nil {
                MenuBarCamera()
            }
            HStack(spacing: 12) {
                Label(temp(s?.nozzle, s?.nozzleTarget), systemImage: "flame")
                Label(temp(s?.bed, s?.bedTarget), systemImage: "square.fill")
            }
            .font(.caption.monospacedDigit())
            Divider()
            HStack {
                if s?.state == .printing || s?.state == .heating {
                    Button("Pause") { Task { await p.pause() } }
                }
                Spacer()
                Button("Open Legacy GX Slicer") { show() }
            }
            .controlSize(.small)
            Text("Resume and Cancel are in the main window, where Legacy GX Slicer asks first.")
                .font(.caption2).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(width: 280)
    }

    private func show() {
        openWindow(id: "main")
        NSApp.activate()
    }

    private func temp(_ v: Double?, _ t: Double?) -> String {
        guard let v else { return "—°" }
        if let t, t > 0 { return "\(Int(v.rounded()))/\(Int(t.rounded()))°" }
        return "\(Int(v.rounded()))°"
    }
}

/// The menu-bar icon: a printer, plus the percentage while printing.
struct PrinterMenuBarLabel: View {
    let state: AppState
    var body: some View {
        let s = state.printer.status
        if s?.state.isActive == true, let v = s?.progress {
            Text("\(Image(systemName: "printer.fill")) \(Int(v * 100))%")
        } else {
            Image(systemName: "printer")
        }
    }
}
