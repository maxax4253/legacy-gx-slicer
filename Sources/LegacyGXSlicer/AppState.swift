import AppKit
import Foundation
import UniformTypeIdentifiers
import GXSlicerCore
import Observation
import RealityKit

/// A model loaded from a file and placed on the bed.
struct LoadedModel: Identifiable {
    var id = UUID()
    let name: String
    let triangleCount: Int
    let renderMesh: MeshResource
    var placed: PlacedModel
}

enum Tool: String, CaseIterable, Identifiable {
    case view, move, rotate, scale, cut, supports, settings, connect
    var id: String { rawValue }

    var title: String {
        switch self {
        case .view: "View"
        case .move: "Move"
        case .rotate: "Rotate"
        case .scale: "Scale"
        case .cut: "Cut"
        case .supports: "Supports"
        case .settings: "Print Settings"
        case .connect: "Connect"
        }
    }

    var symbol: String {
        switch self {
        case .view: "eye"
        case .move: "arrow.up.and.down.and.arrow.left.and.right"
        case .rotate: "arrow.triangle.2.circlepath"
        case .scale: "arrow.up.left.and.arrow.down.right"
        case .cut: "scissors"
        case .supports: "building.columns"
        case .settings: "slider.horizontal.3"
        case .connect: "wifi"
        }
    }

    /// Which build stage brings the tool to life. Shown as a hint until then.
    var arrivesInStage: Int? {
        switch self {
        case .view, .move, .rotate, .scale, .cut, .settings, .supports, .connect: nil
        }
    }

    var needsModel: Bool { self == .move || self == .rotate || self == .scale || self == .cut }
}

@MainActor
@Observable
final class AppState {
    /// Everything on the bed. One of them is selected; the tools act on that one.
    var models: [LoadedModel] = [] {
        didSet { scheduleOverhangs() }
    }
    var selectedID: UUID?

    /// The selected model. Setting it replaces it in `models` (nil removes it).
    var model: LoadedModel? {
        get { models.first { $0.id == selectedID } }
        set {
            guard let i = models.firstIndex(where: { $0.id == selectedID }) else { return }
            if let newValue { models[i] = newValue } else { models.remove(at: i) }
        }
    }

    /// Faces needing support, per model as placed now (worked out in the background).
    var overhangs: [UUID: OverhangReport] = [:]
    /// Mesh problems per model (holes, flipped faces…), worked out after loading.
    var meshReports: [UUID: MeshReport] = [:]
    /// What the last repair fixed, shown on the model's card.
    var repairResults: [UUID: MeshReport] = [:]
    var repairing: Set<UUID> = []
    /// Those faces as red layers drawn over each model (in the model's own coordinates).
    var overhangMeshes: [UUID: MeshResource] = [:]
    fileprivate var overhangKeys: [UUID: ModelTransform] = [:]
    fileprivate var overhangTasks: [UUID: Task<Void, Never>] = [:]
    /// Rotate tool: the next click on a model lays that face on the bed.
    var pickingFlatFace = false
    var isLoading = false
    var errorMessage: String?
    var tool: Tool = .view
    var panelOpen = false
    var showFileImporter = false
    var camera = OrbitCamera()

    /// The user's print settings, remembered between launches.
    var settings: PrintSettings = AppState.loadSettings() {
        didSet { AppState.saveSettings(settings) }
    }
    /// The user's saved filament profiles.
    var materialProfiles: [MaterialProfile] = AppState.loadProfiles() {
        didSet { AppState.saveProfiles(materialProfiles) }
    }
    /// Cut tool: the height above the bed to cut the selected model at, and whether to stand the
    /// top part upside down (it otherwise sits on its flat cut face).
    var cutHeight: Float = 10
    var cutFlipTop = false
    var isCutting = false
    /// Finished and cancelled prints, newest first.
    var history: [HistoryEntry] = PrintHistory.load()
    var showHistory = false
    /// Files stored on the printer, once listed.
    var printerFiles: [String]?
    var isListingPrinterFiles = false
    var printerFilesError: String?
    var slice: SliceState = .idle

