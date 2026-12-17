import AppKit
import GXSlicerCore
import simd

// MARK: - Material profiles

extension AppState {
    private static let profilesKey = "materialProfiles"

    static func loadProfiles() -> [MaterialProfile] {
        guard let d = UserDefaults.standard.data(forKey: profilesKey),
              let p = try? JSONDecoder().decode([MaterialProfile].self, from: d) else { return [] }
        return p
    }

    static func saveProfiles(_ p: [MaterialProfile]) {
        if let d = try? JSONEncoder().encode(p) { UserDefaults.standard.set(d, forKey: profilesKey) }
    }

    /// Saves what's set now (material, temperatures) as a new profile and switches to it.
    @discardableResult
    func saveProfileFromCurrent(named name: String) -> MaterialProfile {
        var p = MaterialProfile(name: name, base: settings.material)
        p.nozzleTemp = settings.effectiveNozzleTemp
        p.bedTemp = settings.effectiveBedTemp
        p.fanPercent = settings.fanPercent
        p.printSpeed = settings.printSpeed
        p.density = settings.density
        materialProfiles.append(p)
        settings.use(p)
        return p
    }

    /// Stores changes to a profile, and uses them at once if it's the one in use.
    func updateProfile(_ p: MaterialProfile) {
        guard let i = materialProfiles.firstIndex(where: { $0.id == p.id }) else { return }
        materialProfiles[i] = p
        if settings.profile?.id == p.id { settings.use(p) }
    }

    func deleteProfile(_ id: UUID) {
        materialProfiles.removeAll { $0.id == id }
        if settings.profile?.id == id { settings.use(nil) }
    }
}

// MARK: - Settings for one model

extension AppState {
    var currentModelOverrides: [UUID: ModelOverrides] {
        Dictionary(uniqueKeysWithValues: models.compactMap { m in m.placed.overrides.isEmpty ? nil : (m.id, m.placed.overrides) })
    }

    /// Changes one model's own settings. Undoable; changes with the same `merging` key in quick
    /// succession (a slider drag) are one undo step.
    func setOverrides(_ id: UUID, merging: String? = nil, _ change: (inout ModelOverrides) -> Void) {
        guard let i = models.firstIndex(where: { $0.id == id }) else { return }
        var o = models[i].placed.overrides
        change(&o)
        guard o != models[i].placed.overrides else { return }
        if let merging { recordModels(merging: "\(id)-\(merging)") } else { recordModels() }
        models[i].placed.overrides = o
    }

    /// The settings a model will actually print with.
    func effectiveSettings(for m: LoadedModel) -> PrintSettings { settings.applying(m.placed.overrides) }
}

// MARK: - Cutting

extension AppState {
    /// Where the cut tool's plane sits, for the selected model.
    var cutPlane: (centre: SIMD3<Float>, size: SIMD2<Float>)? {
        guard tool == .cut, panelOpen, !isPreviewing, let m = model else { return nil }
        let b = m.placed.bounds
        return (SIMD3(b.centre.x, b.centre.y, min(max(cutHeight, 0), b.max.z)),
                SIMD2(b.size.x + 12, b.size.y + 12))
    }

    /// Keeps the cut inside the selected model (halfway up when the tool opens).
    func prepareCut() {
        guard let m = model else { return }
        let h = m.placed.size.z
        if cutHeight <= 0.2 || cutHeight >= h - 0.2 { cutHeight = (h / 2 * 10).rounded() / 10 }
    }

    /// Cuts the selected model level at `cutHeight` into two solid parts. The bottom stays where
    /// it is; the top goes beside it on its flat cut face, or upside down if `cutFlipTop`. Undoable.
    func cutSelected() {
        guard let m = model, !isCutting else { return }
        let height = cutHeight, flip = cutFlipTop
        let world = m.placed.transformedMesh()
        isCutting = true
        Task {
            defer { isCutting = false }
            let parts = await Task.detached(priority: .userInitiated) { () -> (PlacedModel, PlacedModel)? in
                guard let r = MeshCut.cut(world, atZ: height) else { return nil }
                var lower = PlacedModel(mesh: r.below)
                let c = r.below.bounds.centre
                lower.moveFootprint(toX: c.x, y: c.y)
                let top = flip ? Mesh(vertices: r.above.vertices.map { SIMD3($0.x, -$0.y, -$0.z) }) : r.above
                // Turning over reverses no faces: (x, y, z) → (x, −y, −z) is a half turn about X.
                return (lower, PlacedModel(mesh: top))
            }.value
            guard let parts else {
                errorMessage = "The cut has to go through the model: pick a height between its bottom and top."
                return
            }
            var (lower, upper) = parts
            lower.supportsOverride = m.placed.supportsOverride
            lower.overrides = m.placed.overrides
            upper.supportsOverride = m.placed.supportsOverride
            upper.overrides = m.placed.overrides
            guard let lowRes = try? await BedScene.meshResource(for: lower.base),
                  let upRes = try? await BedScene.meshResource(for: upper.base),
                  let i = models.firstIndex(where: { $0.id == m.id }) else {
                errorMessage = "Couldn't show the cut parts."
                return
            }
            cancelSlice()
            recordModels()
            let bottom = LoadedModel(name: "\(m.name) bottom", triangleCount: lower.base.triangleCount,
                                     renderMesh: lowRes, placed: lower)
            var top = LoadedModel(name: "\(m.name) top", triangleCount: upper.base.triangleCount,
                                  renderMesh: upRes, placed: upper)
            models[i] = bottom
            var taken = models.map(\.placed.bounds)
            taken.append(bottom.placed.bounds)
            if let c = BedLayout.freeSpot(for: SIMD2(top.placed.size.x, top.placed.size.y), avoiding: taken) {
                top.placed.moveFootprint(toX: c.x, y: c.y)
            }
            models.append(top)
            selectedID = top.id
            checkMesh(bottom)
            checkMesh(top)
            if !top.placed.canPrint || overlappingIDs.contains(top.id) {
                errorMessage = "Cut in two, but there wasn't a free spot for the top part. Try Model › Arrange All."
            }
            prepareCut()
        }
    }
}

