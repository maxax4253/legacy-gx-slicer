import Foundation
import simd
import Testing
@testable import GXSlicerCore

private let projectRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
private let engineFolder = projectRoot.appendingPathComponent("vendor/curaengine")
private let rodCover = projectRoot.appendingPathComponent("reference/rod_cover.gx")
private let engineInstalled = FileManager.default.isExecutableFile(atPath: engineFolder.appendingPathComponent("CuraEngine").path)

// MARK: - Python expression evaluator

private func py(_ s: String, _ vars: [String: PyValue] = [:]) throws -> PyValue {
    try PyExpression(s).evaluate { name in
        guard let v = vars[name] else { throw PyError("no \(name)") }
        return v
    }
}

@Test func pythonArithmeticAndPrecedence() throws {
    #expect(try py("1 + 2 * 3") == .number(7))
    #expect(try py("-2 ** 2") == .number(-4))
    #expect(try py("2 ** -1") == .number(0.5))
    #expect(try py("7 // 2") == .number(3))
    #expect(try py("-7 % 3") == .number(2))           // Python's sign rule
    #expect(try py("1 if 2 > 3 else 4 if 1 else 5") == .number(4))
    #expect(try py("0 < 1 < 2") == .bool(true))
    #expect(try py("0 < 1 > 2") == .bool(false))
}

@Test func pythonRoundsHalfToEven() throws {
    #expect(try py("round(2.5)") == .number(2))
    #expect(try py("round(3.5)") == .number(4))
    #expect(try py("round(1.23456, 4)") == .number(1.2346))
    #expect(try py("int(-2.7)") == .number(-2))
}

@Test func pythonLogicReturnsOperands() throws {
    #expect(try py("0 or 'x'") == .string("x"))
    #expect(try py("'a' and 0") == .number(0))
    #expect(try py("p in ['raft', 'brim']", ["p": .string("brim")]) == .bool(true))
    #expect(try py("p not in ['raft']", ["p": .string("brim")]) == .bool(true))
    #expect(try py("max(extruderValues('w'))", ["w": .number(3)]) == .number(3))
    #expect(try py("[0, 90] if p == 'octagon' else [ ]", ["p": .string("grid")]) == .list([]))
    #expect(try py("math.sqrt(16) + math.ceil(0.2)") == .number(5))
    #expect(try py("sum(map(abs, [-1, 2]))") == .number(3))
}

// MARK: - Settings resolver against real Python

@Test(arguments: ["standard", "tree", "raft"])
func resolverMatchesPython(preset: String) throws {
    let fixtures = Bundle.module.url(forResource: "Fixtures", withExtension: nil)!
    let overridesJSON = try JSONSerialization.jsonObject(
        with: Data(contentsOf: fixtures.appendingPathComponent("overrides_\(preset).json"))) as! [String: Any]
    let expected = try JSONSerialization.jsonObject(
        with: Data(contentsOf: fixtures.appendingPathComponent("resolved_\(preset).json"))) as! [String: String]
    var overrides = [String: SettingOverride]()
    for (k, v) in overridesJSON {
        if let s = v as? String, s.hasPrefix("=") { overrides[k] = .formula(String(s.dropFirst())) }
        else { overrides[k] = .value(CuraDefinitions.pyValue(v)) }
    }
    let defs = try CuraDefinitions(folder: engineFolder.appendingPathComponent("definitions"))
    let resolved = try SettingsResolver(definitions: defs, overrides: overrides).resolveAll()
    #expect(resolved.count == expected.count)
    var mismatches = [String]()
    for (k, want) in expected where SettingsResolver.engineString(resolved[k] ?? .none) != want {
        mismatches.append("\(k): got \(SettingsResolver.engineString(resolved[k] ?? .none)), Python \(want)")
    }
    #expect(mismatches.isEmpty, "\(mismatches.prefix(10))")
}

@Test func profileMatchesFlashPrintDefaults() throws {
    let defs = try CuraDefinitions(folder: engineFolder.appendingPathComponent("definitions"))
    let r = try SettingsResolver(definitions: defs, overrides: VoxelProfile.overrides(PrintSettings())).resolveAll()
    // The values FlashPrint wrote into rod_cover.gx for the same choices.
    #expect(r["layer_height"] == .number(0.18))
    #expect(r["wall_line_count"] == .number(2))
    #expect(r["infill_sparse_density"] == .number(15))
    #expect(r["material_print_temperature"] == .number(210))
    #expect(r["material_print_temperature_layer_0"] == .number(215))
    #expect(r["material_bed_temperature"] == .number(50))
    #expect(r["speed_print"] == .number(60))
    #expect(r["speed_travel"] == .number(80))
    #expect(r["retraction_amount"] == .number(5))
    #expect(r["machine_center_is_zero"] == .bool(true))
}