    /// The printer connection. All starting, resuming and cancelling goes through it.
    let printer = PrinterController()
    /// The printer's IP address, remembered between launches.
    var printerIP: String = UserDefaults.standard.string(forKey: "printerIP") ?? "10.10.100.254" {
        didSet {
            UserDefaults.standard.set(printerIP, forKey: "printerIP")
            if oldValue != printerIP { foundCameraPort = nil; cameraAvailability = .unknown }
        }
    }
    /// The printer to reconnect to at launch (by address, or by name if its address changed).
    /// nil until a real printer has been connected once.
    var rememberedPrinterName: String? = UserDefaults.standard.string(forKey: "printerName") {
        didSet { UserDefaults.standard.set(rememberedPrinterName, forKey: "printerName") }
    }
    var remembersPrinter: Bool = UserDefaults.standard.object(forKey: "rememberPrinter") as? Bool
        ?? (UserDefaults.standard.string(forKey: "printerIP") != nil) {   // connected before this setting existed
        didSet { UserDefaults.standard.set(remembersPrinter, forKey: "rememberPrinter") }
    }
    /// For development only: shows the simulated printer option. Turned on by opening the app
    /// with `--args -developerMode YES`; normal copies never show or use the simulated printer.
    let developerMode = UserDefaults.standard.bool(forKey: "developerMode")
            || UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)["useSimulatedPrinter"] != nil
    /// Use the built-in pretend printer instead of a real one (development only).
    var useSimulatedPrinter: Bool = AppState.startsSimulated {
        didSet {
            UserDefaults.standard.set(useSimulatedPrinter, forKey: "useSimulatedPrinter")
            if oldValue != useSimulatedPrinter { printer.disconnect() }
        }
    }
    var mock: MockVoxel?
    /// A copy that was left on the simulated printer by an older version goes back to the real one.
    private static var startsSimulated: Bool {
        let d = UserDefaults.standard
        let dev = d.bool(forKey: "developerMode") || d.volatileDomain(forName: UserDefaults.argumentDomain)["useSimulatedPrinter"] != nil
        if !dev, d.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?["useSimulatedPrinter"] as? Bool == true {
            d.removeObject(forKey: "useSimulatedPrinter")
        }
        return dev && d.bool(forKey: "useSimulatedPrinter")
    }
    /// The simulated printer's discovery answer and camera.
    var mockPeripherals: MockPeripherals?

    // Finding printers
    var foundPrinters: [FoundPrinter] = []
    var isSearchingPrinters = false
    /// Looks for the saved printer while its address doesn't lead to it.
    var findPrinterTask: Task<Void, Never>?
    /// Looks for the camera again now and then while none is found (it may be switched on later).
    var cameraRecheckTask: Task<Void, Never>?
    var searchedOnce = false

    // Camera
    var showCamera = false
    /// Shown automatically for the start of a print (closes itself again).
    var cameraAutoShown = false
    var cameraImage: NSImage?
    var cameraFrame: Data?
    var cameraState: MJPEGStream.State = .stopped
    var cameraStream: MJPEGStream?
    /// 0 means Automatic: the usual camera ports are tried and the one that answers is used.
    var cameraPort: Int = UserDefaults.standard.object(forKey: "cameraPortSetting") as? Int ?? 0 {
        didSet {
            UserDefaults.standard.set(cameraPort, forKey: "cameraPortSetting")
            foundCameraPort = nil
            cameraAvailability = cameraPort == 0 ? .unknown : .available
        }
    }
    /// The port Automatic found on this printer.
    var foundCameraPort: UInt16? {
        didSet { if foundCameraPort != nil { cameraAvailability = .available } }
    }
    /// Whether the connected printer has a camera on the network, checked quietly after connecting.
    var cameraAvailability: CameraAvailability = .unknown
    /// What each camera port did at the last search, to show when there's no picture.
    var cameraReport: String?
    enum CameraAvailability { case unknown, checking, available, none }
    var isFindingCamera = false
    /// Off by default: a camera streaming for a whole print is extra work for the printer.
    var cameraAtPrintStart: Bool = UserDefaults.standard.object(forKey: "cameraAtPrintStart") as? Bool ?? false {
        didSet { UserDefaults.standard.set(cameraAtPrintStart, forKey: "cameraAtPrintStart") }
    }
    var timelapseOn: Bool = UserDefaults.standard.bool(forKey: "timelapse") {
        didSet { UserDefaults.standard.set(timelapseOn, forKey: "timelapse") }
    }
    var timelapse: (recorder: TimelapseRecorder, name: String, started: Date)?
    var isSavingTimelapse = false

    // Layer preview
    let previewScene = PreviewScene()
    var previewOn = false
    var previewLayer = Int.max
    var previewLayerCount = 0
    var previewBuildProgress: Double?
    var previewHidden: Set<Toolpath.Kind> = [.travel]
    var previewSingleLayer = false
    var previewKinds: Set<Toolpath.Kind> = []
    private var previewZs: [Float] = []

    private var sliceTask: Task<Void, Never>?
    private var pipeline: SlicePipeline?

    /// Each step remembers what it changed: the transforms of some models, or (for deleting
    /// and repairing) the whole set of models. Meshes are shared, not copied, so this is cheap.
    enum UndoStep {
        case transforms([UUID: ModelTransform])
        case models([LoadedModel], selected: UUID?)
    }
    private var undoStack: [UndoStep] = []
    private var redoStack: [UndoStep] = []
    private var dragStart: ModelTransform?
    /// The last change that may be merged with the next (a slider being dragged).
    private var lastMergeable: (key: String, at: Date)?

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    // MARK: Loading

    /// Opens STL, OBJ or 3MF files and adds what's in them to the bed.
    func load(_ urls: [URL]) async {
        for url in urls { await load(url) }
    }

    func load(_ url: URL) async {
        guard ModelFiles.extensions.contains(url.pathExtension.lowercased()) else {
            errorMessage = "Legacy GX Slicer opens STL, OBJ and 3MF files. “\(url.lastPathComponent)” isn't one."
            return
        }
        isLoading = true
        defer { isLoading = false }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let parts = try await Task.detached(priority: .userInitiated) { try ModelFiles.read(url: url) }.value
            var added = [LoadedModel]()
            for part in parts {
                let placed = await Task.detached(priority: .userInitiated) { PlacedModel(mesh: part.mesh) }.value
                let resource = try await BedScene.meshResource(for: placed.base)
                added.append(LoadedModel(name: part.name, triangleCount: placed.base.triangleCount,
                                         renderMesh: resource, placed: placed))
            }
            place(added, keepingLayoutFrom: parts)
        } catch {
            errorMessage = "Couldn't open “\(url.lastPathComponent)”. \(error.localizedDescription)"
        }
    }

    /// Puts new models on the bed: a multi-object file keeps its own layout if that fits on an empty
    /// bed; otherwise each goes in the nearest free spot. Says so if something didn't fit.
    func place(_ new: [LoadedModel], keepingLayoutFrom parts: [ModelPart]) {
        guard !new.isEmpty else { return }
        var new = new
        var noRoom = false
        if models.isEmpty, new.count > 1 {
            // Keep the file's arrangement, centred, if it fits; else pack them.
            let group = parts.map(\.mesh.bounds)
            let lo = group.map(\.min).reduce(group[0].min, simd_min), hi = group.map(\.max).reduce(group[0].max, simd_max)
            let mid = (lo + hi) / 2
            for i in new.indices {
                let c = group[i].centre - mid
                new[i].placed.moveFootprint(toX: c.x, y: c.y)
            }
            let fits = new.allSatisfy(\.placed.canPrint) && BedLayout.overlaps(new.map(\.placed.bounds)).isEmpty
            if !fits {
                if let centres = BedLayout.arrange(new.map { SIMD2($0.placed.size.x, $0.placed.size.y) }) {
                    for i in new.indices { new[i].placed.moveFootprint(toX: centres[i].x, y: centres[i].y) }
                } else { noRoom = true }
            }
        } else {
            var taken = models.map(\.placed.bounds)
            for i in new.indices {
                if let c = BedLayout.freeSpot(for: SIMD2(new[i].placed.size.x, new[i].placed.size.y), avoiding: taken) {
                    new[i].placed.moveFootprint(toX: c.x, y: c.y)
                } else if !taken.isEmpty || !new[i].placed.canPrint {
                    noRoom = noRoom || !taken.isEmpty
                }
                taken.append(new[i].placed.bounds)
            }
        }
        recordModels()
        models += new
        selectedID = new.last?.id
        for m in new { checkMesh(m) }
        camera.frame(height: models.map(\.placed.size.z).max() ?? 20)
        if noRoom {
            errorMessage = "There wasn't room for everything on the bed. Try Model › Arrange All, or scale models down."
        }
    }

    // MARK: Checking and repairing meshes

    /// Looks for holes, flipped faces and other mesh problems in the background.
    func checkMesh(_ m: LoadedModel) {
        let id = m.id, mesh = m.placed.base
        Task {
            let report = await Task.detached(priority: .utility) { MeshRepair.check(mesh) }.value
            if models.contains(where: { $0.id == id }) { meshReports[id] = report }
        }
    }

    /// Repairs one model's mesh: joins loose corners, removes broken and duplicate faces, turns
    /// flipped and inside-out faces round and closes holes. Keeps its place. Can be undone.
    func repairModel(_ id: UUID? = nil) {
        guard let id = id ?? selectedID, let old = models.first(where: { $0.id == id }), !repairing.contains(id) else { return }
        repairing.insert(id)
        Task {
            defer { repairing.remove(id) }
            let base = old.placed.base, transform = old.placed.transform
            let (mesh, report) = await Task.detached(priority: .userInitiated) { MeshRepair.repair(base) }.value
            guard let i = models.firstIndex(where: { $0.id == id }) else { return }
            if report.isClean {
                meshReports[id] = report
                repairResults[id] = report
                return
            }
            var placed = await Task.detached(priority: .userInitiated) { PlacedModel(mesh: mesh) }.value
            placed.setTransform(transform)
            guard let resource = try? await BedScene.meshResource(for: placed.base),
                  let j = models.firstIndex(where: { $0.id == id }), j == i else { return }
            cancelSlice()
            recordModels()
            let fixed = LoadedModel(name: old.name, triangleCount: placed.base.triangleCount,
                                    renderMesh: resource, placed: placed)
            models[j] = fixed
            if selectedID == id { selectedID = fixed.id }
            meshReports[fixed.id] = MeshRepair.check(placed.base)
            repairResults[fixed.id] = report
        }
    }

    /// Removes the selected model. Can be undone.
    func removeModel() {
        guard let id = selectedID else { return }
        removeModel(id)
    }

    /// Removes one model. Can be undone.
    func removeModel(_ id: UUID) {
        guard let i = models.firstIndex(where: { $0.id == id }) else { return }
        cancelSlice()
        recordModels()
        models.remove(at: i)
        if selectedID == id { selectedID = models.isEmpty ? nil : models[min(i, models.count - 1)].id }
        if models.isEmpty { leaveModelTools() }
    }

    /// Takes everything off the bed. Can be undone.
    func clearBed() {
        guard !models.isEmpty else { return }
        cancelSlice()
        slice = .idle
        recordModels()
        models = []
        selectedID = nil
        leaveModelTools()
    }

    private func leaveModelTools() {
        if tool.needsModel { tool = .view }
        pickingFlatFace = false
    }

    /// Remembers every model as it is now, for undoing a delete or repair.
    func recordModels() {
        undoStack.append(.models(models, selected: selectedID))
        if undoStack.count > 200 { undoStack.removeFirst() }
        redoStack = []
        lastMergeable = nil
    }

    /// Like `recordModels`, but changes to the same thing in quick succession (dragging a slider)
    /// make one undo step, not one per tick.
    func recordModels(merging key: String) {
        if let m = lastMergeable, m.key == key, Date().timeIntervalSince(m.at) < 1.5 {
            lastMergeable = (key, Date())
            return
        }
        recordModels()
        lastMergeable = (key, Date())
    }


    func select(model id: UUID) {
        guard models.contains(where: { $0.id == id }) else { return }
        selectedID = id
    }

    /// Adds a copy of the selected model next to the others.
    func duplicateModel() {
        guard var copy = model else { return }
        copy.id = UUID()
        place([copy], keepingLayoutFrom: [])
    }

    /// Packs every model on the bed in neat rows, centred. One undo step.
    func arrangeAll() {
        guard !models.isEmpty else { return }
        guard let centres = BedLayout.arrange(models.map { SIMD2($0.placed.size.x, $0.placed.size.y) }) else {
            errorMessage = "These models don't all fit on the 150 mm bed together. Remove or scale some down, then try again."
            return
        }
        var before = [UUID: ModelTransform]()
        for i in models.indices {
            before[models[i].id] = models[i].placed.transform
            models[i].placed.moveFootprint(toX: centres[i].x, y: centres[i].y)
            models[i].placed.dropToBed()
        }
        record(before)
    }

    /// Indices of models that overlap another model.
    var overlappingIDs: Set<UUID> {
        var out = Set<UUID>()
        for (i, j) in BedLayout.overlaps(models.map(\.placed.bounds)) {
            out.insert(models[i].id)
            out.insert(models[j].id)
        }
        return out
    }

    // MARK: Editing (every change goes through here so it can be undone)

    func edit(_ change: (inout PlacedModel) -> Void) {
        guard var m = model else { return }
        let before = m.placed.transform
        change(&m.placed)
        guard m.placed.transform != before else { return }
        record([m.id: before])
        model = m
    }

    private func record(_ before: [UUID: ModelTransform]) {
        undoStack.append(.transforms(before))
        if undoStack.count > 200 { undoStack.removeFirst() }
        redoStack = []
    }

    /// Dragging moves live but records one undo step for the whole drag.
    func dragModel(by d: SIMD3<Float>) {
        guard model != nil else { return }
        if dragStart == nil { dragStart = model!.placed.transform }
        model!.placed.move(by: d)
    }

    func endDrag() {
        guard let start = dragStart, let m = model else { return }
        dragStart = nil
        if m.placed.transform != start { record([m.id: start]) }
    }

    func undo() {
        lastMergeable = nil
        guard let step = undoStack.popLast() else { return }
        redoStack.append(apply(step))
    }

    func redo() {
        lastMergeable = nil
        guard let step = redoStack.popLast() else { return }
        undoStack.append(apply(step))
    }

    /// Puts back what the step remembers and returns the step that undoes that.
    private func apply(_ step: UndoStep) -> UndoStep {
        switch step {
        case .transforms(let transforms):
            var old = [UUID: ModelTransform]()
            for i in models.indices {
                guard let t = transforms[models[i].id] else { continue }
                old[models[i].id] = models[i].placed.transform
                models[i].placed.setTransform(t)
            }
            if let id = transforms.keys.first, models.contains(where: { $0.id == id }) { selectedID = id }
            return .transforms(old)
        case .models(let snapshot, let selected):
            let current = UndoStep.models(models, selected: selectedID)
            cancelSlice()
            models = snapshot
            selectedID = selected ?? models.first?.id
            if models.isEmpty { leaveModelTools() }
            return current
        }
    }

    // MARK: Lay flat

    /// Lays the selected model on its biggest flat face.
    func layFlatAutomatically() {
        guard let m = model else { return }
        guard let n = m.placed.bestFlatNormal() else {
            errorMessage = "“\(m.name)” has no flat face to lay it on."
            return
        }
        edit { $0.layFlat(normal: n) }
    }

    /// Called for a click on a model while picking a face.
    func layFlat(model id: UUID, triangle: Int) {
        select(model: id)
        guard let m = model else { return }
        let n = m.placed.worldNormal(ofTriangle: triangle)
        edit { $0.layFlat(normal: n) }
        pickingFlatFace = false
    }

    // MARK: Tools

    func select(_ t: Tool) {
        if t == .cut { prepareCut() }
        if tool == t {
            panelOpen.toggle()
        } else {
            tool = t
            panelOpen = true
        }
    }
}

