import Foundation
import simd
import Testing
@testable import GXSlicerCore

/// A closed 10 mm cube, outward-facing, as a triangle list with separate corners per triangle.
private func cubeTriangles() -> [[SIMD3<Float>]] {
    let p = (0..<8).map { i in SIMD3<Float>(Float(i & 1) * 10, Float((i >> 1) & 1) * 10, Float((i >> 2) & 1) * 10) }
    let quads = [[0, 2, 3, 1], [4, 5, 7, 6], [0, 1, 5, 4], [2, 6, 7, 3], [0, 4, 6, 2], [1, 3, 7, 5]]
    return quads.flatMap { q in [[p[q[0]], p[q[1]], p[q[2]]], [p[q[0]], p[q[2]], p[q[3]]]] }
}
private func mesh(_ tris: [[SIMD3<Float>]]) -> Mesh { Mesh(vertices: tris.flatMap { $0 }) }
private func volume(_ m: Mesh) -> Float {
    (0..<m.triangleCount).reduce(0) { s, t in
        s + simd_dot(m.vertices[3 * t], simd_cross(m.vertices[3 * t + 1], m.vertices[3 * t + 2])) / 6
    }
}

@Test func aCleanCubeIsClean() {
    let r = MeshRepair.check(mesh(cubeTriangles()))
    #expect(r.isClean)
    #expect(r.nonManifoldEdges == 0)
    #expect(abs(volume(mesh(cubeTriangles())) - 1000) < 0.01)
}

@Test func repairFixesAFlippedFace() {
    var t = cubeTriangles()
    t[3].swapAt(1, 2)
    let (fixed, r) = MeshRepair.repair(mesh(t))
    #expect(r.flipped == 1)
    #expect(r.insideOut == 0)
    #expect(MeshRepair.check(fixed).isClean)
    #expect(abs(volume(fixed) - 1000) < 0.01)
}

@Test func repairTurnsAnInsideOutCubeAround() {
    let t = cubeTriangles().map { [$0[0], $0[2], $0[1]] }
    let (fixed, r) = MeshRepair.repair(mesh(t))
    #expect(r.insideOut == 1)
    #expect(r.flipped == 0)
    #expect(abs(volume(fixed) - 1000) < 0.01)
}

@Test func repairClosesAHoleAndDropsJunk() {
    var t = cubeTriangles()
    t.removeLast(2)                       // the whole +X side is missing
    t.append(t[0])                        // a duplicate
    t.append([SIMD3(1, 1, 1), SIMD3(1, 1, 1), SIMD3(2, 2, 2)])   // no area
    let (fixed, r) = MeshRepair.repair(mesh(t))
    #expect(r.holes == 1)
    #expect(r.duplicates == 1)
    #expect(r.degenerate == 1)
    #expect(fixed.triangleCount == 12)
    #expect(MeshRepair.check(fixed).isClean)
    #expect(abs(volume(fixed) - 1000) < 0.01)
    #expect(r.summary == "1 hole, 1 duplicate face, 1 broken face")
}

@Test func repairWeldsNearlyTouchingCorners() {
    // Corners a hair apart, as some exporters write them: still one closed solid.
    let t = cubeTriangles().map { $0.map { $0 + SIMD3<Float>(repeating: Float.random(in: 0..<0.00002)) } }
    #expect(MeshRepair.check(mesh(t)).isClean)
}

@Test func repairKeepsTheSampleModelsIntact() throws {
    let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("samples")
    for name in ["cube_20mm.stl", "torus.stl"] {
        let m = try STL.read(url: folder.appendingPathComponent(name))
        let r = MeshRepair.check(m)
        #expect(r.isClean, "\(name): \(r.summary)")
    }
    // The tee's post really is open at the top (it was left out where it meets the bar).
    let tee = try STL.read(url: folder.appendingPathComponent("tee_overhang.stl"))
    #expect(MeshRepair.check(tee).holes == 1)
    let (fixed, _) = MeshRepair.repair(tee)
    #expect(MeshRepair.check(fixed).isClean)
    #expect(fixed.bounds == tee.bounds)
}
