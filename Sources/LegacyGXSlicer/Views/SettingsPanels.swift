import GXSlicerCore
import SwiftUI

/// Quality, material, temperatures, infill, walls and bed adhesion.
struct PrintSettingsPanel: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var state = state
        VStack(alignment: .leading, spacing: 12) {
            Section("Quality") {
                Picker("Quality", selection: $state.settings.quality) {
                    ForEach(PrintSettings.Quality.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                Text(String(format: "%.2f mm layers", state.settings.quality.layerHeight))
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Material") {
                MaterialChooser()
                TempRow(label: "Nozzle", value: Binding(
                    get: { state.settings.effectiveNozzleTemp },
                    set: { state.settings.nozzleTemp = $0 }), range: 170...Voxel.maxNozzleTemp)
                TempRow(label: "Bed", value: Binding(
                    get: { state.settings.effectiveBedTemp },
                    set: { state.settings.bedTemp = $0 }), range: 0...Voxel.maxBedTemp)
            }

            Section("Infill") {
                HStack {
                    Slider(value: Binding(
                        get: { Double(state.settings.infillPercent) },
                        set: { state.settings.infillPercent = Int($0) }), in: 0...100, step: 5)
                    Text("\(state.settings.infillPercent) %")
                        .font(.system(size: 12).monospacedDigit())
                        .frame(width: 40, alignment: .trailing)
                }
                Picker("Pattern", selection: $state.settings.infillPattern) {
                    ForEach(PrintSettings.InfillPattern.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Stepper("Walls: \(state.settings.walls)", value: $state.settings.walls, in: 1...6)
            }

            Section("Speed") {
                HStack {
                    Slider(value: Binding(
                        get: { Double(state.settings.printSpeed) },
                        set: { v in
                            let s = Int(v)
                            state.settings.speed = s == state.settings.defaultPrintSpeed ? nil : s
                        }), in: Double(PrintSettings.speedChoices.lowerBound)...Double(PrintSettings.speedChoices.upperBound), step: 5)
                    Text("\(state.settings.printSpeed) mm/s")
                        .font(.system(size: 12).monospacedDigit())
                        .frame(width: 62, alignment: .trailing)
                }
                HStack {
                    Text(state.settings.speed == nil
                         ? "\(state.settings.materialName)'s usual speed. Faster prints sooner, slower is neater."
                         : "Usual for \(state.settings.materialName): \(state.settings.defaultPrintSpeed) mm/s.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    if state.settings.speed != nil {
                        Button("Reset") { state.settings.speed = nil }.controlSize(.small)
                    }
                }
                Text("The first layer always prints slowly (15 mm/s) so it sticks.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section("Bed adhesion") {
                Picker("Adhesion", selection: $state.settings.adhesion) {
                    ForEach(PrintSettings.Adhesion.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            // Shown with several models, or whenever a model still has settings of its own.
            if let m = state.model, state.models.count > 1 || !m.placed.overrides.isEmpty {
                Section("Only for \(m.name)") {
                    ModelSettingsSection(model: m)
                    Text("Other models use the settings above. Pick a model on the bed to give it its own.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Button("Reset to Defaults") {
                let profile = state.settings.profile
                state.settings = PrintSettings()
                state.settings.use(profile.flatMap { p in state.materialProfiles.first { $0.id == p.id } })
                if state.settings.profile == nil { state.settings.material = .pla }
            }
                .controlSize(.small)
        }
        .controlSize(.small)
    }
}

/// Supports on or off, tree or normal, and where they may start.
struct SupportsPanel: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var state = state
        VStack(alignment: .leading, spacing: 10) {
            Picker("Supports", selection: $state.settings.supports) {
                ForEach(PrintSettings.Supports.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            Toggle("Only from the bed", isOn: $state.settings.supportsFromBedOnly)
                .toggleStyle(.checkbox)
                .disabled(!state.models.contains { state.getsSupports($0) })
            Text(state.settings.supports == .none
                 ? (state.models.contains { $0.placed.supportsOverride == true }
                    ? "No supports, except for models set to have them below (they get tree supports)."
                    : "No supports. Overhangs steeper than about 50° may sag.")
                 : "Supports go under overhangs steeper than 50°. "
                   + (state.settings.supports == .tree ? "Tree supports use less plastic and are easier to remove." : ""))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if state.models.count > 1 || state.models.contains(where: { $0.placed.supportsOverride != nil }) {
                Divider()
                Text("Per model").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                ForEach(state.models) { m in
                    HStack {
                        Text(m.name).font(.caption).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 8)
                        SupportsChoice(id: m.id, compact: true)
                            .labelsHidden()
                            .frame(width: 110)
                    }
                }
            }

            Divider()
            if state.models.isEmpty {
                Text("Open a model to see where it needs support.").font(.caption).foregroundStyle(.secondary)
            } else if state.overhangsReady {
                let area = state.totalOverhangArea
                let what = state.models.count > 1 ? "these models print" : "this model prints"
                HStack(alignment: .top, spacing: 8) {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Color(nsColor: NSColor(srgbRed: 0.93, green: 0.26, blue: 0.36, alpha: 1)))
                        .frame(width: 12, height: 12)
                        .padding(.top, 2)
                    Text(area < 0.5
                         ? "No overhangs: \(what) without supports."
                         : String(format: "%.0f mm² of overhang, shown in red. ", area)
                           + (area >= OverhangReport.significantArea ? "" : "Small enough to print without supports."))
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if state.suggestsSupports {
                    Button("Use Tree Supports") { state.settings.supports = .tree }
                }
                Text("Laying a model on a big flat face (Rotate › Lay Flat) often removes the need for supports.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .controlSize(.small)
    }
}

private struct Section<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            content
        }
    }
}

private struct TempRow: View {
    let label: String
    @Binding var value: Int
    let range: ClosedRange<Int>

    var body: some View {
        Stepper(value: $value, in: range, step: 5) {
            HStack {
                Text(label)
                Spacer()
                Text("\(value) °C").monospacedDigit()
            }
        }
        .help("\(range.lowerBound)–\(range.upperBound) °C, the Voxel's safe range")
    }
}

// MARK: - Slice result

struct SliceStatusCard: View {
    @Environment(AppState.self) private var state

    var body: some View {
        Group {
            switch state.slice {
            case .idle:
                EmptyView()
            case .slicing(let p):
                HStack(spacing: 10) {
                    ProgressView(value: p).frame(width: 160).tint(Theme.accent)
                    Text("Slicing…").font(.system(size: 12, weight: .medium))
                    Button("Cancel") { state.cancelSlice() }.controlSize(.small)
                }
                .padding(.horizontal, 14).padding(.vertical, 9)
                .floatingPanel(Capsule())
            case .failed(let message):
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning)
                    Text(message).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                    Button { state.slice = .idle } label: { Image(systemName: "xmark") }
                        .buttonStyle(.borderless)
                }
                .frame(maxWidth: 460)
                .padding(12)
                .floatingPanel(RoundedRectangle(cornerRadius: 14))
            case .done(let o):
                if state.currentSlice != nil {
                    ResultSummary(outcome: o)
                } else {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(.secondary)
                        Text("The model or settings changed. Slice again to update.")
                            .font(.system(size: 12))
                    }
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .floatingPanel(Capsule())
                }
            }
        }
        .animation(.snappy(duration: 0.2), value: state.slice.isSlicing)
    }
}

private struct ResultSummary: View {
    @Environment(AppState.self) private var state
    let outcome: SliceOutcome

    var body: some View {
        let o = outcome.output
        HStack(spacing: 16) {
            TimelineView(.periodic(from: .now, by: 30)) { t in
                Stat(symbol: "clock", value: duration(o.printSeconds),
                     label: "done ≈ " + t.date.addingTimeInterval(Double(o.printSeconds)).formatted(date: .omitted, time: .shortened))
                    .help("Print time; and when it would finish if started now")
            }
            Stat(symbol: "scribble.variable", value: String(format: "%.2f m", Double(o.filamentMM) / 1000),
                 label: String(format: "%.0f g of %@", o.grams, outcome.settings.material.title))
            Stat(symbol: "square.3.layers.3d", value: "\(o.layerCount)", label: "layers")
            Label("Checked", systemImage: "checkmark.shield.fill")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.accent)
                .help("Every move and temperature is inside the Voxel's limits (\(o.check.moveCount.formatted()) moves checked)")
            Button("Save .gx…") { state.saveGX() }
                .controlSize(.small)
        }
        .padding(.horizontal, 16).padding(.vertical, 9)
        .floatingPanel(Capsule())
    }
}

private struct Stat: View {
    let symbol: String
    let value: String
    let label: String
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).foregroundStyle(.secondary).font(.system(size: 12))
            VStack(alignment: .leading, spacing: 0) {
                Text(value).font(.system(size: 13, weight: .semibold).monospacedDigit())
                Text(label).font(.system(size: 10)).foregroundStyle(.secondary)
            }
        }
    }
}
