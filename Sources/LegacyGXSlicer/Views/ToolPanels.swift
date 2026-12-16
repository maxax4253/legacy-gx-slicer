import GXSlicerCore
import SwiftUI

/// The floating panel beside the tool strip for the selected tool.
struct ToolPanel: View {
    @Environment(AppState.self) private var state

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(state.tool.title, systemImage: state.tool.symbol)
                    .font(.headline)
                Spacer()
                Button { state.panelOpen = false } label: {
                    Image(systemName: "xmark").font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(.borderless)
                .keyboardShortcut(.cancelAction)
                .help("Close panel")
            }
            content
        }
        .padding(14)
        .frame(width: 300, alignment: .leading)
        .floatingPanel(RoundedRectangle(cornerRadius: 16))
    }

    @ViewBuilder private var content: some View {
        if state.tool.needsModel && state.model == nil {
            Text("Open a model first.").foregroundStyle(.secondary)
        } else {
            switch state.tool {
            case .view: ViewPanel()
            case .move: MovePanel()
            case .rotate: RotatePanel()
            case .scale: ScalePanel()
            case .cut: CutPanel()
            case .settings: PrintSettingsPanel()
            case .supports: SupportsPanel()
            case .connect: ConnectPanel()
            }
        }
    }
}

// MARK: - View

