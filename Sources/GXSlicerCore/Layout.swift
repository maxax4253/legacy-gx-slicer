import Foundation
import simd

// MARK: - Several models on the bed

/// Places footprints on the bed without overlaps.
public enum BedLayout {
    /// Space kept between models, in mm.
    public static let gap: Float = 6
    /// Space kept from the bed edge.
    public static let edge: Float = 2

    /// Footprint centres (x, y) for models of these footprint sizes, packed in rows and centred
    /// on the bed, or nil if they don't all fit.
    public static func arrange(_ sizes: [SIMD2<Float>]) -> [SIMD2<Float>]? {
        guard !sizes.isEmpty else { return [] }
        let room = Voxel.bedSize - 2 * edge
        guard sizes.allSatisfy({ $0.x <= room && $0.y <= room }) else { return nil }
        var best: (centres: [SIMD2<Float>], score: SIMD2<Float>)?
        // Try rows along X and along Y, and several row lengths; keep the squarest layout that fits.
        for alongX in [true, false] {
            let s = sizes.map { alongX ? $0 : SIMD2($0.y, $0.x) }
            let order = s.indices.sorted { s[$0].y != s[$1].y ? s[$0].y > s[$1].y : s[$0].x > s[$1].x }
            let widest = s.map(\.x).max() ?? 0
            for rowLimit in stride(from: widest, through: room, by: 4).map({ $0 }) + [room] {
                guard let (centres, width, depth) = rows(s, order: order, limit: rowLimit), depth <= room else { continue }
                let shift = SIMD2<Float>(-width / 2, -depth / 2)
                let placed = centres.map { c -> SIMD2<Float> in
                    let p = c + shift
                    return alongX ? SIMD2(p.x, -p.y) : SIMD2(-p.y, p.x)
                }
                let score = SIMD2(max(width, depth), width * depth)
                if best == nil || score.x < best!.score.x - 0.5 || (abs(score.x - best!.score.x) <= 0.5 && score.y < best!.score.y) {
                    best = (placed, score)
                }
            }
        }
        return best?.centres
    }

    /// Shelf packing: fills rows up to `limit` wide. Returns centres (from the top-left corner),
    /// and the block's width and depth.
    private static func rows(_ s: [SIMD2<Float>], order: [Int], limit: Float) -> ([SIMD2<Float>], Float, Float)? {
        var centres = [SIMD2<Float>](repeating: .zero, count: s.count)
        var x: Float = 0, y: Float = 0, rowDepth: Float = 0, width: Float = 0
        for i in order {
            let w = s[i].x, d = s[i].y
            if x > 0 && x + w > limit + 0.01 {
                y += rowDepth + gap
                x = 0
                rowDepth = 0
            }
            centres[i] = [x + w / 2, y + d / 2]
            x += w + gap
            rowDepth = max(rowDepth, d)
            width = max(width, x - gap)
        }
        return (centres, width, y + rowDepth)
    }

    /// A free spot for a new footprint next to existing ones, nearest the bed centre,
    /// or nil if there's no room.
    public static func freeSpot(for size: SIMD2<Float>, avoiding others: [Box]) -> SIMD2<Float>? {
        let half = size / 2
        let limit = Voxel.halfBed - edge
        guard half.x <= limit, half.y <= limit else { return nil }
        func fits(_ c: SIMD2<Float>) -> Bool {
            guard c.x - half.x >= -limit, c.x + half.x <= limit, c.y - half.y >= -limit, c.y + half.y <= limit else { return false }
            for b in others {
                if c.x - half.x < b.max.x + gap, c.x + half.x > b.min.x - gap,
                   c.y - half.y < b.max.y + gap, c.y + half.y > b.min.y - gap { return false }
            }
            return true
        }
        // Rings of candidate points around the centre, 2 mm apart.
        let step: Float = 2
        let rings = Int(Voxel.bedSize / step)
        if fits(.zero) { return .zero }
        for r in 1...rings {
            var bestRing: SIMD2<Float>?
            for i in -r...r {
                for j in -r...r where abs(i) == r || abs(j) == r {
                    let c = SIMD2(Float(i) * step, Float(j) * step)
                    if fits(c), bestRing == nil || simd_length(c) < simd_length(bestRing!) { bestRing = c }
                }
            }
            if let b = bestRing { return b }
        }
        return nil
    }

    /// Pairs of models whose footprints overlap (they'd print fused together).
    public static func overlaps(_ boxes: [Box]) -> [(Int, Int)] {
        var out = [(Int, Int)]()
        for i in boxes.indices {
            for j in boxes.indices where j > i {
                let a = boxes[i], b = boxes[j]
                if a.min.x < b.max.x, a.max.x > b.min.x, a.min.y < b.max.y, a.max.y > b.min.y,
                   a.min.z < b.max.z, a.max.z > b.min.z { out.append((i, j)) }
            }
        }
        return out
    }
}

