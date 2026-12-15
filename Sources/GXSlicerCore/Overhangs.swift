import Foundation
import simd

/// Faces that point down too steeply to print without support.
///
/// Uses the same rule as the slicer (Cura's `support_angle`, 50° by default): a face needs
/// support when it's tilted more than that from vertical, facing down. Faces sitting on the
/// bed don't count.
public struct OverhangReport: Sendable, Equatable {
    /// Triangle numbers in the model's mesh (same order in the base and the placed mesh).
    public var triangles: [Int]
    /// Total area of those faces, mm².
    public var area: Float

    /// Big enough to be worth mentioning (a few small chamfers don't count).
    public static let significantArea: Float = 25
    public var isSignificant: Bool { area >= Self.significantArea }
}

public enum Overhangs {
    public static let defaultAngle: Float = 50

    public static func find(in placed: PlacedModel, angle: Float = defaultAngle) -> OverhangReport {
        let mesh = placed.transformedMesh()
        let limit = -sin(angle * .pi / 180)
        let bedZ = placed.bounds.min.z
        var triangles: [Int] = []
        var area: Float = 0
        let v = mesh.vertices
        for t in 0..<(v.count / 3) {
            let a = v[t * 3], b = v[t * 3 + 1], c = v[t * 3 + 2]
            let cr = simd_cross(b - a, c - a)
            let len = simd_length(cr)
            guard len > 1e-9 else { continue }
            let n = cr / len
            guard n.z < limit else { continue }
            // Resting on the bed (within the first layer): printed straight onto the plate.
            if max(a.z, b.z, c.z) < bedZ + 0.3 { continue }
            triangles.append(t)
            area += len / 2
        }
        return OverhangReport(triangles: triangles, area: area)
    }
}
