import Foundation
import simd

/// A triangle mesh in printer millimetres: X right, Y back, Z up.
/// Stored as a flat triangle list (three vertices per triangle, not shared).
public struct Mesh: Sendable, Equatable {
    public var vertices: [SIMD3<Float>]

    public init(vertices: [SIMD3<Float>]) {
        precondition(vertices.count % 3 == 0, "a triangle list needs 3 vertices per triangle")
        self.vertices = vertices
    }

    public var triangleCount: Int { vertices.count / 3 }

    public var bounds: Box {
        guard var lo = vertices.first else { return Box(min: .zero, max: .zero) }
        var hi = lo
        for v in vertices {
            lo = simd_min(lo, v)
            hi = simd_max(hi, v)
        }
        return Box(min: lo, max: hi)
    }

    /// One normal per triangle, worked out from the winding (STL normals are often wrong or zero).
    public func faceNormals() -> [SIMD3<Float>] {
        var out = [SIMD3<Float>]()
        out.reserveCapacity(triangleCount)
        for t in 0..<triangleCount {
            let a = vertices[3 * t], b = vertices[3 * t + 1], c = vertices[3 * t + 2]
            let n = simd_cross(b - a, c - a)
            let len = simd_length(n)
            out.append(len > 0 ? n / len : SIMD3(0, 0, 1))
        }
        return out
    }

    /// Returns the mesh moved so its footprint is centred on X0 Y0 and its lowest point is at Z0.
    public func centredOnBed() -> Mesh {
        let b = bounds
        let shift = SIMD3<Float>(-(b.min.x + b.max.x) / 2, -(b.min.y + b.max.y) / 2, -b.min.z)
        return Mesh(vertices: vertices.map { $0 + shift })
    }
}

public struct Box: Sendable, Equatable {
    public var min: SIMD3<Float>
    public var max: SIMD3<Float>
    public init(min: SIMD3<Float>, max: SIMD3<Float>) { self.min = min; self.max = max }
    public var size: SIMD3<Float> { max - min }
    public var centre: SIMD3<Float> { (min + max) / 2 }
}