// MARK: - Slicing

/// What the last slice produced, and for which models, placements and settings.
struct SliceOutcome {
    let id = UUID()
    let output: SlicePipeline.Output
    let placement: [UUID: ModelTransform]
    let supportChoices: [UUID: Bool]
    var modelOverrides: [UUID: ModelOverrides] = [:]
    let settings: PrintSettings
    let modelName: String
}

enum SliceState {
    case idle
    case slicing(progress: Double)
    case done(SliceOutcome)
    case failed(String)

    var isSlicing: Bool { if case .slicing = self { true } else { false } }
}

extension AppState {
    /// The finished slice, if it still matches the model and settings on screen.
    var currentSlice: SliceOutcome? {
        guard case .done(let o) = slice, !models.isEmpty, o.settings == settings,
              o.placement == currentPlacement, o.supportChoices == currentSupportChoices,
              o.modelOverrides == currentModelOverrides else { return nil }
        return o
    }

    /// A finished slice that no longer matches (the model moved or settings changed).
    var sliceIsStale: Bool {
        if case .done = slice { return currentSlice == nil }
        return false
    }

    var currentPlacement: [UUID: ModelTransform] {
        Dictionary(uniqueKeysWithValues: models.map { ($0.id, $0.placed.transform) })
    }

    /// Models whose supports differ from the bed-wide setting.
    var currentSupportChoices: [UUID: Bool] {
        Dictionary(uniqueKeysWithValues: models.compactMap { m in m.placed.supportsOverride.map { (m.id, $0) } })
    }

