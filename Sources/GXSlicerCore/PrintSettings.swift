import Foundation

/// The choices a user makes before slicing. Everything else comes from the Voxel profile.
public struct PrintSettings: Codable, Equatable, Sendable {
    public enum Quality: String, Codable, CaseIterable, Sendable {
        case fine, standard, fast, draft
        public var title: String { rawValue.capitalized }
        public var layerHeight: Double {
            switch self {
            case .fine: 0.12
            case .standard: 0.18      // FlashPrint's default for the Voxel (rod_cover.gx)
            case .fast: 0.25
            case .draft: 0.30
            }
        }
        /// A thicker first layer sticks better (values from Cura's Adventurer 3 profiles).
        public var firstLayerHeight: Double {
            switch self {
            case .fine: 0.23
            case .standard: 0.27
            case .fast, .draft: 0.30
            }
        }
    }

    public enum Material: String, Codable, CaseIterable, Sendable {
        case pla, petg
        public var title: String { rawValue.uppercased() }
        public var nozzleTemp: Int { self == .pla ? 210 : 235 }
        public var bedTemp: Int { self == .pla ? 50 : 70 }
        public var fanPercent: Int { self == .pla ? 100 : 40 }
        public var printSpeed: Int { self == .pla ? 60 : 50 }
        public var density: Double { self == .pla ? 1.24 : 1.27 }   // g/cm³
    }

    public enum InfillPattern: String, Codable, CaseIterable, Sendable {
        case grid, gyroid, cubic, triangles, lines
        public var title: String { rawValue.capitalized }
    }

    public enum Supports: String, Codable, CaseIterable, Sendable {
        case none, tree, normal
        public var title: String {
            switch self {
            case .none: "None"
            case .tree: "Tree"
            case .normal: "Normal"
            }
        }
    }

    public enum Adhesion: String, Codable, CaseIterable, Sendable {
        case skirt, brim, raft
        public var title: String { rawValue.capitalized }
    }

    public var quality: Quality = .standard
    public var material: Material = .pla
    public var infillPercent: Int = 15
    public var infillPattern: InfillPattern = .grid
    public var walls: Int = 2
    public var supports: Supports = .none
    /// Only from the bed (true) or also resting on the model (false).
    public var supportsFromBedOnly = true
    public var adhesion: Adhesion = .skirt
    /// Overrides for the material's temperatures. nil = material default.
    public var nozzleTemp: Int?
    public var bedTemp: Int?
    /// Override for the print speed in mm/s. nil = the material's or profile's speed.
    public var speed: Int?
    /// The speeds the Speed slider offers. The Voxel's own profile tops out around 100 mm/s.
    public static let speedChoices = 20...120
    /// A saved filament profile in use (a copy of it). nil = the plain material defaults.
    public var profile: MaterialProfile?

    public init() {}

    public var effectiveNozzleTemp: Int { nozzleTemp ?? profile?.nozzleTemp ?? material.nozzleTemp }
    public var effectiveBedTemp: Int { bedTemp ?? profile?.bedTemp ?? material.bedTemp }
    public var fanPercent: Int { profile?.fanPercent ?? material.fanPercent }
    public var printSpeed: Int { speed ?? profile?.printSpeed ?? material.printSpeed }
    /// The speed the material or profile would use on its own.
    public var defaultPrintSpeed: Int { profile?.printSpeed ?? material.printSpeed }
    public var density: Double { profile?.density ?? material.density }
    /// The filament's name for the summary: the profile's, or PLA / PETG.
    public var materialName: String { profile?.name ?? material.title }

    /// Uses a saved profile: its base material, its values, and no temperature overrides.
    public mutating func use(_ p: MaterialProfile?) {
        profile = p
        if let p { material = p.base }
        nozzleTemp = nil
        bedTemp = nil
        speed = nil
    }

    /// These settings with one model's own choices applied.
    public func applying(_ o: ModelOverrides) -> PrintSettings {
        var s = self
        if let v = o.infillPercent { s.infillPercent = v }
        if let v = o.infillPattern { s.infillPattern = v }
        if let v = o.walls { s.walls = v }
        return s
    }
    /// First layer runs 5 °C hotter, as FlashPrint does (215 then 210 for PLA).
    public var firstLayerNozzleTemp: Int { min(effectiveNozzleTemp + 5, Voxel.maxNozzleTemp) }

    /// Problems that stop slicing. Empty means the settings are within the Voxel's limits.
    public var problems: [String] {
        var p = [String]()
        if !(150...Voxel.maxNozzleTemp).contains(effectiveNozzleTemp) {
            p.append("Nozzle temperature must be between 150 and \(Voxel.maxNozzleTemp) °C.")
        }
        if !(0...Voxel.maxBedTemp).contains(effectiveBedTemp) {
            p.append("Bed temperature must be between 0 and \(Voxel.maxBedTemp) °C.")
        }
        if !(0...100).contains(infillPercent) { p.append("Infill must be between 0 and 100 %.") }
        if !(1...10).contains(walls) { p.append("Walls must be between 1 and 10.") }
        if let speed, !MaterialProfile.speedRange.contains(speed) {
            p.append("Speed must be between \(MaterialProfile.speedRange.lowerBound) and \(MaterialProfile.speedRange.upperBound) mm/s.")
        }
        if let profile { p += profile.problems }
        return p
    }
}

