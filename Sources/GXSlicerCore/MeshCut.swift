import Foundation
import simd

/// Cuts a mesh in two with a flat, level cut and closes both cut faces, so each part is solid.
public enum MeshCut {
    public struct Result: Sendable {
        /// The part under the cut (its cut face points up) and the part over it (cut face down).
        public var below: Mesh
        public var above: Mesh
    }

    /// Cuts at height `z` (printer millimetres). nil when the cut misses the mesh or leaves
    /// nothing on one side.
    public static func cut(_ mesh: Mesh, atZ z: Float) -> Result? {
        let b = mesh.bounds
        guard z > b.min.z, z < b.max.z else { return nil }
        // Points within this of the cut count as just above it, so no corner sits exactly on it.
        let eps: Float = 1e-4
        func side(_ v: SIMD3<Float>) -> Float {
            let d = v.z - z
            return abs(d) < eps ? eps : d
        }
        /// Where an edge crosses the cut. Worked out the same way from either triangle that
        /// shares the edge, so both give exactly the same point.
        func crossing(_ u: SIMD3<Float>, _ v: SIMD3<Float>) -> SIMD2<Float> {
            let (p, q) = (u.x, u.y, u.z) < (v.x, v.y, v.z) ? (u, v) : (v, u)
            let dp = side(p), dq = side(q)
            let t = dp / (dp - dq)
            let r = p + (q - p) * t
            return SIMD2(r.x, r.y)
        }

        var below = [SIMD3<Float>](), above = [SIMD3<Float>]()
        var segments = [(SIMD2<Float>, SIMD2<Float>)]()
        let v = mesh.vertices
        for t in 0..<mesh.triangleCount {
            let tri = [v[3 * t], v[3 * t + 1], v[3 * t + 2]]
            let d = tri.map(side)
            if d.allSatisfy({ $0 < 0 }) { below += tri; continue }
            if d.allSatisfy({ $0 > 0 }) { above += tri; continue }
            // Two corners on one side and one on the other. Rotate so the lone one is first,
            // keeping the winding.
            let lone = d[0] * d[1] > 0 ? 2 : (d[0] * d[2] > 0 ? 1 : 0)
            let a = tri[lone], p = tri[(lone + 1) % 3], q = tri[(lone + 2) % 3]
            let ap = crossing(a, p), aq = crossing(a, q)
            let ap3 = SIMD3(ap.x, ap.y, z), aq3 = SIMD3(aq.x, aq.y, z)
            let loneSide = [a, ap3, aq3]
            let pairSide = [ap3, p, q, ap3, q, aq3]
            if side(a) < 0 { below += loneSide; above += pairSide } else { above += loneSide; below += pairSide }
            segments.append((ap, aq))
        }
        guard !below.isEmpty, !above.isEmpty else { return nil }

        let cap = capTriangles(segments)
        // Counter-clockwise from above: facing up, which is outward for the lower part.
        for tri in cap {
            below += tri.map { SIMD3($0.x, $0.y, z) }
            above += [tri[0], tri[2], tri[1]].map { SIMD3($0.x, $0.y, z) }
        }
        return Result(below: Mesh(vertices: below), above: Mesh(vertices: above))
    }

    // MARK: Closing the cut face

    /// Joins the cut's edge pieces into closed outlines, then fills them (holes kept open),
    /// as triangles listed counter-clockwise seen from above.
    static func capTriangles(_ segments: [(SIMD2<Float>, SIMD2<Float>)]) -> [[SIMD2<Float>]] {
        let loops = joinIntoLoops(segments)
        guard !loops.isEmpty else { return [] }
        // Each outline's depth is how many others surround it: even ones are solid, odd ones holes.
        let areas = loops.map(signedArea)
        var depth = [Int](repeating: 0, count: loops.count)
        var parent = [Int?](repeating: nil, count: loops.count)
        for i in loops.indices {
            let p = loops[i][0]
            for j in loops.indices where j != i && abs(areas[j]) > abs(areas[i]) && contains(loops[j], p) {
                depth[i] += 1
                if parent[i] == nil || abs(areas[j]) < abs(areas[parent[i]!]) { parent[i] = j }
            }
        }
        var out = [[SIMD2<Float>]]()
        for i in loops.indices where depth[i] % 2 == 0 {
            var outer = loops[i]
            if areas[i] < 0 { outer.reverse() }
            var holes = loops.indices.filter { depth[$0] == depth[i] + 1 && parent[$0] == i }.map { j -> [SIMD2<Float>] in
                areas[j] > 0 ? loops[j].reversed() : loops[j]
            }
            // Bridge the hole furthest right first, as the method requires.
            holes.sort { ($0.map(\.x).max() ?? 0) > ($1.map(\.x).max() ?? 0) }
            for h in holes { outer = bridge(outer, h) }
            out += earClip(outer)
        }
        return out
    }

