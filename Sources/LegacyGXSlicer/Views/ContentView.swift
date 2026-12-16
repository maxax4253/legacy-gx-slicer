import GXSlicerCore
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Environment(AppState.self) private var state
    @State private var dropTargeted = false

    var body: some View {
        @Bindable var state = state
        ZStack {
            BedView()
                .ignoresSafeArea()

            if state.models.isEmpty && !state.isLoading {
                EmptyHint()
                    .allowsHitTesting(false)
            }
            if state.isLoading {
                ProgressView("Opening…")
                    .padding(20)
                    .floatingPanel(RoundedRectangle(cornerRadius: 14))
            }
            if dropTargeted {
                RoundedRectangle(cornerRadius: 18)
                    .strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 3, dash: [10, 6]))
                    .padding(12)
                    .allowsHitTesting(false)
            }

            chrome

            if state.showCamera {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        CameraCard()
                    }
                }
                // Clear of the tool strip on the right, and never past the window's edge.
                .padding(.trailing, 72)
                .padding(.bottom, state.isPreviewing ? 150 : 76)
                .transition(.scale(scale: 0.96, anchor: .bottomTrailing).combined(with: .opacity))
            }

            VStack {
                SliceStatusCard()
                    .padding(.top, 66)
                Spacer()
            }
        }
        .ignoresSafeArea()
        .animation(.snappy(duration: 0.2), value: state.showCamera)
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter { ModelFiles.extensions.contains($0.pathExtension.lowercased()) }
            guard !files.isEmpty else {
                state.errorMessage = "Legacy GX Slicer opens STL, OBJ and 3MF files."
                return false
            }
            Task { await state.load(files) }
            return true
        } isTargeted: { dropTargeted = $0 }
        .fileImporter(isPresented: $state.showFileImporter, allowedContentTypes: UTType.models,
                      allowsMultipleSelection: true) { result in
            if case .success(let urls) = result {
                Task { await state.load(urls) }
            }
        }
        .alert("Something went wrong", isPresented: Binding(
            get: { state.errorMessage != nil },
            set: { if !$0 { state.errorMessage = nil } })
        ) {
            Button("OK") { state.errorMessage = nil }
        } message: {
            Text(state.errorMessage ?? "")
        }
        .printerConfirmations(state)
        .sheet(isPresented: $state.showHistory) { HistoryView().environment(state) }
    }

    /// Everything that floats over the bed.
    private var chrome: some View {
        VStack(spacing: 0) {
            // Top row: window-drag strip with the toolbar centred in it.
            ZStack {
                Color.clear
                    .frame(height: 52)
                    .contentShape(Rectangle())
                    .gesture(WindowDragGesture())
                MainToolbar()
            }
            .padding(.top, 8)

            HStack(alignment: .top, spacing: 0) {
                VStack(alignment: .leading, spacing: 10) {
                    FileButton()
                    if state.models.count > 1 {
                        ModelListCard()
                    }
                    if let model = state.model {
                        ModelInfoCard(model: model)
                    }
                }
                .padding(.leading, 16)
                Spacer(minLength: 0)
                if state.panelOpen {
                    ToolPanel()
                        .padding(.trailing, 10)
                        .padding(.top, 40)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
                ToolStrip()
                    .padding(.trailing, 16)
                    .padding(.top, 40)
            }
            .padding(.top, 4)
            .animation(.snappy(duration: 0.2), value: state.panelOpen)

            Spacer(minLength: 0)

            PrinterMessage()
                .padding(.bottom, 8)

            if state.isPreviewing {
                PreviewBar()
                    .padding(.horizontal, 80)
                    .padding(.bottom, 10)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            HStack(alignment: .bottom, spacing: 12) {
                PrinterButton()
                StatusBar()
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
        }
    }
}

private struct EmptyHint: View {
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "square.and.arrow.down.on.square")
                .font(.system(size: 34, weight: .light))
            Text("Drop STL, OBJ or 3MF files here")
                .font(.title3.weight(.medium))
            Text("or click the + button to open one")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .foregroundStyle(.primary.opacity(0.75))
        .padding(.horizontal, 28)
        .padding(.vertical, 22)
        .floatingPanel(RoundedRectangle(cornerRadius: 18))
        .offset(y: -40)
    }
}