    /// Whether this model gets supports: its own choice, or the bed-wide setting.
    func getsSupports(_ m: LoadedModel) -> Bool {
        m.placed.supportsOverride ?? (settings.supports != .none)
    }

    /// Supports for one model: true or false, or nil to follow the bed-wide setting. Undoable.
    func setSupports(_ id: UUID, _ on: Bool?) {
        guard let i = models.firstIndex(where: { $0.id == id }), models[i].placed.supportsOverride != on else { return }
        recordModels()
        models[i].placed.supportsOverride = on
    }

    /// "Add Supports" on a model's card: with one model, the bed-wide setting; with several,
    /// just that model.
    func addSupports(to id: UUID) {
        if models.count == 1 {
            setSupports(id, nil)
            settings.supports = .tree
        } else {
            setSupports(id, true)
        }
    }

    var canSlice: Bool {
        guard !models.isEmpty, !slice.isSlicing else { return false }
        return models.allSatisfy(\.placed.canPrint) && settings.problems.isEmpty
    }

    /// The name for the sliced file: the model's, or the first one's plus a count.
    var plateName: String {
        guard let first = (model ?? models.first)?.name else { return "print" }
        return models.count > 1 ? "\(first)-and-\(models.count - 1)-more" : first
    }

    func startSlice() {
        guard canSlice else { return }
        let settings = settings
        let placed = models.map(\.placed)
        let placement = currentPlacement
        let supportChoices = currentSupportChoices
        let modelOverrides = currentModelOverrides
        let name = plateName
        previewOn = false
        slice = .slicing(progress: 0)
        sliceTask = Task { [weak self] in
            guard let self else { return }
            do {
                let pipeline = try self.loadPipeline()
                let work = FileManager.default.temporaryDirectory
                    .appendingPathComponent("LegacyGXSlicer-\(UUID().uuidString)", isDirectory: true)
                defer { try? FileManager.default.removeItem(at: work) }
                let output = try await pipeline.slice(placed, settings: settings, workFolder: work) { p in
                    Task { @MainActor [weak self] in
                        if case .slicing = self?.slice { self?.slice = .slicing(progress: p) }
                    }
                }
                guard !Task.isCancelled else { return }
                self.slice = .done(SliceOutcome(output: output, placement: placement, supportChoices: supportChoices,
                                                modelOverrides: modelOverrides, settings: settings, modelName: name))
                // Show what will print: layers, supports, raft and all.
                if !self.isPreviewing { self.togglePreview() }
            } catch is CancellationError {
                self.slice = .idle
            } catch CuraEngineRunner.RunError.cancelled {
                self.slice = .idle
            } catch {
                self.slice = .failed(error.localizedDescription)
            }
        }
    }

