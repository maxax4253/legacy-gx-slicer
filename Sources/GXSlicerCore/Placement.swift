import Foundation
import simd

/// Where a model sits on the bed: scaled, then rotated about its own centre, then moved.
/// All in printer millimetres (X right, Y back, Z up, origin at the bed centre).
public struct ModelTransform: Equatable, Sendable {
    public var scale: SIMD3<Float> = [1, 1, 1]
    public var rotation = simd_quatf(angle: 0, axis: [0, 0, 1])
    public var translation: SIMD3<Float> = .zero

    public init() {}

    public var matrix: simd_float4x4 {
        var t = matrix_identity_float4x4
        t.columns.3 = SIMD4(translation, 1)
        let r = simd_float4x4(rotation)
        let s = simd_float4x4(diagonal: SIMD4(scale, 1))
        return t * r * s
    }

    /// Rotation and scale only, for normals and bounds before moving.
    var linear: simd_float3x3 {
        simd_float3x3(rotation) * simd_float3x3(diagonal: scale)
    }

    public static func == (a: ModelTransform, b: ModelTransform) -> Bool {
        a.scale == b.scale && a.translation == b.translation && a.rotation.vector == b.rotation.vector
    }
}

public enum Axis: Int, CaseIterable, Sendable {
    case x, y, z
    public var unit: SIMD3<Float> { [self == .x ? 1 : 0, self == .y ? 1 : 0, self == .z ? 1 : 0] }
    public var name: String { ["X", "Y", "Z"][rawValue] }
}

/// What's wrong with where a model is placed. Empty means it can be printed.
public enum PlacementProblem: Equatable, Sendable {
    case outsideX, outsideY, tooTall, belowBed, floating(mm: Float)

    public var message: String {
        switch self {
        case .outsideX: "Sticks out past the left or right edge of the bed"
        case .outsideY: "Sticks out past the front or back edge of the bed"
        case .tooTall: "Taller than the 150 mm the Voxel can print"
        case .belowBed: "Part of the model is below the bed"
        case .floating(let mm): String(format: "Floating %.1f mm above the bed", mm)
        }
    }

    /// Floating is a warning, the others stop slicing.
    public var blocksPrinting: Bool {
        if case .floating = self { return false }
        return true
    }
}

/// A model on the bed: its original mesh (centred on its own origin) plus a transform.
public struct PlacedModel: Sendable {
    public let base: Mesh
    /// Supports for this model only: nil follows the bed-wide setting.
    public var supportsOverride: Bool?
    /// Infill and walls for this model only.
    public var overrides = ModelOverrides()
    public private(set) var transform = ModelTransform()
    /// Bounds of the rotated and scaled mesh before translation. Moving is cheap; rotating
    /// or scaling re-measures every vertex once.
    private var unmovedBounds: Box

    /// Tolerance for "on the bed" and "inside the bed", in mm.
    public static let tolerance: Float = 0.01

    /// Takes a mesh in any position, centres it on its own origin, and places it
    /// in the middle of the bed sitting on the surface.
    public init(mesh: Mesh) {
        let c = mesh.bounds.centre
        base = Mesh(vertices: mesh.vertices.map { $0 - c })
        unmovedBounds = base.bounds
        dropToBed()
        centreOnBed()
    }

    public var bounds: Box {
        Box(min: unmovedBounds.min + transform.translation, max: unmovedBounds.max + transform.translation)
    }

    public var size: SIMD3<Float> { unmovedBounds.size }

    public var problems: [PlacementProblem] {
        let b = bounds, h = Voxel.halfBed + Self.tolerance
        var out = [PlacementProblem]()
        if b.min.x < -h || b.max.x > h { out.append(.outsideX) }
        if b.min.y < -h || b.max.y > h { out.append(.outsideY) }
        if b.max.z > Voxel.maxHeight + Self.tolerance { out.append(.tooTall) }
        if b.min.z < -Self.tolerance { out.append(.belowBed) }
        if b.min.z > Self.tolerance { out.append(.floating(mm: b.min.z)) }
        return out
    }

    public var canPrint: Bool { !problems.contains(where: \.blocksPrinting) }

    // MARK: Editing

    /// Replaces the whole transform, for undo and redo.
    public mutating func setTransform(_ t: ModelTransform) {
        let remeasure = t.rotation.vector != transform.rotation.vector || t.scale != transform.scale
        transform = t
        if remeasure { measure() }
    }

