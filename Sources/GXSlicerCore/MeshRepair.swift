import Foundation
import simd

/// What's wrong with a mesh, and what a repair changed.
public struct MeshReport: Equatable, Sendable {
    /// Triangles with no area (two corners in the same place, or all three in a line).
    public var degenerate = 0
    /// Triangles that appear twice.
    public var duplicates = 0
    /// Triangles facing the wrong way compared with their neighbours.
    public var flipped = 0
    /// Separate pieces that are inside out (every face pointing inwards).
    public var insideOut = 0
    /// Gaps in the surface: loops of edges with a triangle on one side only.
    public var holes = 0
    /// Edges shared by more than two triangles. Reported, not changed.
    public var nonManifoldEdges = 0

    public init() {}

    /// Problems a repair can fix.
    public var fixable: Int { degenerate + duplicates + flipped + insideOut + holes }
    public var isClean: Bool { fixable == 0 }

    /// "3 holes, 12 flipped faces", for the model card.
    public var summary: String {
        var parts = [String]()
        func add(_ n: Int, _ one: String, _ many: String) { if n > 0 { parts.append("\(n) \(n == 1 ? one : many)") } }
        add(holes, "hole", "holes")
        add(flipped, "flipped face", "flipped faces")
        add(insideOut, "inside-out part", "inside-out parts")
        add(duplicates, "duplicate face", "duplicate faces")
        add(degenerate, "broken face", "broken faces")
        return parts.joined(separator: ", ")
    }
}

/// Checks and repairs triangle meshes, the usual problems in STL files: unconnected corners,
/// zero-area and duplicate triangles, inconsistent or inside-out faces, and holes.
///
/// It doesn't move the surface: corners closer than `weldTolerance` are joined, holes are
/// closed with flat fans of triangles along their edges, and nothing else changes shape.
public enum MeshRepair {
    public static let weldTolerance: Float = 1e-4   // mm

    public static func check(_ mesh: Mesh) -> MeshReport { run(mesh).report }

    public static func repair(_ mesh: Mesh) -> (mesh: Mesh, report: MeshReport) {
        let r = run(mesh)
        return (r.mesh, r.report)
    }

    private struct Tri {
        var a: Int32, b: Int32, c: Int32
        mutating func flip() { swap(&b, &c) }
    }