    func cancelSlice() {
        sliceTask?.cancel()
        sliceTask = nil
        if slice.isSlicing { slice = .idle }
    }

    private func loadPipeline() throws -> SlicePipeline {
        if let pipeline { return pipeline }
        let p = try SlicePipeline(engine: AppState.engineRunner())
        pipeline = p
        return p
    }

    /// Inside the app the engine lives in Contents/Helpers; when run from the source tree, in vendor/.
    static func engineRunner() -> CuraEngineRunner {
        let contents = Bundle.main.bundleURL.appendingPathComponent("Contents")
        let helper = contents.appendingPathComponent("Helpers/CuraEngine")
        if FileManager.default.isExecutableFile(atPath: helper.path) {
            return CuraEngineRunner(executable: helper,
                                    definitionsFolder: contents.appendingPathComponent("Resources/curaengine/definitions"))
        }
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        return CuraEngineRunner(folder: source.appendingPathComponent("vendor/curaengine"))
    }

    /// Asks where to save, checks the file once more, and writes it.
    func saveGX() {
        guard let outcome = currentSlice else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "gx") ?? .data]
        panel.nameFieldStringValue = outcome.modelName + ".gx"
        panel.message = "Save the sliced file for the Voxel"
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                do {
                    let report = try GCodeCheck.check(gx: outcome.output.gx)
                    guard report.ok else {
                        self?.errorMessage = "Not saved: the safety check found a problem. \(report.issues.first?.description ?? "")"
                        return
                    }
                    try outcome.output.gx.write(to: url, options: .atomic)
                } catch {
                    self?.errorMessage = "Couldn't save the file. \(error.localizedDescription)"
                }
            }
        }
    }

    // MARK: Settings storage

    private static let settingsKey = "printSettings"

    static func loadSettings() -> PrintSettings {
        guard let d = UserDefaults.standard.data(forKey: settingsKey),
              let s = try? JSONDecoder().decode(PrintSettings.self, from: d) else { return PrintSettings() }
        return s
    }

    static func saveSettings(_ s: PrintSettings) {
        if let d = try? JSONEncoder().encode(s) { UserDefaults.standard.set(d, forKey: settingsKey) }
    }
}