private struct ViewPanel: View {
    @Environment(AppState.self) private var state

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(CameraPreset.allCases) { p in
                Button { state.camera.apply(p) } label: {
                    HStack {
                        Text(p.title)
                        Spacer()
                        Text("⌘\(String(p.shortcut))").foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
            }
            Divider().padding(.vertical, 4)
            Text("Drag to orbit · pinch or scroll wheel to zoom · Shift-drag to pan · double-click for home view")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Move

private struct MovePanel: View {
    @Environment(AppState.self) private var state

    var body: some View {
        if let m = state.model?.placed {
            let c = m.bounds.centre
            VStack(alignment: .leading, spacing: 8) {
                NumberRow(label: "X", unit: "mm", value: c.x, tint: .red) { v in
                    state.edit { $0.moveFootprint(toX: v) }
                }
                NumberRow(label: "Y", unit: "mm", value: c.y, tint: .green) { v in
                    state.edit { $0.moveFootprint(y: v) }
                }
                NumberRow(label: "Z", unit: "mm", value: m.bounds.min.z, tint: .blue, help: "Height of the model's bottom above the bed") { v in
                    state.edit { $0.setBottom(z: v) }
                }
                HStack {
                    Button("Centre on Bed") { state.edit { $0.centreOnBed() } }
                    Button("Drop to Bed") { state.edit { $0.dropToBed() } }
                        .disabled(abs(m.bounds.min.z) < PlacedModel.tolerance)
                }
                .controlSize(.small)
                .padding(.top, 2)
                Text("X and Y are the middle of the model's footprint; 0, 0 is the centre of the bed. You can also drag the model on the bed.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - Rotate

private struct RotatePanel: View {
    @Environment(AppState.self) private var state
    @State private var custom: [GXSlicerCore.Axis: Double] = [.x: 45, .y: 45, .z: 45]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(GXSlicerCore.Axis.allCases, id: \.self) { axis in
                HStack(spacing: 6) {
                    Text(axis.name)
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(axisColor(axis))
                        .frame(width: 14)
                    Button("−90°") { state.edit { $0.rotate(about: axis, degrees: -90) } }
                    Button("+90°") { state.edit { $0.rotate(about: axis, degrees: 90) } }
                    TextField("", value: Binding(get: { custom[axis] ?? 45 }, set: { custom[axis] = $0 }),
                              format: .number.precision(.fractionLength(0...1)))
                        .frame(width: 44)
                        .multilineTextAlignment(.trailing)
                    Button {
                        let d = Float(custom[axis] ?? 0)
                        state.edit { $0.rotate(about: axis, degrees: d) }
                    } label: { Image(systemName: "arrow.clockwise") }
                    .help("Turn by this many degrees about \(axis.name)")
                }
                .controlSize(.small)
            }
            Button("Reset Rotation") { state.edit { $0.resetRotation() } }
                .controlSize(.small)
                .padding(.top, 2)

            Divider().padding(.vertical, 2)
            Text("Lay Flat").font(.subheadline.weight(.semibold))
            HStack {
                Button("Biggest Flat Face") { state.layFlatAutomatically() }
                    .help("Turn the model so its largest flat face sits on the bed (⇧⌘F)")
                Toggle("Pick a Face", isOn: Binding(get: { state.pickingFlatFace },
                                                    set: { state.pickingFlatFace = $0 }))
                    .toggleStyle(.button)
                    .help("Then click the face of the model that should sit on the bed")
            }
            .controlSize(.small)
            if state.pickingFlatFace {
                Label("Click the face that should sit on the bed.", systemImage: "cursorarrow.click")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Theme.accent)
            }
            Text("Turns happen about the model's centre. Afterwards the model is set back down on the bed.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Scale

private struct ScalePanel: View {
    @Environment(AppState.self) private var state
    @AppStorage("scaleUniform") private var uniform = true

    var body: some View {
        if let m = state.model?.placed {
            let s = m.transform.scale
            let size = m.size
            VStack(alignment: .leading, spacing: 8) {
                Toggle("Keep proportions", isOn: $uniform)
                    .toggleStyle(.checkbox)
                ForEach(GXSlicerCore.Axis.allCases, id: \.self) { axis in
                    let i = axis.rawValue
                    HStack(spacing: 6) {
                        NumberRow(label: axis.name, unit: "mm", value: size[i], tint: axisColor(axis), min: 0.1) { v in
                            apply(factor: v / size[i], axis: axis)
                        }
                        NumberField(value: s[i] * 100, min: 0.1) { v in
                            apply(factor: (v / 100) / s[i], axis: axis)
                        }
                        .frame(width: 52)
                        Text("%").foregroundStyle(.secondary).font(.system(size: 12))
                    }
                }
                HStack {
                    Button("Fit to Bed") { state.edit { $0.setScale($0.transform.scale * $0.fitScaleFactor()) } }
                    Button("100 %") { state.edit { $0.setScale([1, 1, 1]) } }
                }
                .controlSize(.small)
                .padding(.top, 2)
                if size.max() < 10 {
                    Button("Model looks tiny. Was it made in inches? Scale × 25.4") {
                        state.edit { $0.setScale($0.transform.scale * 25.4) }
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                }
            }
        }
    }

    private func apply(factor: Float, axis: GXSlicerCore.Axis) {
        guard factor.isFinite, factor > 0 else { return }
        state.edit { p in
            var s = p.transform.scale
            if uniform { s *= factor } else { s[axis.rawValue] *= factor }
            p.setScale(s)
        }
    }
}

// MARK: - Shared controls

func axisColor(_ a: GXSlicerCore.Axis) -> Color {
    switch a {
    case .x: Color(red: 0.89, green: 0.30, blue: 0.30)
    case .y: Color(red: 0.25, green: 0.70, blue: 0.35)
    case .z: Color(red: 0.25, green: 0.50, blue: 0.95)
    }
}

/// A labelled number field that commits on Return or when it loses focus.
private struct NumberRow: View {
    let label: String
    let unit: String
    let value: Float
    var tint: Color = .primary
    var help: String? = nil
    var min: Float = -1000
    let commit: (Float) -> Void

    var body: some View {
        HStack(spacing: 6) {
            Text(label)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(tint)
                .frame(width: 14)
            NumberField(value: value, min: min, commit: commit)
            Text(unit).foregroundStyle(.secondary).font(.system(size: 12))
        }
        .help(help ?? "")
    }
}

private struct NumberField: View {
    let value: Float
    var min: Float = -1000
    let commit: (Float) -> Void

    var body: some View {
        TextField("", value: Binding(
            get: { (Double(value) * 100).rounded() / 100 },
            set: { v in
                let f = Float(v)
                // Ignore no-op commits (focus changes) and out-of-range typing.
                guard f.isFinite, f >= min, abs(f - value) > 0.004 else { return }
                commit(f)
            }),
            format: .number.precision(.fractionLength(0...2)))
            .multilineTextAlignment(.trailing)
            .font(.system(size: 12).monospacedDigit())
            .textFieldStyle(.roundedBorder)
            .controlSize(.small)
    }
}
