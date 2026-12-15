import Foundation
import simd

/// Triangles for drawing a layer's toolpath: each extrusion becomes a flat bead (top and two
/// sides) as wide as the nozzle line and as tall as the layer. Travel moves are thin flat lines.
/// Printer coordinates (Z up).
public struct ToolpathGeometry: Sendable {
    public var positions: [SIMD3<Float>] = []
    public var normals: [SIMD3<Float>] = []
    public var indices: [UInt32] = []
    public var isEmpty: Bool { indices.isEmpty }
}

public enum ToolpathMesh {
    public static let lineWidth: Float = 0.42
    static let travelWidth: Float = 0.08

    /// One geometry per kind present in the layer.
    public static func build(_ layer: Toolpath.Layer, kinds: Set<Toolpath.Kind> = Set(Toolpath.Kind.allCases))
        -> [Toolpath.Kind: ToolpathGeometry] {
        var out: [Toolpath.Kind: ToolpathGeometry] = [:]
        for s in layer.segments where kinds.contains(s.kind) {
            var g = out[s.kind] ?? ToolpathGeometry()
            if s.kind == .travel {
                addFlat(&g, s, z: layer.z + 0.02, width: travelWidth)
            } else {
                addBead(&g, s, top: layer.z, height: layer.height)
            }
            out[s.kind] = g
        }
        return out.filter { !$0.value.isEmpty }
    }

    private static func frame(_ s: Toolpath.Segment, width: Float, extend: Float)
        -> (a: SIMD2<Float>, b: SIMD2<Float>, side: SIMD2<Float>)? {
        let d = s.to - s.from
        let len = simd_length(d)
        guard len > 1e-4 else { return nil }
        let dir = d / len
        // Lengthen a little so consecutive beads meet without gaps at corners.
        return (s.from - dir * extend, s.to + dir * extend, SIMD2(-dir.y, dir.x) * (width / 2))
    }

    private static func quad(_ g: inout ToolpathGeometry, _ p: [SIMD3<Float>], normal: SIMD3<Float>) {
        let base = UInt32(g.positions.count)
        g.positions.append(contentsOf: p)
        g.normals.append(contentsOf: repeatElement(normal, count: 4))
        g.indices.append(contentsOf: [base, base + 1, base + 2, base, base + 2, base + 3])
    }

    static func addBead(_ g: inout ToolpathGeometry, _ s: Toolpath.Segment, top: Float, height: Float) {
        guard let f = frame(s, width: lineWidth, extend: lineWidth * 0.35) else { return }
        let bottom = top - height
        func p(_ v: SIMD2<Float>, _ z: Float) -> SIMD3<Float> { SIMD3(v.x, v.y, z) }
        let l0 = f.a + f.side, l1 = f.b + f.side      // left edge
        let r0 = f.a - f.side, r1 = f.b - f.side      // right edge
        let n = simd_normalize(f.side)
        quad(&g, [p(r0, top), p(r1, top), p(l1, top), p(l0, top)], normal: [0, 0, 1])
        quad(&g, [p(l0, top), p(l1, top), p(l1, bottom), p(l0, bottom)], normal: SIMD3(n.x, n.y, 0))
        quad(&g, [p(r1, top), p(r0, top), p(r0, bottom), p(r1, bottom)], normal: SIMD3(-n.x, -n.y, 0))
    }

    static func addFlat(_ g: inout ToolpathGeometry, _ s: Toolpath.Segment, z: Float, width: Float) {
        guard let f = frame(s, width: width, extend: 0) else { return }
        func p(_ v: SIMD2<Float>) -> SIMD3<Float> { SIMD3(v.x, v.y, z) }
        quad(&g, [p(f.a - f.side), p(f.b - f.side), p(f.b + f.side), p(f.a + f.side)], normal: [0, 0, 1])
    }
}