    static func joinIntoLoops(_ segments: [(SIMD2<Float>, SIMD2<Float>)]) -> [[SIMD2<Float>]] {
        // Points closer than this are the same point.
        let grid: Float = 1e-4
        func key(_ p: SIMD2<Float>) -> SIMD2<Int64> {
            SIMD2(Int64((p.x / grid).rounded()), Int64((p.y / grid).rounded()))
        }
        var ends = [SIMD2<Int64>: [Int]]()
        for (i, s) in segments.enumerated() {
            let a = key(s.0), b = key(s.1)
            if a == b { continue }
            ends[a, default: []].append(i)
            ends[b, default: []].append(i)
        }
        var used = [Bool](repeating: false, count: segments.count)
        var loops = [[SIMD2<Float>]]()
        for start in segments.indices where !used[start] {
            let s = segments[start]
            if key(s.0) == key(s.1) { used[start] = true; continue }
            used[start] = true
            var loop = [s.0]
            var here = s.1
            let first = key(s.0)
            while key(here) != first {
                loop.append(here)
                guard let next = ends[key(here)]?.first(where: { !used[$0] }) else { break }
                used[next] = true
                let n = segments[next]
                here = key(n.0) == key(here) ? n.1 : n.0
            }
            let cleaned = simplify(loop)
            if cleaned.count >= 3 { loops.append(cleaned) }
        }
        return loops
    }

    /// Drops repeated points and spikes (a point that goes out and straight back).
    static func simplify(_ loop: [SIMD2<Float>]) -> [SIMD2<Float>] {
        var pts = loop
        var changed = true
        while changed && pts.count >= 3 {
            changed = false
            var i = 0
            while i < pts.count && pts.count >= 3 {
                let a = pts[(i + pts.count - 1) % pts.count], b = pts[i], c = pts[(i + 1) % pts.count]
                // Points on a straight line stay: the side walls end there too.
                if simd_distance(a, b) < 1e-5 || simd_distance(a, c) < 1e-5 {
                    pts.remove(at: i)
                    changed = true
                } else {
                    i += 1
                }
            }
        }
        return pts
    }