// MARK: - Picking and laying flat

extension PlacedModel {
    /// Where a ray first meets the model as placed: distance along the ray and the triangle index.
    public func hit(_ ray: Ray) -> (t: Float, triangle: Int)? {
        guard bounds.hit(ray) != nil else { return nil }
        let m = transform.matrix
        var best: (Float, Int)?
        let v = base.vertices
        for tri in 0..<base.triangleCount {
            let a4 = m * SIMD4(v[3 * tri], 1), b4 = m * SIMD4(v[3 * tri + 1], 1), c4 = m * SIMD4(v[3 * tri + 2], 1)
            let a = SIMD3(a4.x, a4.y, a4.z), b = SIMD3(b4.x, b4.y, b4.z), c = SIMD3(c4.x, c4.y, c4.z)
            // Möller–Trumbore.
            let e1 = b - a, e2 = c - a
            let p = simd_cross(ray.direction, e2)
            let det = simd_dot(e1, p)
            if abs(det) < 1e-9 { continue }
            let inv = 1 / det
            let s = ray.origin - a
            let u = simd_dot(s, p) * inv
            if u < 0 || u > 1 { continue }
            let q = simd_cross(s, e1)
            let w = simd_dot(ray.direction, q) * inv
            if w < 0 || u + w > 1 { continue }
            let t = simd_dot(e2, q) * inv
            if t > 1e-4, best == nil || t < best!.0 { best = (t, tri) }
        }
        return best.map { (t: $0.0, triangle: $0.1) }
    }

    /// A triangle's outward normal as placed on the bed.
    public func worldNormal(ofTriangle tri: Int) -> SIMD3<Float> {
        let m = transform.matrix
        let p = (0..<3).map { k -> SIMD3<Float> in
            let q = m * SIMD4(base.vertices[3 * tri + k], 1)
            return SIMD3(q.x, q.y, q.z)
        }
        let n = simd_cross(p[1] - p[0], p[2] - p[0])
        let len = simd_length(n)
        return len > 0 ? n / len : [0, 0, -1]
    }

    /// Turns the model so a face with this outward normal (as placed now) rests on the bed.
    /// Keeps the footprint centre where it was.
    public mutating func layFlat(normal n: SIMD3<Float>) {
        let down = SIMD3<Float>(0, 0, -1)
        let from = simd_normalize(n)
        let q: simd_quatf
        if simd_dot(from, down) < -0.9999 {
            q = simd_quatf(angle: .pi, axis: [1, 0, 0])            // facing straight up: flip over
        } else {
            q = simd_quatf(from: from, to: down)
        }
        applyRotation(q)
    }

    /// The face direction with the most flat area that could rest on the bed: the
    /// outward normal of the largest flat region on the model's outside. Nil for a mesh with no flat faces.
    public func bestFlatNormal() -> SIMD3<Float>? {
        let mesh = transformedMesh()
        let normals = mesh.faceNormals()
        // Group faces by direction (about 2° buckets) and add up area.
        struct Key: Hashable { var x, y, z: Int32 }
        var groups = [Key: (area: Float, normal: SIMD3<Float>)]()
        var areas = [Float](repeating: 0, count: mesh.triangleCount)
        for t in 0..<mesh.triangleCount {
            let a = mesh.vertices[3 * t], b = mesh.vertices[3 * t + 1], c = mesh.vertices[3 * t + 2]
            let area = simd_length(simd_cross(b - a, c - a)) / 2
            areas[t] = area
            let n = normals[t]
            let k = Key(x: Int32((n.x * 30).rounded()), y: Int32((n.y * 30).rounded()), z: Int32((n.z * 30).rounded()))
            let g = groups[k] ?? (0, .zero)
            groups[k] = (g.area + area, g.normal + n * area)
        }
        // Check the biggest groups: only faces lying in the model's outer plane in that direction count.
        var best: (area: Float, normal: SIMD3<Float>)?
        for g in groups.values.sorted(by: { $0.area > $1.area }).prefix(40) where g.area > 0 {
            let d = simd_normalize(g.normal)
            var far = -Float.greatestFiniteMagnitude
            for v in mesh.vertices { far = max(far, simd_dot(v, d)) }
            var contact: Float = 0
            for t in 0..<mesh.triangleCount where simd_dot(normals[t], d) > 0.999 {
                let centroid = (mesh.vertices[3 * t] + mesh.vertices[3 * t + 1] + mesh.vertices[3 * t + 2]) / 3
                if far - simd_dot(centroid, d) < 0.05 { contact += areas[t] }
            }
            if contact > (best?.area ?? 0) { best = (contact, d) }
        }
        guard let best, best.area > 1 else { return nil }
        return best.normal
    }
}
