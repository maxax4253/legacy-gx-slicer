import JustPrintCore
import SwiftUI

/// Floats above the status bar while previewing: the layer slider and the line-type legend.
struct PreviewBar: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var state = state
        let count = max(state.previewLayerCount, 1)
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                Button { state.stepPreview(-1) } label: { Image(systemName: "chevron.down") }
                    .help("Previous layer (↓, ⇧↓ for 10)")
                Slider(value: Binding(
                    get: { Double(min(state.previewLayer, count - 1)) },
                    set: { state.previewLayer = Int($0.rounded()) }),
                       in: 0...Double(max(count - 1, 1)), step: 1)
                    .frame(minWidth: 240)
                    .tint(Theme.accent)
                Button { state.stepPreview(1) } label: { Image(systemName: "chevron.up") }
                    .help("Next layer (↑, ⇧↑ for 10)")
                VStack(alignment: .trailing, spacing: 0) {
                    Text("Layer \(min(state.previewLayer, count - 1) + 1) of \(count)")
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    Text(state.previewLayerHeight.map { String(format: "%.2f mm", $0) } ?? " ")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .frame(width: 104, alignment: .trailing)
                Toggle("Only this layer", isOn: $state.previewSingleLayer)
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
            }
            .buttonStyle(.borderless)

            HStack(spacing: 4) {
                ForEach(Toolpath.Kind.allCases.filter { state.previewKinds.contains($0) }, id: \.self) { kind in
                    LegendChip(kind: kind, on: !state.previewHidden.contains(kind)) {
                        state.togglePreviewKind(kind)
                    }
                }
                if let p = state.previewBuildProgress {
                    ProgressView(value: p).frame(width: 60).controlSize(.small)
                        .help("Building the preview")
                }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .frame(maxWidth: 820)
        .floatingPanel(RoundedRectangle(cornerRadius: 16))
    }
}

private struct LegendChip: View {
    let kind: Toolpath.Kind
    let on: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color(nsColor: PreviewScene.color(kind)))
                    .frame(width: 10, height: 10)
                    .opacity(on ? 1 : 0.25)
                Text(kind.title)
                    .font(.system(size: 11))
                    .foregroundStyle(on ? .primary : .tertiary)
            }
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(on ? Color.primary.opacity(0.06) : .clear, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(on ? "Hide \(kind.title.lowercased())" : "Show \(kind.title.lowercased())")
    }
}
