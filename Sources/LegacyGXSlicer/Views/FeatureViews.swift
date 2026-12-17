import GXSlicerCore
import SwiftUI

// MARK: - Material and profiles

/// PLA, PETG or a saved profile, plus saving and editing profiles.
struct MaterialChooser: View {
    @Environment(AppState.self) private var state
    @State private var editing: MaterialProfile?
    @State private var naming = false
    @State private var newName = ""

    private enum Choice: Hashable { case plain(PrintSettings.Material), profile(UUID) }

    var body: some View {
        @Bindable var state = state
        let current: Choice = state.settings.profile.map { .profile($0.id) } ?? .plain(state.settings.material)
        HStack(spacing: 6) {
            Picker("Material", selection: Binding(get: { current }, set: { choice in
                switch choice {
                case .plain(let m):
                    state.settings.use(nil)
                    state.settings.material = m
                case .profile(let id):
                    if let p = state.materialProfiles.first(where: { $0.id == id }) { state.settings.use(p) }
                }
            })) {
                ForEach(PrintSettings.Material.allCases, id: \.self) { Text($0.title).tag(Choice.plain($0)) }
                if !state.materialProfiles.isEmpty {
                    Divider()
                    ForEach(state.materialProfiles) { p in
                        Text("\(p.name) (\(p.base.title))").tag(Choice.profile(p.id))
                    }
                }
            }
            .labelsHidden()
            Menu {
                Button("Save as New Profile…") { newName = ""; naming = true }
                if let p = state.settings.profile, let saved = state.materialProfiles.first(where: { $0.id == p.id }) {
                    Button("Edit “\(saved.name)”…") { editing = saved }
                }
                if !state.materialProfiles.isEmpty {
                    Menu("Edit Profile") {
                        ForEach(state.materialProfiles) { p in Button(p.name) { editing = p } }
                    }
                }
            } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Save your own filament profiles: temperatures, fan and speed")
        }
        Text("Fan \(state.settings.fanPercent) % · \(state.settings.printSpeed) mm/s"
             + (state.settings.profile != nil ? " · profile" : ""))
            .font(.caption).foregroundStyle(.secondary)
        .popover(isPresented: $naming) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Save as a filament profile").font(.headline)
                Text("Keeps the material, temperatures, fan and speed set now. You can change them afterwards.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                TextField("Name, for example Silk PLA", text: $newName)
                    .onSubmit(save)
                HStack {
                    Spacer()
                    Button("Cancel") { naming = false }
                    Button("Save", action: save).keyboardShortcut(.defaultAction)
                        .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .padding(14)
            .frame(width: 280)
        }
        .sheet(item: $editing) { p in
            ProfileEditor(profile: p)
        }
    }

    private func save() {
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        state.saveProfileFromCurrent(named: name)
        naming = false
    }
}

/// Every value of one profile, kept within the Voxel's limits.
struct ProfileEditor: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    @State var profile: MaterialProfile

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Filament profile").font(.headline)
            Form {
                TextField("Name", text: $profile.name)
                Picker("Based on", selection: $profile.base) {
                    ForEach(PrintSettings.Material.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Stepper("Nozzle: \(profile.nozzleTemp) °C", value: $profile.nozzleTemp, in: 170...Voxel.maxNozzleTemp, step: 5)
                Stepper("Bed: \(profile.bedTemp) °C", value: $profile.bedTemp, in: 0...Voxel.maxBedTemp, step: 5)
                Stepper("Fan: \(profile.fanPercent) %", value: $profile.fanPercent, in: 0...100, step: 10)
                Stepper("Speed: \(profile.printSpeed) mm/s", value: $profile.printSpeed, in: MaterialProfile.speedRange, step: 5)
                Stepper(String(format: "Density: %.2f g/cm³", profile.density), value: $profile.density,
                        in: MaterialProfile.densityRange, step: 0.01)
            }
            .formStyle(.grouped)
            Text("The nozzle is limited to \(Voxel.maxNozzleTemp) °C and the bed to \(Voxel.maxBedTemp) °C, the Voxel's maximums. Density is only used for the weight estimate.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Delete Profile", role: .destructive) {
                    state.deleteProfile(profile.id)
                    dismiss()
                }
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Save") {
                    state.updateProfile(profile)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(profile.name.trimmingCharacters(in: .whitespaces).isEmpty || !profile.problems.isEmpty)
            }
        }
        .padding(18)
        .frame(width: 380)
    }
}

// MARK: - One model's own settings

/// Infill, pattern and walls for the selected model, each either "like the bed" or its own.
struct ModelSettingsSection: View {
    @Environment(AppState.self) private var state
    let model: LoadedModel