// MARK: - Printer

extension AppState {
    func connectPrinter() {
        Task {
            if useSimulatedPrinter {
                do {
                    let m = try startSimulatedPrinter()
                    await printer.connect(host: "127.0.0.1", port: m.port)
                } catch {
                    printer.message = "The simulated printer couldn't start. \(error.localizedDescription)"
                }
            } else {
                await printer.connect(host: printerIP)
                if printer.isOnline {
                    remembersPrinter = true
                    if let name = printer.machine?.displayName { rememberedPrinterName = name }
                }
            }
            if printer.isOnline { Notifier.requestPermission() }
            checkForCamera()
        }
    }

    func disconnectPrinter() {
        findPrinterTask?.cancel()
        findPrinterTask = nil
        cameraRecheckTask?.cancel()
        cameraRecheckTask = nil
        printer.disconnect()
    }

    var printerAddressLabel: String {
        if useSimulatedPrinter { return "Simulated printer" }
        return printer.machine?.displayName ?? rememberedPrinterName ?? printerIP
    }

    var canPrint: Bool {
        guard currentSlice != nil, printer.isOnline, printer.activity == .idle else { return false }
        return printer.status?.state == .ready || printer.status?.state == .completed
    }

    var printHelp: String {
        if currentSlice == nil { return models.isEmpty ? "Open a model first" : "Slice first, then print" }
        if !printer.isOnline { return "Connect to the printer first" }
        if printer.activity != .idle { return "Busy sending to the printer" }
        if let s = printer.status?.state, s != .ready, s != .completed { return "The printer is \(s.title.lowercased())" }
        return "Send to the printer and print (asks first)"
    }