// MARK: - .gx format

@Test func readsFlashPrintHeader() throws {
    let f = try GX.read(Data(contentsOf: rodCover))
    #expect(f.header.printSeconds == 8659)
    #expect(f.header.filamentMM == 5897)
    #expect(f.header.layerHeightMicrons == 180)
    #expect(f.header.infillPercent == 15)
    #expect(f.header.shells == 2)
    #expect(f.header.printSpeed == 60)
    #expect(f.header.bedTemp == 50)
    #expect(f.header.nozzleTemp == 210)
    #expect(f.preview.count == 14454)
}

@Test func rewritingFlashPrintFileGivesSameBytes() throws {
    let original = try Data(contentsOf: rodCover)
    let f = try GX.read(original)
    #expect(GX.write(header: f.header, preview: f.preview, gcode: f.gcode) == original)
}

@Test func previewBitmapHeaderMatchesFlashPrint() throws {
    let original = try GX.read(Data(contentsOf: rodCover)).preview
    let ours = GX.bmp(rgb: [UInt8](repeating: 0, count: 80 * 60 * 3))
    #expect(ours.count == original.count)
    #expect(ours.prefix(54) == original.prefix(54))
}

// MARK: - Safety check

@Test func flashPrintFilePassesSafetyCheck() throws {
    let r = try GCodeCheck.check(gx: Data(contentsOf: rodCover))
    #expect(r.ok, "\(r.issues.prefix(3))")
    #expect(r.maxNozzleTemp == 215)
}

@Test func safetyCheckRefusesDangerousLines() {
    func issues(_ g: String) -> Int { GCodeCheck.check("G90\n" + g).issues.count }
    #expect(issues("G1 X10 Y10 Z1") == 0)
    #expect(issues("M104 S250") == 1)              // too hot
    #expect(issues("M140 S110") == 1)              // bed too hot
    #expect(issues("G1 X80 Y0") == 1)              // off the bed
    #expect(issues("G1 Y-76") == 1)
    #expect(issues("G1 Z151") == 1)                // above the build height
    #expect(issues("M303 E0 S200") == 1)           // not an allowed command
    #expect(issues("G1 X70\nG91\nG1 X10") == 1)    // relative move that leaves the bed
    #expect(issues("M104") == 1)                   // no temperature given
}

@Test func headerTemperaturesAreChecked() throws {
    var f = try GX.read(Data(contentsOf: rodCover))
    f.header.nozzleTemp = 260
    let bad = GX.write(header: f.header, preview: f.preview, gcode: f.gcode)
    #expect(try !GCodeCheck.check(gx: bad).ok)
}

// MARK: - FlashPrint-style post-processing

@Test func postProcessingFormatsLikeFlashPrint() {
    let engine = """
    ;Generated with Cura_SteamEngine 5.14.1
    M82 ;absolute extrusion mode
    G92 E0
    G0 F4800 X-.3 Y.25 Z0.27
    G1 F1800 X1 Y2 E999.5
    G1 X2 Y2 E1000.5
    G1 F1500 E995.5
    G1 X3 Y3 E1001
    """
    let lines = FlashPrintStyle.body(fromEngine: engine).lines
    #expect(!lines.contains { $0.hasPrefix("M82") })
    #expect(lines.contains("G1 F4800 X-0.300 Y0.250 Z0.270"))
    #expect(lines.contains("G1 X2.000 Y2.000 E1000.50000"))
    // reset straight after passing 1000 mm, then retraction continues from the new zero
    let i = lines.firstIndex(of: "G1 X2.000 Y2.000 E1000.50000")!
    #expect(lines[i + 1] == "G92 E0")
    #expect(lines[i + 2] == "G1 F1500 E-5.00000")
    #expect(lines[i + 3] == "G1 X3.000 Y3.000 E0.50000")
}

// MARK: - End to end (needs vendor/curaengine)