    var body: some View {
        let o = model.placed.overrides
        let bed = state.settings
        VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: Binding(get: { o.infillPercent != nil },
                                 set: { on in state.setOverrides(model.id) { $0.infillPercent = on ? bed.infillPercent : nil } })) {
                Text("Own infill")
            }
            if let v = o.infillPercent {
                HStack {
                    Slider(value: Binding(get: { Double(v) },
                                          set: { n in state.setOverrides(model.id, merging: "infill") { $0.infillPercent = Int(n) } }),
                           in: 0...100, step: 5)
                    Text("\(v) %").font(.system(size: 12).monospacedDigit()).frame(width: 40, alignment: .trailing)
                }
            }
            Toggle(isOn: Binding(get: { o.infillPattern != nil },
                                 set: { on in state.setOverrides(model.id) { $0.infillPattern = on ? bed.infillPattern : nil } })) {
                Text("Own infill pattern")
            }
            if let v = o.infillPattern {
                Picker("Pattern", selection: Binding(get: { v }, set: { n in state.setOverrides(model.id) { $0.infillPattern = n } })) {
                    ForEach(PrintSettings.InfillPattern.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden()
            }
            Toggle(isOn: Binding(get: { o.walls != nil },
                                 set: { on in state.setOverrides(model.id) { $0.walls = on ? bed.walls : nil } })) {
                Text("Own walls")
            }
            if let v = o.walls {
                Stepper("Walls: \(v)", value: Binding(get: { v }, set: { n in state.setOverrides(model.id, merging: "walls") { $0.walls = n } }), in: 1...6)
            }
            if !o.isEmpty {
                Button("Use the Bed's Settings") { state.setOverrides(model.id) { $0 = ModelOverrides() } }
            }
        }
        .toggleStyle(.checkbox)
    }
}

// MARK: - Cut

struct CutPanel: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var state = state
        if let m = state.model {
            let h = m.placed.size.z, bottom = m.placed.bounds.min.z
            VStack(alignment: .leading, spacing: 10) {
                Text("Cut \(m.name) level, into a bottom and a top part. Both come out solid, with flat cut faces.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if h > 0.4 {
                    HStack {
                        Slider(value: Binding(get: { Double(state.cutHeight - bottom) },
                                              set: { state.cutHeight = bottom + Float(($0 * 10).rounded() / 10) }),
                               in: 0.2...Double(h - 0.2))
                        TextField("", value: Binding(get: { Double(state.cutHeight - bottom) },
                                                     set: { state.cutHeight = bottom + Float(min(max($0, 0.2), Double(h - 0.2))) }),
                                  format: .number.precision(.fractionLength(1)))
                            .frame(width: 52)
                            .multilineTextAlignment(.trailing)
                        Text("mm")
                    }
                    Text(String(format: "Height from the model's bottom, out of %.1f mm. The teal plane shows where.", h))
                        .font(.caption).foregroundStyle(.secondary)
                    Picker("Top part", selection: $state.cutFlipTop) {
                        Text("On its cut face").tag(false)
                        Text("Upside down").tag(true)
                    }
                    .help("The cut face is flat, so it sits well on the bed. Upside down suits a top that's flat on top.")
                    Button(state.isCutting ? "Cutting…" : "Cut in Two") { state.cutSelected() }
                        .disabled(state.isCutting)
                    Text("Can be undone with ⌘Z.").font(.caption).foregroundStyle(.tertiary)
                } else {
                    Text("This model is too thin to cut.").foregroundStyle(.secondary)
                }
            }
            .controlSize(.small)
            .onAppear { state.prepareCut() }
            .onChange(of: state.selectedID) { state.prepareCut() }
        }
    }
}

// MARK: - Print history

struct HistoryView: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Print History").font(.title3.weight(.semibold))
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(16)
            Divider()
            if state.history.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "clock.arrow.circlepath").font(.system(size: 30, weight: .light))
                    Text("No prints yet").font(.headline)
                    Text("Prints you start from Legacy GX Slicer are listed here, with their settings, so a good one can be printed again exactly.")
                        .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(30)
            } else {
                List(state.history) { e in HistoryRow(entry: e) }
                    .listStyle(.inset)
            }
            Divider()
            Text("The latest \(PrintHistory.filesKept) prints keep their sliced file for printing again; older ones keep their details only.")
                .font(.caption).foregroundStyle(.secondary)
                .padding(.horizontal, 16).padding(.vertical, 10)
        }
        .frame(width: 560, height: 460)
    }
}

private struct HistoryRow: View {
    @Environment(AppState.self) private var state
    let entry: HistoryEntry

