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

    public init() {}

    public var effectiveNozzleTemp: Int { nozzleTemp ?? material.nozzleTemp }
    public var effectiveBedTemp: Int { bedTemp ?? material.bedTemp }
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
        return p
    }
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
        o["cool_fan_enabled"] = .value(.bool(s.material.fanPercent > 0))
        o["cool_fan_speed"] = n(Double(s.material.fanPercent))
        o["speed_print"] = n(Double(s.material.printSpeed))
        o["infill_sparse_density"] = n(Double(s.infillPercent))
        o["infill_pattern"] = .value(.string(s.infillPattern.rawValue))
        o["wall_line_count"] = n(Double(s.walls))
        o["support_enable"] = .value(.bool(s.supports != .none))
        o["support_structure"] = .value(.string(s.supports == .tree ? "tree" : "normal"))
        o["support_type"] = .value(.string(s.supportsFromBedOnly ? "buildplate" : "everywhere"))
        o["adhesion_type"] = .value(.string(s.adhesion.rawValue))
        o["material_density"] = n(s.material.density)
        return o
    }
}
