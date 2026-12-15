import Foundation

/// Reads a whole G-code program and refuses anything outside the Voxel's limits.
/// Run on every file before it is saved as .gx or sent to the printer.
public enum GCodeCheck {
    public struct Issue: Equatable, CustomStringConvertible, Sendable {
        public let line: Int
        public let text: String
        public let problem: String
        public var description: String { "Line \(line): \(problem) — “\(text)”" }
    }

    public struct Report: Sendable {
        public var issues: [Issue] = []
        public var maxNozzleTemp = 0
        public var maxBedTemp = 0
        public var min = SIMD3<Float>(repeating: .infinity)
        public var max = SIMD3<Float>(repeating: -.infinity)
        public var moveCount = 0
        public var ok: Bool { issues.isEmpty }
    }

    /// Every command Legacy GX Slicer's own files use. Anything else is refused, so a stray
    /// command can never reach the printer unnoticed.
    public static let allowed: Set<String> = [
        "G0", "G1", "G4", "G28", "G90", "G91", "G92", "G161", "G162",
        "M6", "M7", "M18", "M84", "M104", "M105", "M106", "M107", "M108", "M117", "M118",
        "M132", "M140", "M651", "M652", "M900", "T0",
    ]

    /// Small allowance on the bed edge for rounding in the slicer's output.
    public static let edgeTolerance: Float = 0.5

    public static func check(_ text: String) -> Report {
        var r = Report()
        var absolute = true
        var pos = SIMD3<Float>(0, 0, 0)
        var known = [false, false, false]   // unknown until moved absolutely after homing
        let h = Voxel.halfBed + edgeTolerance

        var lineNo = 0
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            lineNo += 1
            let code = raw.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
            let words = code.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\r" })
            guard let cmd = words.first?.uppercased() else { continue }
            func issue(_ p: String) {
                if r.issues.count < 50 { r.issues.append(Issue(line: lineNo, text: String(raw), problem: p)) }
            }
            guard allowed.contains(cmd) else {
                issue("Command \(cmd) isn't on Legacy GX Slicer's list of allowed commands")
                continue
            }
            var p = [Character: Float]()
            for w in words.dropFirst() {
                guard let letter = w.first?.uppercased().first else { continue }
                p[letter] = Float(w.dropFirst())   // nil for flag-only words like "X" in G28 X Y
            }
            switch cmd {
            case "G90": absolute = true
            case "G91": absolute = false
            case "G28", "G161", "G162":
                // Homing: the firmware moves to its own switches; positions become known later.
                known = [false, false, false]
            case "G0", "G1":
                r.moveCount += 1
                for (i, axis) in ["X", "Y", "Z"].enumerated() {
                    guard let v = p[Character(axis)] else { continue }
                    if absolute {
                        pos[i] = v
                        known[i] = true
                    } else {
                        pos[i] += v
                        if !known[i] {
                            issue("Relative \(axis) move before the position is known")
                            continue
                        }
                    }
                    if known[i] {
                        r.min[i] = Swift.min(r.min[i], pos[i])
                        r.max[i] = Swift.max(r.max[i], pos[i])
                    }
                }
                if known[0], abs(pos.x) > h { issue(String(format: "X %.2f is off the bed (±75 mm)", pos.x)) }
                if known[1], abs(pos.y) > h { issue(String(format: "Y %.2f is off the bed (±75 mm)", pos.y)) }
                if known[2], pos.z < -0.001 || pos.z > Voxel.maxHeight + 0.001 {
                    issue(String(format: "Z %.2f is outside 0–150 mm", pos.z))
                }
                if let f = p["F"], f <= 0 || f > 12000 { issue("Speed F\(f) is out of range") }
            case "M104":
                guard let s = p["S"] else { issue("M104 without a temperature"); break }
                r.maxNozzleTemp = Swift.max(r.maxNozzleTemp, Int(s))
                if s > Float(Voxel.maxNozzleTemp) || s < 0 {
                    issue("Nozzle \(Int(s)) °C is above the \(Voxel.maxNozzleTemp) °C limit")
                }
            case "M140":
                guard let s = p["S"] else { issue("M140 without a temperature"); break }
                r.maxBedTemp = Swift.max(r.maxBedTemp, Int(s))
                if s > Float(Voxel.maxBedTemp) || s < 0 {
                    issue("Bed \(Int(s)) °C is above the \(Voxel.maxBedTemp) °C limit")
                }
            case "M106":
                if let s = p["S"], s < 0 || s > 255 { issue("Fan speed \(s) is out of range") }
            default:
                break
            }
        }
        return r
    }

    /// Checks a whole .gx file: header temperatures as well as the G-code.
    public static func check(gx data: Data) throws -> Report {
        let file = try GX.read(data)
        var r = check(String(decoding: file.gcode, as: UTF8.self))
        if Int(file.header.nozzleTemp) > Voxel.maxNozzleTemp {
            r.issues.insert(Issue(line: 0, text: "header", problem: "Header nozzle temperature \(file.header.nozzleTemp) °C is too hot"), at: 0)
        }
        if Int(file.header.bedTemp) > Voxel.maxBedTemp {
            r.issues.insert(Issue(line: 0, text: "header", problem: "Header bed temperature \(file.header.bedTemp) °C is too hot"), at: 0)
        }
        return r
    }
}
