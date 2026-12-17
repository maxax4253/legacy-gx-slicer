import GXSlicerCore
import SwiftUI

// MARK: - Shared floating look

extension View {
    /// The translucent, softly shadowed panel used for everything that floats over the bed.
    /// Uses Liquid Glass where available, otherwise the standard material.
    @ViewBuilder
    func floatingPanel<S: Shape>(_ shape: S) -> some View {
        if #available(macOS 26.0, *) {
            self.glassEffect(.regular, in: shape)
        } else {
            self
                .background(.regularMaterial, in: shape)
                .overlay(shape.stroke(.primary.opacity(0.08), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.12), radius: 10, y: 3)
        }
    }
}

// MARK: - Top toolbar

struct MainToolbar: View {
    @Environment(AppState.self) private var state

    var body: some View {
        HStack(spacing: 2) {
            ToolbarItemButton(title: "Slice", symbol: "square.stack.3d.down.right",
                              enabled: state.canSlice, help: sliceHelp) { state.startSlice() }
            ToolbarItemButton(title: "Preview", symbol: "square.3.layers.3d",
                              enabled: state.currentSlice != nil,
                              help: state.currentSlice == nil ? "Slice first, then preview the layers"
                                  : state.isPreviewing ? "Back to the model (⌘L)" : "Show the sliced layers (⌘L)",
                              selected: state.isPreviewing) { state.togglePreview() }
            Divider().frame(height: 20).padding(.horizontal, 4)
            ToolbarItemButton(title: "Save", symbol: "square.and.arrow.down",
                              enabled: state.currentSlice != nil,
                              help: state.currentSlice != nil ? "Save the sliced .gx file (⌘S)" : "Slice first, then save the .gx file") {
                state.saveGX()
            }
            ToolbarItemButton(title: "Print", symbol: "printer", enabled: state.canPrint || (state.currentSlice != nil && !state.printer.isOnline),
                              help: state.printHelp, prominent: true) { state.printCurrentSlice() }
        }
        .padding(5)
        .floatingPanel(Capsule())
    }

    private var sliceHelp: String {
        guard !state.models.isEmpty else { return "Open a model first" }
        if state.slice.isSlicing { return "Slicing…" }
        if !state.models.allSatisfy(\.placed.canPrint) { return "Fix where the models are placed first" }
        if let p = state.settings.problems.first { return p }
        return "Slice for the Voxel (⌘R)"
    }
}

private struct ToolbarItemButton: View {
    let title: String
    let symbol: String
    let enabled: Bool
    let help: String
    var prominent = false
    var selected = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .labelStyle(.titleAndIcon)
                .font(.system(size: 13, weight: .medium))
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .foregroundStyle(selected ? Color.white : Color.primary)
                .background(selected ? Theme.accent : prominent ? Theme.accent.opacity(0.18) : .clear, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.45)
        .help(help)
    }
}

// MARK: - Right tool strip

struct ToolStrip: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var state = state
        VStack(spacing: 4) {
            ForEach(Tool.allCases) { tool in
                if tool == .settings {
                    Divider().frame(width: 24).padding(.vertical, 2)
                }
                ToolButton(tool: tool, selected: state.tool == tool) {
                    state.select(tool)
                }
            }
        }
        .padding(6)
        .floatingPanel(RoundedRectangle(cornerRadius: 16))
    }
}

private struct ToolButton: View {
    let tool: Tool
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: tool.symbol)
                .font(.system(size: 15, weight: .medium))
                .frame(width: 36, height: 36)
                .foregroundStyle(selected ? Color.white : Color.primary)
                .background(selected ? Theme.accent : .clear, in: RoundedRectangle(cornerRadius: 10))
                .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .help(tool.title)
        .accessibilityLabel(tool.title)
    }
}

// MARK: - Round buttons

struct FileButton: View {
    @Environment(AppState.self) private var state

    var body: some View {
        Button { state.showFileImporter = true } label: {
            Image(systemName: "plus")
                .font(.system(size: 18, weight: .semibold))
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .floatingPanel(Circle())
        .help("Open STL, OBJ or 3MF files (⌘O)")
        .accessibilityLabel("Open model file")
    }
}

// MARK: - Model list (when there are several)

struct ModelListCard: View {
    @Environment(AppState.self) private var state

    var body: some View {
        let overlapping = state.overlappingIDs
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text("\(state.models.count) models on the bed")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                Button { state.arrangeAll() } label: { Image(systemName: "square.grid.2x2") }
                    .buttonStyle(.borderless)
                    .help("Arrange All (⇧⌘A)")
            }
            .padding(.bottom, 4)
            ScrollView {
                VStack(spacing: 1) {
                    ForEach(state.models) { m in
                        let selected = m.id == state.selectedID
                        let bad = !m.placed.canPrint || overlapping.contains(m.id)
                        Button { state.select(model: m.id) } label: {
                            HStack(spacing: 6) {
                                Image(systemName: bad ? "exclamationmark.triangle.fill" : "cube.fill")
                                    .foregroundStyle(bad ? Theme.warning : Theme.accent)
                                    .font(.system(size: 10))
                                Text(m.name).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 0)
                                if !m.placed.overrides.isEmpty {
                                    Image(systemName: "slider.horizontal.3")
                                        .font(.system(size: 9))
                                        .foregroundStyle(.secondary)
                                        .help("Has settings of its own (Print Settings)")
                                }
                                if state.getsSupports(m) {
                                    Image(systemName: "building.columns")
                                        .font(.system(size: 9))
                                        .foregroundStyle(.secondary)
                                        .help(m.placed.supportsOverride == nil ? "Gets supports (bed setting)" : "Gets supports (set for this model)")
                                }
                                if selected {
                                    Button { state.removeModel(m.id) } label: {
                                        Image(systemName: "trash").font(.system(size: 10))
                                    }
                                    .buttonStyle(.borderless)
                                    .foregroundStyle(.secondary)
                                    .help("Remove \(m.name) (⌘⌫ or Delete)")
                                }
                            }
                            .font(.system(size: 12))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(selected ? Theme.accent.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 5))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .contextMenu { ModelActions(id: m.id) }
                    }
                }
            }
            .frame(maxHeight: 130)
            .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Duplicate") { state.duplicateModel() }.help("Add a copy of the selected model (⌘D)")
                Button("Clear Bed") { state.clearBed() }.help("Remove every model (⌥⌘⌫)")
            }
            .controlSize(.small)
            .padding(.top, 4)
        }
        .padding(10)
        .frame(width: 230, alignment: .leading)
        .floatingPanel(RoundedRectangle(cornerRadius: 14))
    }
}