    static func cross(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Float { a.x * b.y - a.y * b.x }

    static func signedArea(_ p: [SIMD2<Float>]) -> Float {
        var s: Float = 0
        for i in p.indices { s += cross(p[i], p[(i + 1) % p.count]) }
        return s / 2
    }

    static func contains(_ poly: [SIMD2<Float>], _ p: SIMD2<Float>) -> Bool {
        var inside = false
        var j = poly.count - 1
        for i in poly.indices {
            let a = poly[i], b = poly[j]
            if (a.y > p.y) != (b.y > p.y), p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x { inside.toggle() }
            j = i
        }
        return inside
    }

    /// Joins a hole (clockwise) into its outline (counter-clockwise) with a two-way cut, so the
    /// pair can be filled as one shape (David Eberly's method).
    static func bridge(_ outer: [SIMD2<Float>], _ hole: [SIMD2<Float>]) -> [SIMD2<Float>] {
        guard let mi = hole.indices.max(by: { hole[$0].x < hole[$1].x }) else { return outer }
        let m = hole[mi]
        // The nearest outline edge straight to the right of the hole's rightmost point.
        var best: (x: Float, i: Int)?
        for i in outer.indices {
            let a = outer[i], b = outer[(i + 1) % outer.count]
            guard (a.y <= m.y && b.y >= m.y) || (b.y <= m.y && a.y >= m.y), a.y != b.y else { continue }
            let x = a.x + (m.y - a.y) * (b.x - a.x) / (b.y - a.y)
            if x >= m.x, best == nil || x < best!.x { best = (x, i) }
        }
        guard let hit = best else { return outer }
        let a = outer[hit.i], b = outer[(hit.i + 1) % outer.count]
        var pi = a.x > b.x ? hit.i : (hit.i + 1) % outer.count
        // Another corner inside the triangle (m, hit, p) would block the view: take the one at
        // the smallest angle instead.
        let h = SIMD2(hit.x, m.y), p = outer[pi]
        var bestAngle = Float.infinity
        for (i, q) in outer.enumerated() where i != pi && inTriangle(q, m, h, p) {
            let d = q - m
            let angle = abs(atan2(d.y, d.x))
            if angle < bestAngle { bestAngle = angle; pi = i }
        }
        var merged = Array(outer[...pi])
        merged += hole[mi...] + hole[..<mi]
        merged += [hole[mi], outer[pi]]
        merged += outer[(pi + 1)...]
        return merged
    }

    static func inTriangle(_ p: SIMD2<Float>, _ a: SIMD2<Float>, _ b: SIMD2<Float>, _ c: SIMD2<Float>) -> Bool {
        let d1 = cross(b - a, p - a), d2 = cross(c - b, p - b), d3 = cross(a - c, p - c)
        let neg = d1 < 0 || d2 < 0 || d3 < 0, pos = d1 > 0 || d2 > 0 || d3 > 0
        return !(neg && pos)
    }

    /// Fills a counter-clockwise outline with triangles by cutting off one corner at a time.
    /// Only dents (and points on a straight line) can block a corner, so only those are checked,
    /// and only the ones near it, found through a grid: fast even for outlines of many thousand points.
    static func earClip(_ poly: [SIMD2<Float>]) -> [[SIMD2<Float>]] {
        let n = poly.count
        guard n >= 3 else { return [] }
        var prev = (0..<n).map { ($0 + n - 1) % n }, next = (0..<n).map { ($0 + 1) % n }
        var alive = [Bool](repeating: true, count: n)
        var dent = [Bool](repeating: false, count: n)
        func isCorner(_ i: Int) -> Bool { cross(poly[i] - poly[prev[i]], poly[next[i]] - poly[i]) > 0 }

        // Grid of dents.
        var lo = poly[0], hi = poly[0]
        for p in poly { lo = simd_min(lo, p); hi = simd_max(hi, p) }
        let cells = max(1, Int(Double(n).squareRoot() / 2))
        let size = simd_max((hi - lo) / Float(cells), SIMD2(repeating: 1e-6))
        func cell(_ p: SIMD2<Float>) -> (Int, Int) {
            let c = (p - lo) / size
            return (min(max(Int(c.x), 0), cells - 1), min(max(Int(c.y), 0), cells - 1))
        }
        var grid = [[Int]](repeating: [], count: cells * cells)
        func addDent(_ i: Int) {
            dent[i] = true
            let (x, y) = cell(poly[i])
            grid[y * cells + x].append(i)
        }
        for i in 0..<n where !isCorner(i) { addDent(i) }

        func isEar(_ i: Int) -> Bool {
            guard !dent[i] else { return false }
            let ia = prev[i], ic = next[i]
            let a = poly[ia], b = poly[i], c = poly[ic]
            let (x0, y0) = cell(simd_min(simd_min(a, b), c)), (x1, y1) = cell(simd_max(simd_max(a, b), c))
            for y in y0...y1 {
                for x in x0...x1 {
                    for j in grid[y * cells + x] where alive[j] && dent[j] && j != ia && j != i && j != ic {
                        let q = poly[j]
                        if q == a || q == b || q == c { continue }     // the bridge's doubled points
                        if inTriangle(q, a, b, c) { return false }
                    }
                }
            }
            return true
        }

        var out = [[SIMD2<Float>]]()
        out.reserveCapacity(n)
        var left = n, i = 0, misses = 0
        while left > 3 {
            let ear = isEar(i)
            if ear || misses > left {
                // (Nothing clean to cut after a full lap means a slightly broken outline: cut anyway.)
                let ia = prev[i], ic = next[i]
                out.append([poly[ia], poly[i], poly[ic]])
                next[ia] = ic
                prev[ic] = ia
                alive[i] = false
                left -= 1
                for k in [ia, ic] {
                    let corner = isCorner(k)
                    if corner { dent[k] = false } else if !dent[k] { addDent(k) }
                }
                i = ia
                misses = 0
            } else {
                i = next[i]
                misses += 1
            }
        }
        out.append([poly[prev[i]], poly[i], poly[next[i]]])
        return out.filter { abs(cross($0[1] - $0[0], $0[2] - $0[1])) > 1e-12 }
    }
}