    private static func run(_ mesh: Mesh) -> (mesh: Mesh, report: MeshReport) {
        var report = MeshReport()

        // 1. Join corners that are at (almost) the same place.
        var points = [SIMD3<Float>]()
        var index = [SIMD3<Int64>: Int32]()
        index.reserveCapacity(mesh.vertices.count / 3)
        func id(_ v: SIMD3<Float>) -> Int32 {
            let k = SIMD3<Int64>(Int64((v.x / weldTolerance).rounded()), Int64((v.y / weldTolerance).rounded()),
                                 Int64((v.z / weldTolerance).rounded()))
            if let i = index[k] { return i }
            let i = Int32(points.count)
            points.append(v)
            index[k] = i
            return i
        }
        var tris = [Tri]()
        tris.reserveCapacity(mesh.triangleCount)
        var seen = Set<SIMD3<Int32>>()
        for t in 0..<mesh.triangleCount {
            let a = id(mesh.vertices[3 * t]), b = id(mesh.vertices[3 * t + 1]), c = id(mesh.vertices[3 * t + 2])
            // 2. Drop triangles without area.
            let area = simd_length(simd_cross(points[Int(b)] - points[Int(a)], points[Int(c)] - points[Int(a)]))
            if a == b || b == c || a == c || area < 1e-10 { report.degenerate += 1; continue }
            // 3. Drop repeats (either winding).
            let s = [a, b, c].sorted()
            if !seen.insert(SIMD3(s[0], s[1], s[2])).inserted { report.duplicates += 1; continue }
            tris.append(Tri(a: a, b: b, c: c))
        }

        // Which triangles use each edge.
        func key(_ u: Int32, _ v: Int32) -> UInt64 { u < v ? UInt64(u) << 32 | UInt64(v) : UInt64(v) << 32 | UInt64(u) }
        func edges(_ t: Tri) -> [(Int32, Int32)] { [(t.a, t.b), (t.b, t.c), (t.c, t.a)] }
        var users = [UInt64: [Int32]]()
        users.reserveCapacity(tris.count * 3 / 2)
        for (i, t) in tris.enumerated() { for (u, v) in edges(t) { users[key(u, v), default: []].append(Int32(i)) } }
        report.nonManifoldEdges = users.values.filter { $0.count > 2 }.count

        // 4. Make each connected piece face one way: a neighbour across a shared edge must run
        //    that edge the opposite way.
        func runs(_ t: Tri, _ u: Int32, _ v: Int32) -> Bool {
            (t.a == u && t.b == v) || (t.b == u && t.c == v) || (t.c == u && t.a == v)
        }
        var piece = [Int32](repeating: -1, count: tris.count)
        var turned = [Bool](repeating: false, count: tris.count)
        var pieces = [[Int32]]()
        for start in tris.indices where piece[start] < 0 {
            let p = Int32(pieces.count)
            var members: [Int32] = [Int32(start)]
            piece[start] = p
            var queue = [Int32(start)]
            var head = 0
            while head < queue.count {
                let i = Int(queue[head]); head += 1
                for (u, v) in edges(tris[i]) {
                    guard let list = users[key(u, v)], list.count == 2 else { continue }
                    let j = Int(list[0] == Int32(i) ? list[1] : list[0])
                    guard piece[j] < 0 else { continue }
                    if runs(tris[j], u, v) {   // same direction: flip it
                        tris[j].flip()
                        turned[j] = true
                    }
                    piece[j] = p
                    members.append(Int32(j))
                    queue.append(Int32(j))
                }
            }
            pieces.append(members)
        }

        // 5. Holes: follow the edges with a triangle on one side only and close each loop.
        var next = [Int32: [Int32]]()   // hole edges run opposite to the triangle edge beside them
        for (k, list) in users where list.count == 1 {
            let t = tris[Int(list[0])]
            let u = Int32(k >> 32), v = Int32(truncatingIfNeeded: k & 0xFFFF_FFFF)
            if runs(t, u, v) { next[v, default: []].append(u) } else { next[u, default: []].append(v) }
        }
        var fill = [Tri]()
        while let start = next.keys.first {
            var loop = [start]
            var at = start
            var closed = false
            while loop.count <= 100_000 {
                guard var outs = next[at], let to = outs.popLast() else { break }
                next[at] = outs.isEmpty ? nil : outs
                if to == start { closed = true; break }
                loop.append(to)
                at = to
            }
            guard closed, loop.count >= 3 else { continue }
            report.holes += 1
            for i in 1..<(loop.count - 1) { fill.append(Tri(a: loop[0], b: loop[i], c: loop[i + 1])) }
        }
        // Each patch belongs to the piece it closes, for the inside-out check below.
        let filledFrom = tris.count
        tris += fill

        // 6. Inside-out pieces: the enclosed volume comes out negative.
        var pieceOfFill = [Int32](repeating: -1, count: fill.count)
        if !fill.isEmpty {
            var pieceOfPoint = [Int32: Int32]()
            for (i, t) in tris[..<filledFrom].enumerated() { pieceOfPoint[t.a] = piece[i] }
            for (i, t) in fill.enumerated() { pieceOfFill[i] = pieceOfPoint[t.a] ?? -1 }
        }
        func volume(_ t: Tri) -> Float {
            let a = points[Int(t.a)], b = points[Int(t.b)], c = points[Int(t.c)]
            return simd_dot(a, simd_cross(b, c)) / 6
        }
        var pieceVolume = [Float](repeating: 0, count: pieces.count)
        for i in 0..<filledFrom { pieceVolume[Int(piece[i])] += volume(tris[i]) }
        for (i, p) in pieceOfFill.enumerated() where p >= 0 { pieceVolume[Int(p)] += volume(tris[filledFrom + i]) }
        let inverted = Set(pieceVolume.indices.filter { pieceVolume[$0] < 0 }.map(Int32.init))
        // Count against the final direction: if most of a piece had to turn, the piece was
        // inside out and the few that didn't were the flipped ones.
        for (p, members) in pieces.enumerated() {
            let flip = inverted.contains(Int32(p))
            let changed = members.filter { turned[Int($0)] != flip }.count
            if changed * 2 > members.count {
                report.insideOut += 1
                report.flipped += members.count - changed
            } else {
                report.flipped += changed
            }
        }
        if !inverted.isEmpty {
            for i in 0..<filledFrom where inverted.contains(piece[i]) { tris[i].flip() }
            for (i, p) in pieceOfFill.enumerated() where inverted.contains(p) {
                tris[filledFrom + i].flip()
            }
        }

        var out = [SIMD3<Float>]()
        out.reserveCapacity(tris.count * 3)
        for t in tris { out += [points[Int(t.a)], points[Int(t.b)], points[Int(t.c)]] }
        return (Mesh(vertices: out), report)
    }
}
