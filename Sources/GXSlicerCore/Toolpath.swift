import Foundation

/// The moves in a G-code file, grouped by layer and line type, for the layer preview.
///
/// Understands both CuraEngine's comments (`;LAYER:3`, `;TYPE:WALL-OUTER`) and FlashPrint's
/// (`;layer:0.18`, `;structure:shell-outer`). Without either, a new layer starts when Z goes up.
public struct Toolpath: Sendable {
    public enum Kind: Int, CaseIterable, Sendable {
        case outerWall, innerWall, skin, infill, support, supportInterface, adhesion, travel

        public var title: String {
            switch self {
            case .outerWall: "Outer wall"
            case .innerWall: "Inner walls"
            case .skin: "Top and bottom"
            case .infill: "Infill"
            case .support: "Supports"
            case .supportInterface: "Support surface"
            case .adhesion: "Skirt, brim, raft"
            case .travel: "Travel moves"
            }
        }

        /// Cura `;TYPE:` and FlashPrint `;structure:` names.
        static func from(comment name: Substring) -> Kind {
            switch name.lowercased() {
            case "wall-outer", "shell-outer": .outerWall
            case "wall-inner", "shell-inner": .innerWall
            case "skin", "infill-solid", "infill-bridge", "top-surface", "bottom-surface": .skin
            case "fill", "infill-sparse", "infill": .infill
            case "support", "tree-support", "support-infill": .support
            case "support-interface", "support-roof", "support-floor", "support-interface-top": .supportInterface
            case "skirt", "brim", "raft", "pre-extrude", "prime-tower": .adhesion
            default: .infill
            }
        }
    }

    public struct Segment: Sendable, Equatable {
        public var from: SIMD2<Float>
        public var to: SIMD2<Float>
        public var kind: Kind
    }

    public struct Layer: Sendable {
        /// Height of the top of this layer.
        public var z: Float
        /// This layer's thickness.
        public var height: Float
        public var segments: [Segment]
    }

    public var layers: [Layer]
    public var segmentCount: Int { layers.reduce(0) { $0 + $1.segments.count } }

    /// Reads a .gx file's G-code, or plain G-code.
    public static func parse(gx: Data, includeTravel: Bool = true) throws -> Toolpath {
        parse(gcode: try GX.read(gx).gcode, includeTravel: includeTravel)
    }

    public static func parse(gcode: Data, includeTravel: Bool = true) -> Toolpath {
        var layers: [Layer] = []
        var current: [Segment] = []
        var layerZ: Float?               // Z of the layer's first extrusion
        var started = false            // ignore the start block's homing moves
        var sawLayerComments = false
        var kind = Kind.infill
        var pos = SIMD3<Float>(0, 0, 0)
        var e: Float = 0
        var relative = false

        func finishLayer() {
            defer { current = []; layerZ = nil }
            guard let z = layerZ, current.contains(where: { $0.kind != .travel }) else { return }
            let h = z - (layers.last?.z ?? 0)
            layers.append(Layer(z: z, height: max(0.05, min(h, 0.6)), segments: current))
        }

        gcode.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let bytes = raw.bindMemory(to: UInt8.self)
            let n = bytes.count
            var i = 0
            while i < n {
                // one line: [start, end)
                let start = i
                while i < n && bytes[i] != 0x0A { i += 1 }
                let end = i
                i += 1
                var s = start
                while s < end && (bytes[s] == 0x20 || bytes[s] == 0x09) { s += 1 }
                guard s < end else { continue }

                if bytes[s] == UInt8(ascii: ";") {
                    let line = String(decoding: UnsafeBufferPointer(rebasing: bytes[(s + 1)..<end]), as: UTF8.self)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if line.hasPrefix("LAYER:") || line.hasPrefix("layer:") {
                        if line.hasPrefix("LAYER_COUNT") { continue }
                        // Anything printed before the first marker (FlashPrint's priming line)
                        // belongs to the first layer.
                        if started && sawLayerComments { finishLayer() }
                        sawLayerComments = true
                        started = true
                    } else if line.hasPrefix("TYPE:") || line.hasPrefix("structure:") {
                        kind = Kind.from(comment: line.split(separator: ":", maxSplits: 1).last ?? "")
                    } else if line == "End of Gcode" || line.hasPrefix("end gcode") {
                        finishLayer()
                        started = false
                    }
                    continue
                }

                // G0 / G1 / G90 / G91 / G92
                guard bytes[s] == UInt8(ascii: "G") || bytes[s] == UInt8(ascii: "g") else { continue }
                var j = s + 1
                var code = 0
                while j < end, bytes[j] >= 48, bytes[j] <= 57 { code = code * 10 + Int(bytes[j] - 48); j += 1 }
                var x: Float?, y: Float?, z: Float?, ev: Float?
                // parse "X1.23 Y-4 E0.5" until a comment
                while j < end {
                    let c = bytes[j] & 0xDF   // upper case
                    if bytes[j] == UInt8(ascii: ";") { break }
                    if c == UInt8(ascii: "X") || c == UInt8(ascii: "Y") || c == UInt8(ascii: "Z") || c == UInt8(ascii: "E") {
                        var k = j + 1
                        let v = Toolpath.number(bytes, &k, end)
                        switch c {
                        case UInt8(ascii: "X"): x = v
                        case UInt8(ascii: "Y"): y = v
                        case UInt8(ascii: "Z"): z = v
                        default: ev = v
                        }
                        j = k
                    } else {
                        j += 1
                    }
                }
                switch code {
                case 90: relative = false
                case 91: relative = true
                case 92: if let ev { e = ev }
                case 0, 1:
                    var next = pos
                    if relative {
                        next.x += x ?? 0; next.y += y ?? 0; next.z += z ?? 0
                    } else {
                        if let x { next.x = x }
                        if let y { next.y = y }
                        if let z { next.z = z }
                    }
                    var extruding = false
                    if let ev {
                        let newE = relative ? e + ev : ev
                        extruding = newE > e + 1e-5
                        e = newE
                    }
                    if extruding {
                        // Without layer comments, printing higher up starts a new layer.
                        if !sawLayerComments, let lz = layerZ, next.z > lz + 0.01 { finishLayer() }
                        if !sawLayerComments { started = true }
                        if started && layerZ == nil { layerZ = next.z }
                    }
                    let moved = next.x != pos.x || next.y != pos.y
                    if started && moved && next.z <= Float(Voxel.maxHeight) {
                        if extruding {
                            current.append(Segment(from: [pos.x, pos.y], to: [next.x, next.y], kind: kind))
                        } else if includeTravel {
                            current.append(Segment(from: [pos.x, pos.y], to: [next.x, next.y], kind: .travel))
                        }
                    }
                    pos = next
                default: break
                }
            }
        }
        finishLayer()
        return Toolpath(layers: layers)
    }

    private static func number(_ b: UnsafeBufferPointer<UInt8>, _ k: inout Int, _ end: Int) -> Float {
        var sign: Float = 1
        if k < end, b[k] == UInt8(ascii: "-") { sign = -1; k += 1 } else if k < end, b[k] == UInt8(ascii: "+") { k += 1 }
        var v: Float = 0
        while k < end, b[k] >= 48, b[k] <= 57 { v = v * 10 + Float(b[k] - 48); k += 1 }
        if k < end, b[k] == UInt8(ascii: ".") {
            k += 1
            var scale: Float = 0.1
            while k < end, b[k] >= 48, b[k] <= 57 { v += Float(b[k] - 48) * scale; scale *= 0.1; k += 1 }
        }
        return sign * v
    }
}