    /// Print button: asks for confirmation, or opens the Connect panel if not connected.
    func printCurrentSlice() {
        guard let outcome = currentSlice else { return }
        guard printer.isOnline else { tool = .connect; panelOpen = true; return }
        printer.requestPrint(name: outcome.modelName, gx: outcome.output.gx)
    }

    /// File > Print .gx File…: a file sliced earlier (by Legacy GX Slicer or FlashPrint).
    func choosePrintFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "gx") ?? .data]
        panel.message = "Choose a sliced .gx file to print on the Voxel"
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in self?.printGXFile(url) }
        }
    }

    func printGXFile(_ url: URL) {
        guard printer.isOnline else {
            errorMessage = "Connect to the printer first (the Connect tool on the right)."
            return
        }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            printer.requestPrint(name: url.deletingPathExtension().lastPathComponent, gx: try Data(contentsOf: url))
        } catch {
            errorMessage = "Couldn't read “\(url.lastPathComponent)”. \(error.localizedDescription)"
        }
    }

    func shutDown() {
        stopCamera()
        printer.shutDown()
        mock?.stop()
        mockPeripherals?.stop()
    }
}

// MARK: - Layer preview

extension AppState {
    /// Preview is showing (it ends by itself when the model or settings change).
    var isPreviewing: Bool { previewOn && currentSlice != nil }