// MARK: - Print history

extension AppState {
    /// A print this app started is under way: note it, with a copy of its file.
    func recordPrintStarted(name: String, gx: Data?, seconds: Int?) {
        // Older prints still marked as running ended without the app seeing it.
        for i in history.indices where history[i].outcome == .printing {
            history[i].outcome = .unknown
        }
        var e = HistoryEntry(name: name, started: Date(), printer: printerAddressLabel, estimate: seconds)
        if let gx {
            if let header = try? GX.read(gx).header {
                e.filamentMM = Int(header.filamentMM)
                e.estimate = e.estimate ?? Int(header.printSeconds)
            }
            if let s = currentSlice, s.output.gx == gx {
                e.settings = s.settings
                e.grams = s.output.grams
                let own = models.filter { !$0.placed.overrides.isEmpty || $0.placed.supportsOverride != nil }
                    .map { ModelSettingsRecord(name: $0.name, overrides: $0.placed.overrides, supports: $0.placed.supportsOverride) }
                e.modelSettings = own.isEmpty ? nil : own
            }
            e.fileName = PrintHistory.store(gx, id: e.id)
        } else if let earlier = history.first(where: { $0.name == name || $0.name + ".gx" == name }) {
            // Reprinted from the printer's storage: the details are the same as last time.
            e.filamentMM = earlier.filamentMM
            e.grams = earlier.grams
            e.settings = earlier.settings
            e.modelSettings = earlier.modelSettings
            e.estimate = earlier.estimate
        }
        history.insert(e, at: 0)
        PrintHistory.trim(&history)
        PrintHistory.save(history)
    }

    /// The running print ended.
    func recordPrintEnded(_ outcome: HistoryEntry.Outcome) {
        guard let i = history.firstIndex(where: { $0.outcome == .printing }) else { return }
        history[i].outcome = outcome
        history[i].ended = Date()
        PrintHistory.save(history)
    }

    func deleteHistory(_ id: UUID) {
        guard let i = history.firstIndex(where: { $0.id == id }) else { return }
        PrintHistory.remove(fileOf: history[i])
        history.remove(at: i)
        PrintHistory.save(history)
    }

    /// Sends the stored file again (asks first, like every print).
    func reprint(_ e: HistoryEntry) {
        guard let url = PrintHistory.url(of: e), let gx = try? Data(contentsOf: url) else {
            errorMessage = "The file for “\(e.name)” is no longer kept. Only the latest \(PrintHistory.filesKept) prints keep their file."
            return
        }
        guard printer.isOnline else {
            errorMessage = "Connect to the printer first (the Connect tool on the right)."
            return
        }
        showHistory = false
        printer.requestPrint(name: e.name, gx: gx)
    }

    /// Uses the settings a past print was sliced with, including the settings its models had of
    /// their own, for models on the bed with the same names.
    func useSettings(of e: HistoryEntry) {
        guard let s = e.settings else { return }
        settings = s
        if let p = s.profile, !materialProfiles.contains(where: { $0.id == p.id }) { materialProfiles.append(p) }
        let records = e.modelSettings ?? []
        let matches = models.indices.filter { i in records.contains { $0.name == models[i].name } }
        var missed = Set(records.map(\.name))
        if !matches.isEmpty || models.contains(where: { !$0.placed.overrides.isEmpty || $0.placed.supportsOverride != nil }) {
            recordModels()
        }
        for i in models.indices {
            if let r = records.first(where: { $0.name == models[i].name }) {
                models[i].placed.overrides = r.overrides
                models[i].placed.supportsOverride = r.supports
                missed.remove(r.name)
            } else {
                models[i].placed.overrides = ModelOverrides()
                models[i].placed.supportsOverride = nil
            }
        }
        showHistory = false
        if !missed.isEmpty {
            errorMessage = "Settings used. Some models in that print had settings of their own (\(missed.sorted().joined(separator: ", "))); open them to use those too."
        }
    }

    func saveHistoryFile(_ e: HistoryEntry) {
        guard let url = PrintHistory.url(of: e) else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = e.name.hasSuffix(".gx") ? e.name : e.name + ".gx"
        panel.begin { response in
            guard response == .OK, let dest = panel.url else { return }
            try? FileManager.default.removeItem(at: dest)
            try? FileManager.default.copyItem(at: url, to: dest)
        }
    }
}

// MARK: - Files on the printer

extension AppState {
    func listPrinterFiles() {
        guard !isListingPrinterFiles else { return }
        isListingPrinterFiles = true
        printerFilesError = nil
        Task {
            defer { isListingPrinterFiles = false }
            do {
                printerFiles = try await printer.storedFiles()
            } catch {
                printerFilesError = error.localizedDescription
            }
        }
    }

    /// Prints a file already on the printer (asks first). Its time comes from the history, if
    /// this app printed it before.
    func printStoredFile(_ name: String) {
        let earlier = history.first { $0.name == name || VoxelProtocol.safeFileName($0.name) == name }
        printer.requestStartStored(name: name, seconds: earlier?.estimate)
    }
}