/// A filament profile the user saved: a brand or colour with its own temperatures and speed.
public struct MaterialProfile: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id = UUID()
    public var name: String
    /// PLA or PETG: what the profile starts from.
    public var base: PrintSettings.Material
    public var nozzleTemp: Int
    public var bedTemp: Int
    public var fanPercent: Int
    public var printSpeed: Int
    /// g/cm³, for the weight estimate.
    public var density: Double

    public init(name: String, base: PrintSettings.Material) {
        self.name = name
        self.base = base
        nozzleTemp = base.nozzleTemp
        bedTemp = base.bedTemp
        fanPercent = base.fanPercent
        printSpeed = base.printSpeed
        density = base.density
    }

    public static let speedRange = 10...150
    public static let densityRange = 0.8...2.0

    /// Problems that stop slicing. The temperature limits are the Voxel's.
    public var problems: [String] {
        var p = [String]()
        let n = name.isEmpty ? "The profile" : "“\(name)”"
        if !(150...Voxel.maxNozzleTemp).contains(nozzleTemp) {
            p.append("\(n): nozzle temperature must be between 150 and \(Voxel.maxNozzleTemp) °C.")
        }
        if !(0...Voxel.maxBedTemp).contains(bedTemp) {
            p.append("\(n): bed temperature must be between 0 and \(Voxel.maxBedTemp) °C.")
        }
        if !(0...100).contains(fanPercent) { p.append("\(n): fan must be between 0 and 100 %.") }
        if !Self.speedRange.contains(printSpeed) {
            p.append("\(n): speed must be between \(Self.speedRange.lowerBound) and \(Self.speedRange.upperBound) mm/s.")
        }
        if !Self.densityRange.contains(density) { p.append("\(n): density must be between 0.8 and 2.0 g/cm³.") }
        return p
    }
}

/// Settings one model has of its own. nil = the bed-wide setting.
public struct ModelOverrides: Codable, Equatable, Hashable, Sendable {
    public var infillPercent: Int?
    public var infillPattern: PrintSettings.InfillPattern?
    public var walls: Int?

    public init(infillPercent: Int? = nil, infillPattern: PrintSettings.InfillPattern? = nil, walls: Int? = nil) {
        self.infillPercent = infillPercent
        self.infillPattern = infillPattern
        self.walls = walls
    }

    public var isEmpty: Bool { infillPercent == nil && infillPattern == nil && walls == nil }
    /// How many settings this model has of its own.
    public var count: Int { [infillPercent != nil, infillPattern != nil, walls != nil].filter { $0 }.count }
}

/// The Monoprice Voxel as CuraEngine needs to know it, plus the user's choices.
public enum VoxelProfile {
    /// Fixed machine facts. Values come from rod_cover.gx (FlashPrint) where it shows them,
    /// otherwise from Cura's own Flashforge Adventurer 3 definition, which the Voxel is based on.
    public static let machine: [String: SettingOverride] = [
        "machine_name": "Monoprice Voxel",
        "machine_width": 150, "machine_depth": 150, "machine_height": 150,
        "machine_center_is_zero": true,
        "machine_heated_bed": true,
        "machine_gcode_flavor": "RepRap (Marlin/Sprinter)",
        "machine_nozzle_size": 0.4,
        "material_diameter": 1.75,
        "gantry_height": 150,
        "machine_head_with_fans_polygon": .value(.list([
            .list([.number(-20), .number(10)]), .list([.number(-20), .number(-10)]),
            .list([.number(10), .number(10)]), .list([.number(10), .number(-10)])])),
        // Legacy GX Slicer writes the start and end G-code itself (GXWriter), FlashPrint style,
        // so the engine must not add its own heat-and-wait commands.
        "machine_start_gcode": "", "machine_end_gcode": "",
        "material_print_temp_prepend": false, "material_bed_temp_prepend": false,
        "material_print_temp_wait": false, "material_bed_temp_wait": false,
        // Retraction: 5 mm at 25 mm/s, as in rod_cover.gx (G1 E-5 at F1500).
        "retraction_amount": 5, "retraction_speed": 25,
        "speed_travel": 80,
        "speed_layer_0": 15,
        "top_layers": 4, "bottom_layers": 3,
        "skirt_line_count": 2, "skirt_gap": 4,
        "relative_extrusion": false,
    ]

    public static func overrides(_ s: PrintSettings) -> [String: SettingOverride] {
        var o = machine
        let n = { (d: Double) in SettingOverride.value(.number(d)) }
        o["layer_height"] = n(s.quality.layerHeight)
        o["layer_height_0"] = n(s.quality.firstLayerHeight)
        o["material_print_temperature"] = n(Double(s.effectiveNozzleTemp))
        o["material_print_temperature_layer_0"] = n(Double(s.firstLayerNozzleTemp))
        o["material_initial_print_temperature"] = n(Double(s.effectiveNozzleTemp))
        o["material_final_print_temperature"] = n(Double(s.effectiveNozzleTemp))
        o["material_bed_temperature"] = n(Double(s.effectiveBedTemp))
        o["material_bed_temperature_layer_0"] = n(Double(s.effectiveBedTemp))
        o["cool_fan_enabled"] = .value(.bool(s.fanPercent > 0))
        o["cool_fan_speed"] = n(Double(s.fanPercent))
        o["speed_print"] = n(Double(s.printSpeed))
        o["infill_sparse_density"] = n(Double(s.infillPercent))
        o["infill_pattern"] = .value(.string(s.infillPattern.rawValue))
        o["wall_line_count"] = n(Double(s.walls))
        o["support_enable"] = .value(.bool(s.supports != .none))
        o["support_structure"] = .value(.string(s.supports == .tree ? "tree" : "normal"))
        o["support_type"] = .value(.string(s.supportsFromBedOnly ? "buildplate" : "everywhere"))
        o["adhesion_type"] = .value(.string(s.adhesion.rawValue))
        o["material_density"] = n(s.density)
        return o
    }
}