    /// How far past the bed edge the model's centre may go, so it can never be lost off-screen.
    public static let roamMargin: Float = 75

    public mutating func move(by d: SIMD3<Float>) {
        transform.translation += d
        // Keep the footprint centre near the bed and the bottom within a printable height range.
        let b = bounds, c = b.centre
        let limit = Voxel.halfBed + Self.roamMargin
        var fix = SIMD3<Float>.zero
        fix.x = min(max(c.x, -limit), limit) - c.x
        fix.y = min(max(c.y, -limit), limit) - c.y
        fix.z = min(max(b.min.z, -b.size.z), Voxel.maxHeight) - b.min.z
        transform.translation += fix
    }

    /// Moves so the footprint centre is at (x, y). Leaves height alone.
    public mutating func moveFootprint(toX x: Float? = nil, y: Float? = nil) {
        let c = bounds.centre
        move(by: [x.map { $0 - c.x } ?? 0, y.map { $0 - c.y } ?? 0, 0])
    }

    /// Lifts or lowers so the bottom is at z.
    public mutating func setBottom(z: Float) {
        move(by: [0, 0, z - bounds.min.z])
    }

    public mutating func dropToBed() { setBottom(z: 0) }

    public mutating func centreOnBed() { moveFootprint(toX: 0, y: 0) }

    /// Rotates about a printer axis through the model's centre, keeping its footprint
    /// centre where it was and its bottom on the bed.
    public mutating func rotate(about axis: Axis, degrees: Float) {
        applyRotation(simd_quatf(angle: degrees * .pi / 180, axis: axis.unit))
    }

    /// Adds a rotation (in printer space) on top of the current one, keeping the footprint centre
    /// where it was and the bottom on the bed.
    public mutating func applyRotation(_ q: simd_quatf) {
        let keep = bounds.centre
        transform.rotation = (q * transform.rotation).normalized
        snapRotation()
        measure()
        moveFootprint(toX: keep.x, y: keep.y)
        dropToBed()
    }

    public mutating func resetRotation() {
        let keep = bounds.centre
        transform.rotation = simd_quatf(angle: 0, axis: [0, 0, 1])
        measure()
        moveFootprint(toX: keep.x, y: keep.y)
        dropToBed()
    }

    /// Sets the scale factors (1 = 100 %), keeping the footprint centre and the bottom on the bed.
    public mutating func setScale(_ s: SIMD3<Float>) {
        let clamped = simd_clamp(s, SIMD3(repeating: 0.001), SIMD3(repeating: 1000))
        let keep = bounds.centre
        let bottom = bounds.min.z
        transform.scale = clamped
        measure()
        moveFootprint(toX: keep.x, y: keep.y)
        setBottom(z: max(bottom, 0))
    }

    /// The largest uniform scale (relative to the current one) that fits the bed, a little under the edge.
    public func fitScaleFactor(margin: Float = 1) -> Float {
        let room = SIMD3<Float>(Voxel.bedSize - 2 * margin, Voxel.bedSize - 2 * margin, Voxel.maxHeight - margin)
        let s = size
        return min(room.x / s.x, room.y / s.y, room.z / s.z)
    }

    /// The mesh as it will be printed.
    public func transformedMesh() -> Mesh {
        let m = transform.matrix
        return Mesh(vertices: base.vertices.map { v in
            let p = m * SIMD4(v, 1)
            return SIMD3(p.x, p.y, p.z)
        })
    }

    // MARK: Internals

    private mutating func measure() {
        let l = transform.linear
        guard var lo = base.vertices.first.map({ l * $0 }) else { return }
        var hi = lo
        for v in base.vertices {
            let p = l * v
            lo = simd_min(lo, p)
            hi = simd_max(hi, p)
        }
        unmovedBounds = Box(min: lo, max: hi)
    }

    /// Repeated 90° turns pile up tiny float errors; snap near-axis-aligned results back.
    private mutating func snapRotation() {
        var v = transform.rotation.vector
        for i in 0..<4 {
            for target: Float in [0, 0.5, -0.5, 1, -1, 0.70710677, -0.70710677] where abs(v[i] - target) < 1e-5 {
                v[i] = target
            }
        }
        transform.rotation = simd_quatf(vector: v).normalized
    }
}
