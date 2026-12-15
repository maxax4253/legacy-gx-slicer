// Developer tool for checking Legacy GX Slicer's slicing pipeline from Terminal.
//   gxtool overrides OUT.json                 write the Voxel overrides (default settings) as JSON
//   gxtool resolve OVERRIDES.json OUT.json    resolve with the Swift resolver
//   gxtool engine-raw MODEL.stl OUT.gcode     slice with default settings, raw engine output
//   gxtool slice MODEL.stl OUT.gx [preset]     full pipeline to a .gx
//   gxtool inspect FILE.gx                    print a .gx header and run the safety check
import Foundation
import GXSlicerCore

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
let engineFolder = root.appendingPathComponent("vendor/curaengine")
let args = CommandLine.arguments.dropFirst()

func jsonValue(_ o: SettingOverride) -> Any {
    switch o {
    case .formula(let f): return "=" + f
    case .value(let v): return anyValue(v)
    }
}
func anyValue(_ v: PyValue) -> Any {
    switch v {
    case .number(let d): return d
    case .bool(let b): return b
    case .string(let s): return s
    case .list(let l): return l.map(anyValue)
    case .none: return NSNull()
    }
}
func parseOverrides(_ url: URL) throws -> [String: SettingOverride] {
    let j = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
    var o = [String: SettingOverride]()
    for (k, v) in j {
        if let s = v as? String, s.hasPrefix("=") { o[k] = .formula(String(s.dropFirst())) } else {
            o[k] = .value(CuraDefinitionsValue.from(v))
        }
    }
    return o
}
enum CuraDefinitionsValue {
    static func from(_ any: Any) -> PyValue {
        switch any {
        case let n as NSNumber: return CFGetTypeID(n) == CFBooleanGetTypeID() ? .bool(n.boolValue) : .number(n.doubleValue)
        case let s as String: return .string(s)
        case let l as [Any]: return .list(l.map(from))
        default: return .none
        }
    }
}

switch args.first {
case "overrides":
    var s = PrintSettings()
    if args.count > 2 {   // optional preset name for test variety
        switch args[args.startIndex + 2] {
        case "tree": s.supports = .tree; s.infillPercent = 30; s.infillPattern = .gyroid; s.quality = .fine
        case "raft": s.adhesion = .raft; s.material = .petg; s.quality = .draft; s.walls = 3; s.supports = .normal; s.supportsFromBedOnly = false
        default: break
        }
    }
    let o = VoxelProfile.overrides(s).mapValues(jsonValue)
    try JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .sortedKeys])
        .write(to: URL(fileURLWithPath: String(args[args.startIndex + 1])))
case "resolve":
    let defs = try CuraDefinitions(folder: engineFolder.appendingPathComponent("definitions"))
    let o = try parseOverrides(URL(fileURLWithPath: String(args[args.startIndex + 1])))
    let r = try SettingsResolver(definitions: defs, overrides: o).resolveAll()
    let out = r.mapValues { SettingsResolver.engineString($0) }
    try JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys])
        .write(to: URL(fileURLWithPath: String(args[args.startIndex + 2])))
    print("resolved \(out.count) settings")
case "engine-raw":
    let defs = try CuraDefinitions(folder: engineFolder.appendingPathComponent("definitions"))
    let resolved = try SettingsResolver(definitions: defs, overrides: VoxelProfile.overrides(PrintSettings())).resolveAll()
    let mesh = try STL.read(url: URL(fileURLWithPath: String(args[args.startIndex + 1])))
    let placed = PlacedModel(mesh: mesh)
    let work = FileManager.default.temporaryDirectory.appendingPathComponent("gxtool")
    try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    let stl = work.appendingPathComponent("model.stl")
    try STL.binary(placed.transformedMesh()).write(to: stl)
    let r = try await CuraEngineRunner(folder: engineFolder).slice(stl: stl, settings: resolved, workFolder: work)
    try r.gcode.write(toFile: String(args[args.startIndex + 2]), atomically: true, encoding: .utf8)
    print(r.log.split(separator: "\n").filter { $0.contains("Print time") || $0.contains("Filament") || $0.contains("error") }.joined(separator: "\n"))
case "slice":
    // gxtool slice MODEL.stl OUT.gx [standard|tree|raft]
    var s = PrintSettings()
    if args.count > 3 {
        switch args[args.startIndex + 3] {
        case "tree": s.supports = .tree; s.infillPercent = 30; s.infillPattern = .gyroid; s.quality = .fine
        case "raft": s.adhesion = .raft; s.material = .petg; s.quality = .draft; s.walls = 3; s.supports = .normal
        default: break
        }
    }
    let pipeline = try SlicePipeline(engineFolder: engineFolder)
    let placed = PlacedModel(mesh: try STL.read(url: URL(fileURLWithPath: String(args[args.startIndex + 1]))))
    let work = FileManager.default.temporaryDirectory.appendingPathComponent("gxtool")
    let t0 = Date()
    let out = try await pipeline.slice(placed, settings: s, workFolder: work)
    try out.gx.write(to: URL(fileURLWithPath: String(args[args.startIndex + 2])))
    print(String(format: "sliced in %.1f s: %d layers, %d:%02d h, %d mm (%.1f g), %d moves checked",
                 Date().timeIntervalSince(t0), out.layerCount, out.printSeconds / 3600, out.printSeconds % 3600 / 60,
                 out.filamentMM, out.grams, out.check.moveCount))
case "inspect":
    let data = try Data(contentsOf: URL(fileURLWithPath: String(args[args.startIndex + 1])))
    let f = try GX.read(data)
    print(f.header)
    let r = try GCodeCheck.check(gx: data)
    print("moves \(r.moveCount), X \(r.min.x)…\(r.max.x), Y \(r.min.y)…\(r.max.y), Z \(r.min.z)…\(r.max.z), nozzle max \(r.maxNozzleTemp), bed max \(r.maxBedTemp)")
    print(r.ok ? "safety check: OK" : "safety check: \(r.issues.count) issue(s)\n" + r.issues.prefix(10).map(\.description).joined(separator: "\n"))
case "mock":
    setvbuf(stdout, nil, _IOLBF, 0)   // print each line as it happens, even into a file
    // gxtool mock [port] [file.gx]: a simulated Voxel on 127.0.0.1 only, for trying the app.
    let port = args.count > 1 ? UInt16(args[args.startIndex + 1]) ?? 8899 : 8899
    let mock = MockVoxel()
    try mock.start(port: port)
    print("simulated Voxel listening on 127.0.0.1:\(mock.port)")
    if args.count > 2 {
        let url = URL(fileURLWithPath: String(args[args.startIndex + 2]))
        mock.startFromPrinterScreen(name: url.lastPathComponent, gx: try Data(contentsOf: url))
        print("started \(url.lastPathComponent) as if from the printer's screen")
    }
    var seen = 0
    while true {
        try await Task.sleep(for: .milliseconds(500))
        let log = mock.commands
        for c in log.dropFirst(seen) { print("<- \(c)") }
        seen = log.count
    }
default:
    print("usage: gxtool overrides|resolve|engine-raw|slice|inspect|mock …")
}