@Test(.enabled(if: engineInstalled))
func slicesCubeIntoSafeVoxelFile() async throws {
    let s: Float = 20
    let p: [SIMD3<Float>] = [[0,0,0],[s,0,0],[s,s,0],[0,s,0],[0,0,s],[s,0,s],[s,s,s],[0,s,s]]
    let f = [[0,2,1],[0,3,2],[4,5,6],[4,6,7],[0,1,5],[0,5,4],[1,2,6],[1,6,5],[2,3,7],[2,7,6],[3,0,4],[3,4,7]]
    var placed = PlacedModel(mesh: Mesh(vertices: f.flatMap { $0.map { p[$0] } }))
    placed.moveFootprint(toX: 30, y: -20)

    let work = FileManager.default.temporaryDirectory.appendingPathComponent("jp-test-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: work) }
    let out = try await SlicePipeline(engineFolder: engineFolder).slice(placed, settings: PrintSettings(), workFolder: work)

    #expect(out.check.ok)
    #expect(try GCodeCheck.check(gx: out.gx).ok)
    #expect(out.layerCount >= 100 && out.layerCount <= 112)    // 20 mm at 0.18 mm, thicker first layer
    #expect(out.printSeconds > 300)
    let file = try GX.read(out.gx)
    #expect(file.header == out.header)
    #expect(file.preview.count == 14454)
    // The cube's walls should be printed where the cube was placed (skirt sits 4 mm outside).
    let g = out.gcode
    #expect(g.contains("M140 S50 T0") && g.contains("M104 S215 T0") && g.contains("M104 S210"))
    #expect(out.check.max.x < 30 + 10 + 7 && out.check.min.x > 30 - 10 - 7)
    #expect(out.check.max.z <= Float(Voxel.maxHeight))
}

@Test(.enabled(if: engineInstalled))
func refusesModelOutsideBed() async throws {
    var placed = PlacedModel(mesh: Mesh(vertices: [[0, 0, 0], [10, 0, 0], [0, 10, 5]]))
    placed.moveFootprint(toX: 74)
    await #expect(throws: SlicePipeline.Failure.self) {
        try await SlicePipeline(engineFolder: engineFolder)
            .slice(placed, settings: PrintSettings(), workFolder: FileManager.default.temporaryDirectory)
    }
}

@Test(.enabled(if: engineInstalled))
func refusesTooHotSettings() async throws {
    var s = PrintSettings()
    s.nozzleTemp = 260
    #expect(!s.problems.isEmpty)
    let placed = PlacedModel(mesh: Mesh(vertices: [[0, 0, 0], [10, 0, 0], [0, 10, 5]]))
    await #expect(throws: SlicePipeline.Failure.self) {
        try await SlicePipeline(engineFolder: engineFolder)
            .slice(placed, settings: s, workFolder: FileManager.default.temporaryDirectory)
    }
}

// MARK: - Layer preview

@Test func toolpathReadsCuraComments() {
    let g = """
    G28
    G1 Z50 F600
    ;LAYER_COUNT:2
    ;LAYER:0
    G1 F1500 E-5
    G1 X0 Y0 Z0.27
    ;TYPE:SKIRT
    G1 X10 Y0 E1
    ;TYPE:WALL-OUTER
    G1 X10 Y10 E2
    G1 X5 Y10
    ;LAYER:1
    G1 Z0.6
    G1 X5 Y10 Z0.45
    ;TYPE:FILL
    G1 X0 Y0 E3
    G92 E0
    G1 X1 Y1 E0.5
    ;End of Gcode
    G1 X70 Y70 Z60
    """
    let t = Toolpath.parse(gcode: Data(g.utf8))
    #expect(t.layers.count == 2)
    #expect(t.layers[0].z == 0.27 && abs(t.layers[0].height - 0.27) < 0.001)
    #expect(t.layers[0].segments.map(\.kind) == [.adhesion, .outerWall, .travel])
    #expect(abs(t.layers[1].z - 0.45) < 0.001 && abs(t.layers[1].height - 0.18) < 0.001)
    #expect(t.layers[1].segments.filter { $0.kind == .infill }.count == 2)   // E reset by G92 still counts
    #expect(t.layers.allSatisfy { $0.segments.allSatisfy { $0.to.x < 60 } })  // homing and end moves left out
}

@Test func toolpathReadsFlashPrintFile() throws {
    let t = try Toolpath.parse(gx: Data(contentsOf: projectRoot.appendingPathComponent("reference/rod_cover.gx")))
    #expect(t.layers.count == 343, "\(t.layers.count) layers, last z \(t.layers.last?.z ?? -1)")
    #expect(abs(t.layers.last!.z - 62.55) < 0.01)                      // then lifts to 62.65 to finish
    let kinds = Set(t.layers.flatMap { $0.segments.map(\.kind) })
    #expect(kinds.isSuperset(of: [.outerWall, .innerWall, .support, .adhesion, .skin, .infill]))
}