// MARK: - Model info

struct ModelInfoCard: View {
    @Environment(AppState.self) private var state
    let model: LoadedModel

    var body: some View {
        let p = model.placed
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(model.name)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Button { state.removeModel() } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Remove from bed")
            }
            Text(String(format: "%.1f × %.1f × %.1f mm", p.size.x, p.size.y, p.size.z))
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(.secondary)
            Text("\(model.triangleCount.formatted()) triangles")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
            if let r = state.repairResults[model.id] {
                Label(r.isClean ? "Checked: no problems found" : "Repaired: \(r.summary)",
                      systemImage: "checkmark.seal.fill")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.accent)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let r = state.meshReports[model.id], !r.isClean {
                Label("Mesh problems: \(r.summary)", systemImage: "bandage.fill")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.orange)
                    .fixedSize(horizontal: false, vertical: true)
                Button(state.repairing.contains(model.id) ? "Repairing…" : "Repair") { state.repairModel(model.id) }
                    .controlSize(.small)
                    .disabled(state.repairing.contains(model.id))
                    .help("Close holes, turn flipped faces round and remove broken ones. Can be undone.")
            }
            if state.overlappingIDs.contains(model.id) {
                Label("Touches another model. They'd print stuck together.", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.orange)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Arrange All") { state.arrangeAll() }.controlSize(.small)
            }
            ForEach(Array(p.problems.enumerated()), id: \.offset) { _, problem in
                Label(problem.message, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(problem.blocksPrinting ? Theme.warning : Color.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !p.problems.isEmpty {
                HStack {
                    if p.problems.contains(where: { $0 == .belowBed || $0.isFloating }) {
                        Button("Drop to Bed") { state.edit { $0.dropToBed() } }
                    }
                    if p.problems.contains(.outsideX) || p.problems.contains(.outsideY) || p.problems.contains(.tooTall) {
                        if p.size.x <= Voxel.bedSize && p.size.y <= Voxel.bedSize && p.size.z <= Voxel.maxHeight {
                            Button("Centre on Bed") { state.edit { $0.centreOnBed() } }
                        } else {
                            Button("Scale to Fit") {
                                state.edit {
                                    $0.setScale($0.transform.scale * $0.fitScaleFactor())
                                    $0.centreOnBed()
                                }
                            }
                        }
                    }
                }
                .controlSize(.small)
            }
            if !state.getsSupports(model), state.overhangs[model.id]?.isSignificant == true, p.canPrint {
                Label("Overhangs need support", systemImage: "building.columns")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.orange)
                HStack {
                    Button("Add Supports") { state.addSupports(to: model.id) }
                        .help(state.models.count > 1 ? "Supports for this model only" : "Turn on tree supports")
                    Button("Show") { state.tool = .supports; state.panelOpen = true }
                }
                .controlSize(.small)
            }
        }
        .padding(12)
        .frame(width: 230, alignment: .leading)
        .floatingPanel(RoundedRectangle(cornerRadius: 14))
    }
}

extension PlacementProblem {
    var isFloating: Bool { if case .floating = self { true } else { false } }
}

// MARK: - Bottom status bar


/// The same actions on a model wherever it's right-clicked (model list, model card).
struct ModelActions: View {
    @Environment(AppState.self) private var state
    let id: UUID

    var body: some View {
        Button("Duplicate") { state.select(model: id); state.duplicateModel() }
        Button("Lay Flat") { state.select(model: id); state.layFlatAutomatically() }
        Button("Repair Mesh") { state.repairModel(id) }
        Button("Cut…") { state.select(model: id); state.tool = .cut; state.prepareCut(); state.panelOpen = true }
        SupportsChoice(id: id)
        if state.models.count > 1 || state.models.first(where: { $0.id == id })?.placed.overrides.isEmpty == false {
            Button("Print Settings for This Model…") { state.select(model: id); state.tool = .settings; state.panelOpen = true }
        }
        Divider()
        Button("Delete", role: .destructive) { state.removeModel(id) }
    }
}

/// Supports for one model: like the bed, on or off. A menu in the right-click menu, a picker
/// in the Supports panel.
struct SupportsChoice: View {
    @Environment(AppState.self) private var state
    let id: UUID
    var compact = false

    var body: some View {
        let bed = state.settings.supports == .none ? "none" : state.settings.supports.title.lowercased()
        Picker(compact ? "" : "Supports", selection: Binding(
            get: { state.models.first { $0.id == id }?.placed.supportsOverride },
            set: { state.setSupports(id, $0) })) {
            Text(compact ? "Bed (\(bed))" : "Like the Bed (\(bed))").tag(Bool?.none)
            Text(compact ? "On" : "Supports On").tag(Bool?.some(true))
            Text(compact ? "Off" : "Supports Off").tag(Bool?.some(false))
        }
    }
}