    func togglePreview() {
        if isPreviewing { previewOn = false; return }
        guard let outcome = currentSlice else { return }
        previewOn = true
        panelOpen = false
        if previewScene.sliceID != outcome.id {
            previewLayerCount = outcome.output.layerCount
            previewLayer = max(outcome.output.layerCount - 1, 0)
            previewZs = []
            previewScene.onProgress = { [weak self] p in self?.previewBuildProgress = p }
            previewScene.onLayers = { [weak self] zs, kinds in
                guard let self else { return }
                self.previewKinds = kinds
                self.previewZs = zs
                self.previewLayerCount = zs.count
                self.previewLayer = max(zs.count - 1, 0)
            }
            previewScene.load(outcome.output.gx, sliceID: outcome.id)
        }
    }

    func stepPreview(_ delta: Int) {
        guard isPreviewing, previewLayerCount > 0 else { return }
        previewLayer = min(max(previewLayer + delta, 0), previewLayerCount - 1)
    }

    var previewLayerHeight: Float? {
        previewZs.indices.contains(previewLayer) ? previewZs[previewLayer] : nil
    }

    func togglePreviewKind(_ k: Toolpath.Kind) {
        if previewHidden.contains(k) { previewHidden.remove(k) } else { previewHidden.insert(k) }
    }
}

// MARK: - Overhangs

extension AppState {
    /// The supports panel is open, so the red overhang layer should show.
    var showsOverhangs: Bool { tool == .supports && panelOpen && !isPreviewing }

    /// Overhangs are worth supports and supports are off.
    var suggestsSupports: Bool {
        settings.supports == .none
            && models.filter { !getsSupports($0) }.compactMap { overhangs[$0.id]?.area }.reduce(0, +) >= OverhangReport.significantArea
    }

    /// Overhang area across everything on the bed, in mm².
    var totalOverhangArea: Float {
        models.compactMap { overhangs[$0.id]?.area }.reduce(0, +)
    }

    /// Every model's overhangs have been worked out.
    var overhangsReady: Bool { models.allSatisfy { overhangs[$0.id] != nil } }

    fileprivate func scheduleOverhangs() {
        let ids = Set(models.map(\.id))
        for id in overhangKeys.keys where !ids.contains(id) {
            overhangTasks[id]?.cancel()
            overhangTasks[id] = nil
            overhangKeys[id] = nil
            overhangs[id] = nil
            overhangMeshes[id] = nil
        }
        for m in models {
            if overhangKeys[m.id] == m.placed.transform { continue }
            overhangKeys[m.id] = m.placed.transform
            overhangTasks[m.id]?.cancel()
            let placed = m.placed
            let id = m.id
            overhangTasks[id] = Task {
                // Wait for a drag or a run of typing to settle.
                try? await Task.sleep(for: .milliseconds(150))
                if Task.isCancelled { return }
                let report = await Task.detached(priority: .utility) { Overhangs.find(in: placed) }.value
                guard !Task.isCancelled, self.models.contains(where: { $0.id == id }) else { return }
                let oldTriangles = self.overhangs[id]?.triangles
                self.overhangs[id] = report
                if report.triangles != oldTriangles {
                    self.overhangMeshes[id] = try? await BedScene.overlayMesh(for: placed.base, triangles: report.triangles)
                }
            }
        }
    }
}