@Test(.enabled(if: engineInstalled))
func toolpathMatchesSlicedLayerCount() async throws {
    let placed = PlacedModel(mesh: try STL.read(url: projectRoot.appendingPathComponent("samples/torus.stl")))
    let work = FileManager.default.temporaryDirectory.appendingPathComponent("jp-test-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: work) }
    let out = try await SlicePipeline(engineFolder: engineFolder).slice(placed, settings: PrintSettings(), workFolder: work)
    let t = try Toolpath.parse(gx: out.gx)
    #expect(t.layers.count == out.layerCount)
    #expect(abs(t.layers.last!.z - 18) < 0.2)
}

@Test func toolpathBeadsHaveTheRightShape() {
    let layer = Toolpath.Layer(z: 0.45, height: 0.18, segments: [
        .init(from: [0, 0], to: [10, 0], kind: .outerWall),
        .init(from: [10, 0], to: [10, 0], kind: .outerWall),     // zero length: skipped
        .init(from: [10, 0], to: [20, 5], kind: .travel),
    ])
    let g = ToolpathMesh.build(layer)
    let wall = g[.outerWall]!
    #expect(wall.positions.count == 12 && wall.indices.count == 18)
    #expect(wall.positions.map(\.z).max() == 0.45)
    #expect(abs(wall.positions.map(\.z).min()! - 0.27) < 1e-5)
    let ys = wall.positions.map(\.y)
    #expect(abs(ys.max()! - 0.21) < 1e-5 && abs(ys.min()! + 0.21) < 1e-5)
    #expect(g[.travel]!.indices.count == 6)
    #expect(ToolpathMesh.build(layer, kinds: [.infill]).isEmpty)
}

@Test func supportPlanFollowsEachModel() {
    let m = PlacedModel(mesh: Mesh(vertices: [[0, 0, 0], [10, 0, 0], [0, 10, 5]]))
    var on = m; on.supportsOverride = true
    var off = m; off.supportsOverride = false
    var none = PrintSettings(); none.supports = .none
    var normal = PrintSettings(); normal.supports = .normal
    // One model asks for supports on a bed set to None: tree supports, for that model only.
    let (s1, w1) = SlicePipeline.supportPlan([m, on], none)
    #expect(s1.supports == .tree && w1 == [false, true])
    // The bed's type is kept when it has one.
    let (s2, w2) = SlicePipeline.supportPlan([m, off], normal)
    #expect(s2.supports == .normal && w2 == [true, false])
    // Nobody wants them: off for the print.
    let (s3, w3) = SlicePipeline.supportPlan([off, off], normal)
    #expect(s3.supports == .none && w3 == [false, false])
}

@Test(.enabled(if: engineInstalled))
func supportsOnlyUnderTheModelThatHasThem() async throws {
    let tee = try STL.read(url: projectRoot.appendingPathComponent("samples/tee_overhang.stl"))
    var left = PlacedModel(mesh: tee)
    left.moveFootprint(toX: -35, y: 0)
    left.supportsOverride = true
    var right = PlacedModel(mesh: tee)
    right.moveFootprint(toX: 35, y: 0)          // follows the bed: None
    var s = PrintSettings(); s.supports = .none
    let work = FileManager.default.temporaryDirectory.appendingPathComponent("jp-test-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: work) }
    let out = try await SlicePipeline(engineFolder: engineFolder).slice([left, right], settings: s, workFolder: work)
    #expect(out.check.ok)
    let t = try Toolpath.parse(gx: out.gx)
    let support = t.layers.flatMap { $0.segments.filter { $0.kind == .support } }
    #expect(!support.isEmpty)
    #expect(support.allSatisfy { $0.from.x < 0 && $0.to.x < 0 }, "support found under the right-hand model")
    // Both models are printed.
    let walls = t.layers.flatMap { $0.segments.filter { $0.kind == .outerWall } }
    #expect(walls.contains { $0.from.x < -20 } && walls.contains { $0.from.x > 20 })
}

@Test(.enabled(if: engineInstalled))
func infillOfItsOwnForOneModel() async throws {
    let cube = try STL.read(url: projectRoot.appendingPathComponent("samples/cube_20mm.stl"))
    var left = PlacedModel(mesh: cube)
    left.moveFootprint(toX: -35, y: 0)
    left.overrides.infillPercent = 0           // hollow
    var right = PlacedModel(mesh: cube)
    right.moveFootprint(toX: 35, y: 0)          // follows the bed: 40 %
    right.overrides.walls = 4
    var s = PrintSettings(); s.infillPercent = 40
    let work = FileManager.default.temporaryDirectory.appendingPathComponent("jp-test-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: work) }
    let out = try await SlicePipeline(engineFolder: engineFolder).slice([left, right], settings: s, workFolder: work)
    #expect(out.check.ok)
    let t = try Toolpath.parse(gx: out.gx)
    let infill = t.layers.flatMap { $0.segments.filter { $0.kind == .infill } }
    #expect(!infill.isEmpty)
    #expect(infill.allSatisfy { $0.from.x > 0 && $0.to.x > 0 }, "infill found in the hollow left-hand cube")
    let inner = t.layers[t.layers.count / 2].segments.filter { $0.kind == .innerWall }
    #expect(inner.contains { $0.from.x > 0 } && inner.contains { $0.from.x < 0 })
}