    var body: some View {
        let e = entry
        let hasFile = PrintHistory.url(of: e) != nil
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: e.outcome.symbol)
                .foregroundStyle(e.outcome == .finished ? Theme.accent : e.outcome == .cancelled ? Color.orange : .secondary)
                .font(.system(size: 15))
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                Text(e.name).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Text(details(e)).font(.caption).foregroundStyle(.secondary)
                if let s = e.settings {
                    Text("\(s.quality.title) · \(s.materialName) \(s.effectiveNozzleTemp)/\(s.effectiveBedTemp) °C · \(s.infillPercent) % \(s.infillPattern.title.lowercased()) · \(s.walls) walls"
                         + (s.supports == .none ? "" : " · \(s.supports.title.lowercased()) supports"))
                        .font(.caption).foregroundStyle(.tertiary).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            Button("Print Again") { state.reprint(e) }
                .disabled(!hasFile || !state.printerIsFree)
                .help(!hasFile ? "This print's file is no longer kept"
                      : !state.printer.isOnline ? "Connect to the printer first"
                      : state.printerIsFree ? "Send this exact file to the printer again (asks first)"
                      : "The printer is busy. Wait until it's ready.")
            Menu {
                Button("Use These Settings") { state.useSettings(of: e) }.disabled(e.settings == nil)
                Button("Save .gx…") { state.saveHistoryFile(e) }.disabled(!hasFile)
                Divider()
                Button("Remove from History", role: .destructive) { state.deleteHistory(e.id) }
            } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
        .controlSize(.small)
        .padding(.vertical, 4)
    }

    private func details(_ e: HistoryEntry) -> String {
        var parts = [e.started.formatted(date: .abbreviated, time: .shortened), e.outcome.title]
        if let d = e.duration, e.outcome != .unknown { parts.append("took \(duration(Int(d)))") }
        else if let s = e.estimate { parts.append("≈ \(duration(s))") }
        if let g = e.grams { parts.append(String(format: "%.0f g", g)) }
        else if let mm = e.filamentMM { parts.append(String(format: "%.1f m", Double(mm) / 1000)) }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Files on the printer

struct PrinterFilesSection: View {
    @Environment(AppState.self) private var state

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Files on the printer").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                Spacer()
                if state.isListingPrinterFiles { ProgressView().controlSize(.mini) }
                Button(state.printerFiles == nil ? "Show" : "Refresh") { state.listPrinterFiles() }
                    .disabled(state.isListingPrinterFiles || !state.printer.isOnline)
            }
            if let why = state.printerFilesError {
                Text("Couldn't list them. \(why)").font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let files = state.printerFiles {
                if files.isEmpty {
                    Text("No files stored on the printer.").font(.caption).foregroundStyle(.secondary)
                } else {
                    ScrollView {
                        VStack(spacing: 2) {
                            ForEach(files, id: \.self) { f in
                                HStack {
                                    Image(systemName: "doc").font(.system(size: 10)).foregroundStyle(.secondary)
                                    Text(f).font(.caption).lineLimit(1).truncationMode(.middle)
                                    Spacer(minLength: 6)
                                    Button("Print") { state.printStoredFile(f) }
                                        .disabled(!state.printerIsFree)
                                        .help(state.printerIsFree ? "Print it from the printer's storage, without sending it again (asks first)"
                                              : "The printer must be connected and ready")
                                }
                            }
                        }
                    }
                    .frame(maxHeight: 140)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .controlSize(.small)
    }
}

extension AppState {
    var printerIsFree: Bool {
        guard printer.isOnline, printer.activity == .idle else { return false }
        return printer.status?.state == .ready || printer.status?.state == .completed
    }
}

// MARK: - Camera in the menu bar

/// A small live picture in the menu-bar window, started when it opens.
struct MenuBarCamera: View {
    @Environment(AppState.self) private var state
    @State private var startedHere = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6).fill(.black.opacity(0.85))
            if let img = state.cameraImage {
                Image(nsImage: img).resizable().aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            if state.cameraState != .live {
                Group {
                    switch state.cameraState {
                    case .connecting: ProgressView().controlSize(.small)
                    case .failed: Label("No picture", systemImage: "video.slash")
                    default: EmptyView()
                    }
                }
                .font(.caption)
                .foregroundStyle(.white.opacity(0.85))
            }
        }
        .frame(width: 256, height: 192)
        .onAppear {
            if state.cameraState == .stopped || isFailed {
                startedHere = true
                state.startCamera()
            }
        }
        .onDisappear {
            // Leave it running if the main window's camera card is showing it.
            if startedHere && !state.showCamera { state.stopCamera() }
            startedHere = false
        }
    }

    private var isFailed: Bool { if case .failed = state.cameraState { true } else { false } }
}
