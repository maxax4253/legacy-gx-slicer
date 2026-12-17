import Foundation
import simd
import Testing
@testable import GXSlicerCore

private func volume(_ m: Mesh) -> Float {
    (0..<m.triangleCount).reduce(0) { s, t in
        s + simd_dot(m.vertices[3 * t], simd_cross(m.vertices[3 * t + 1], m.vertices[3 * t + 2])) / 6
    }
}

private func cube(_ s: Float = 10) -> Mesh {
    let p = (0..<8).map { i in SIMD3<Float>(Float(i & 1) * s, Float((i >> 1) & 1) * s, Float((i >> 2) & 1) * s) }
    let quads = [[0, 2, 3, 1], [4, 5, 7, 6], [0, 1, 5, 4], [2, 6, 7, 3], [0, 4, 6, 2], [1, 3, 7, 5]]
    return Mesh(vertices: quads.flatMap { q in [p[q[0]], p[q[1]], p[q[2]], p[q[0]], p[q[2]], p[q[3]]] })
}

private let samples = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("samples")

@Test func cuttingACubeGivesTwoSolidParts() throws {
    let r = try #require(MeshCut.cut(cube(), atZ: 4))
    #expect(abs(volume(r.below) - 400) < 0.1)
    #expect(abs(volume(r.above) - 600) < 0.1)
    #expect(MeshRepair.check(r.below).isClean)
    #expect(MeshRepair.check(r.above).isClean)
    #expect(abs(r.below.bounds.max.z - 4) < 1e-4)
    #expect(abs(r.above.bounds.min.z - 4) < 1e-4)
}

@Test func cuttingThroughACornerHeightStillWorks() throws {
    // Exactly at the top face's height minus nothing: the cut misses.
    #expect(MeshCut.cut(cube(), atZ: 10) == nil)
    #expect(MeshCut.cut(cube(), atZ: 0) == nil)
    let r = try #require(MeshCut.cut(cube(), atZ: 9.99995))
    #expect(MeshRepair.check(r.below).isClean)
}

@Test func cuttingARingClosesBothCutFacesAroundTheHole() throws {
    let torus = try #require(ModelFiles.read(url: samples.appendingPathComponent("torus.stl")).first).mesh
    let b = torus.bounds
    let mid = (b.min.z + b.max.z) / 2 + 0.013
    let r = try #require(MeshCut.cut(torus, atZ: mid))
    #expect(MeshRepair.check(r.below).isClean)
    #expect(MeshRepair.check(r.above).isClean)
    let total = volume(torus)
    #expect(abs(volume(r.below) + volume(r.above) - total) < total * 0.001)
    // The ring's hole stays open: nothing of the cut face covers the middle.
    let capCentre = r.below.vertices.filter { abs($0.z - mid) < 1e-4 }
    #expect(!capCentre.isEmpty)
    let c = SIMD2((b.min.x + b.max.x) / 2, (b.min.y + b.max.y) / 2)
    for t in 0..<r.below.triangleCount {
        let tri = r.below.vertices[(3 * t)..<(3 * t + 3)]
        guard tri.allSatisfy({ abs($0.z - mid) < 1e-4 }) else { continue }
        let pts = tri.map { SIMD2($0.x, $0.y) }
        #expect(!MeshCut.inTriangle(c, pts[0], pts[1], pts[2]))
    }
}

@Test func perModelSettingsChangeOnlyThatModel() {
    var s = PrintSettings()
    s.infillPercent = 15
    let o = ModelOverrides(infillPercent: 60, walls: 4)
    let m = s.applying(o)
    #expect(m.infillPercent == 60 && m.walls == 4 && m.infillPattern == s.infillPattern)
    #expect(o.count == 2 && !o.isEmpty && ModelOverrides().isEmpty)
}

@Test func materialProfilesSetTemperaturesAndAreChecked() {
    var s = PrintSettings()
    var p = MaterialProfile(name: "Silk PLA", base: .pla)
    p.nozzleTemp = 220
    p.fanPercent = 80
    s.nozzleTemp = 205
    s.use(p)
    #expect(s.effectiveNozzleTemp == 220 && s.nozzleTemp == nil && s.fanPercent == 80 && s.materialName == "Silk PLA")
    p.nozzleTemp = 260
    s.use(p)
    #expect(!s.problems.isEmpty)
    // Old saved settings (without a profile) still load.
    let old = #"{"quality":"standard","material":"pla","infillPercent":20,"infillPattern":"grid","walls":2,"supports":"none","supportsFromBedOnly":true,"adhesion":"skirt"}"#
    let decoded = try? JSONDecoder().decode(PrintSettings.self, from: Data(old.utf8))
    #expect(decoded?.infillPercent == 20 && decoded?.profile == nil)
}

@Test func cuttingADetailedWavyShapeStaysSolid() throws {
    // A wavy cylinder, 3000 points round: a long outline full of dents.
    let n = 3000, rings = 10
    func p(_ i: Int, _ r: Int) -> SIMD3<Float> {
        let a = Float(i % n) / Float(n) * 2 * .pi
        let rad: Float = 30 + 3 * sin(a * 40)
        return [rad * cos(a), rad * sin(a), Float(r) * 2]
    }
    var v = [SIMD3<Float>]()
    for r in 0..<rings - 1 {
        for i in 0..<n {
            let a = p(i, r), b = p(i + 1, r), c = p(i + 1, r + 1), d = p(i, r + 1)
            v += [a, b, c, a, c, d]
        }
    }
    for r in [0, rings - 1] {
        for i in 0..<n {
            let a = p(i, r), b = p(i + 1, r), o = SIMD3<Float>(0, 0, Float(r) * 2)
            v += r == 0 ? [o, b, a] : [o, a, b]
        }
    }
    let m = Mesh(vertices: v)
    let r = try #require(MeshCut.cut(m, atZ: 9.3))
    #expect(MeshRepair.check(r.below).isClean)
    #expect(MeshRepair.check(r.above).isClean)
    let total = volume(m)
    #expect(abs(volume(r.below) + volume(r.above) - total) < abs(total) * 0.001)
}
