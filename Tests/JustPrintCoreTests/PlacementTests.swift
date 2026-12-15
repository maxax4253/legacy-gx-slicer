import Foundation
import simd
import Testing
@testable import JustPrintCore

/// A box 10 (x) × 20 (y) × 30 (z) mm, deliberately placed off-centre.
private func box(_ sx: Float = 10, _ sy: Float = 20, _ sz: Float = 30, at o: SIMD3<Float> = [40, -10, 7]) -> Mesh {
    let p: [SIMD3<Float>] = [[0,0,0],[sx,0,0],[sx,sy,0],[0,sy,0],[0,0,sz],[sx,0,sz],[sx,sy,sz],[0,sy,sz]].map { $0 + o }
    let f = [[0,2,1],[0,3,2],[4,5,6],[4,6,7],[0,1,5],[0,5,4],[1,2,6],[1,6,5],[2,3,7],[2,7,6],[3,0,4],[3,4,7]]
    return Mesh(vertices: f.flatMap { $0.map { p[$0] } })
}

private func close(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ eps: Float = 1e-3) -> Bool {
    simd_length(a - b) < eps
}

@Test func newModelSitsCentredOnBed() {
    let m = PlacedModel(mesh: box())
    #expect(close(m.bounds.min, [-5, -10, 0]))
    #expect(close(m.bounds.max, [5, 10, 30]))
    #expect(m.problems.isEmpty)
}

@Test func rotatingKeepsItOnTheBed() {
    var m = PlacedModel(mesh: box())
    m.move(by: [20, 0, 0])
    m.rotate(about: .x, degrees: 90)
    #expect(close(m.size, [10, 30, 20]))
    #expect(abs(m.bounds.min.z) < 1e-4)
    #expect(close(m.bounds.centre * [1, 1, 0], [20, 0, 0]))
}

@Test func fourQuarterTurnsComeBackExactly() {
    var m = PlacedModel(mesh: box())
    for _ in 0..<4 { m.rotate(about: .y, degrees: 90) }
    #expect(close(m.size, [10, 20, 30], 1e-5))
}

@Test func scaleKeepsBottomAndCentre() {
    var m = PlacedModel(mesh: box())
    m.moveFootprint(toX: 30, y: -20)
    m.setScale([2, 2, 2])
    #expect(close(m.size, [20, 40, 60]))
    #expect(close(m.bounds.centre * [1, 1, 0], [30, -20, 0]))
    #expect(abs(m.bounds.min.z) < 1e-4)
}

@Test func detectsEachProblem() {
    var m = PlacedModel(mesh: box())
    m.moveFootprint(toX: 72)
    #expect(m.problems == [.outsideX])
    m.centreOnBed()
    m.moveFootprint(y: -71)
    #expect(m.problems == [.outsideY])
    m.centreOnBed()
    m.setBottom(z: -1)
    #expect(m.problems == [.belowBed])
    #expect(!m.canPrint)
    m.setBottom(z: 5)
    #expect(m.problems == [.floating(mm: 5)])
    #expect(m.canPrint)
    m.dropToBed()
    m.setScale([1, 1, 6])
    #expect(m.problems.contains(.tooTall))
}

@Test func edgeToEdgeFits() {
    var m = PlacedModel(mesh: box(150, 150, 150))
    #expect(m.problems.isEmpty)
    m.move(by: [0.5, 0, 0])
    #expect(m.problems == [.outsideX])
}

@Test func fitScaleShrinksBigModel() {
    var m = PlacedModel(mesh: box(300, 40, 10))
    #expect(!m.canPrint)
    m.setScale(SIMD3(repeating: m.fitScaleFactor()))
    #expect(m.canPrint)
    #expect(abs(m.size.x - 148) < 0.01)
}

@Test func transformedMeshMatchesBounds() {
    var m = PlacedModel(mesh: box())
    m.rotate(about: .z, degrees: 30)
    m.setScale([1.5, 1, 0.5])
    m.move(by: [10, 5, 0])
    #expect(close(m.transformedMesh().bounds.min, m.bounds.min))
    #expect(close(m.transformedMesh().bounds.max, m.bounds.max))
}

@Test func undoRestoresBoundsExactly() {
    var m = PlacedModel(mesh: box())
    let before = m.transform
    let bounds = m.bounds
    m.rotate(about: .x, degrees: 45)
    m.setScale([3, 3, 3])
    m.setTransform(before)
    #expect(close(m.bounds.min, bounds.min) && close(m.bounds.max, bounds.max))
}

@Test func cannotWanderOffScreen() {
    var m = PlacedModel(mesh: box())
    m.moveFootprint(toX: 500, y: -500)
    #expect(abs(m.bounds.centre.x - 150) < 1e-3)
    #expect(abs(m.bounds.centre.y + 150) < 1e-3)
    m.setBottom(z: 400)
    #expect(m.bounds.min.z == Voxel.maxHeight)
}

// MARK: - Overhangs

/// A 20 mm "T": a 6 mm post with a 20 × 20 × 4 mm slab on top. The slab's underside overhangs.
private func tee() -> Mesh {
    func box(_ lo: SIMD3<Float>, _ hi: SIMD3<Float>) -> [SIMD3<Float>] {
        let p: [SIMD3<Float>] = [[lo.x, lo.y, lo.z], [hi.x, lo.y, lo.z], [hi.x, hi.y, lo.z], [lo.x, hi.y, lo.z],
                                 [lo.x, lo.y, hi.z], [hi.x, lo.y, hi.z], [hi.x, hi.y, hi.z], [lo.x, hi.y, hi.z]]
        let f = [[0,2,1],[0,3,2],[4,5,6],[4,6,7],[0,1,5],[0,5,4],[1,2,6],[1,6,5],[2,3,7],[2,7,6],[3,0,4],[3,4,7]]
        return f.flatMap { $0.map { p[$0] } }
    }
    // Leave out the post's top face: it would sit hidden against the slab, which real models don't have.
    let post = box([-3, -3, 0], [3, 3, 16])
    let postWithoutTop = stride(from: 0, to: post.count, by: 3)
        .filter { i in !(post[i].z == 16 && post[i + 1].z == 16 && post[i + 2].z == 16) }
        .flatMap { post[$0..<$0 + 3] }
    return Mesh(vertices: postWithoutTop + box([-10, -10, 16], [10, 10, 20]))
}

@Test func overhangsFindTheSlabUnderside() {
    let r = Overhangs.find(in: PlacedModel(mesh: tee()))
    // The slab's 20 × 20 underside.
    #expect(r.triangles.count == 2)
    #expect(abs(r.area - 400) < 0.01)
    #expect(r.isSignificant)
}

@Test func bottomOnBedIsNotAnOverhang() {
    var p = PlacedModel(mesh: tee())
    p.rotate(about: .x, degrees: 180)        // slab now on the bed, post sticking up
    let r = Overhangs.find(in: p)
    #expect(r.area < 0.01)
    #expect(!r.isSignificant)
}

@Test func gentleSlopesAreFine() {
    // A downward face 40° from vertical (support starts beyond 50°).
    let s: Float = 10
    let lean = tan(Float(50) * .pi / 180) * s     // rises 50° from horizontal = 40° from vertical
    var v: [SIMD3<Float>] = []
    // underside triangle of a wedge, lifted off the bed by a base triangle
    v += [[0, 0, 0], [s, 0, 0], [0, s, 0]]                       // on the bed, facing down: ignored
    v += [[0, 0, 5], [0, s, 5 + lean], [s, 0, 5]]
    #expect(Overhangs.find(in: PlacedModel(mesh: Mesh(vertices: v))).triangles.isEmpty)
    // The same face at 60° from vertical does need support.
    let steep = tan(Float(30) * .pi / 180) * s
    v[4] = [0, s, 5 + steep]
    #expect(Overhangs.find(in: PlacedModel(mesh: Mesh(vertices: v))).triangles == [1])
}

// MARK: - Several models, picking, lay flat

@Test func arrangeKeepsModelsApartAndOnTheBed() throws {
    let sizes: [SIMD2<Float>] = [[40, 40], [30, 20], [60, 10], [20, 20], [50, 50]]
    let centres = try #require(BedLayout.arrange(sizes))
    let boxes = zip(sizes, centres).map { s, c in
        Box(min: SIMD3(c.x - s.x / 2, c.y - s.y / 2, 0), max: SIMD3(c.x + s.x / 2, c.y + s.y / 2, 1))
    }
    #expect(BedLayout.overlaps(boxes).isEmpty)
    for b in boxes {
        #expect(b.min.x >= -Voxel.halfBed && b.max.x <= Voxel.halfBed)
        #expect(b.min.y >= -Voxel.halfBed && b.max.y <= Voxel.halfBed)
    }
    // Gaps are kept.
    for i in boxes.indices { for j in boxes.indices where j > i {
        let a = boxes[i], b = boxes[j]
        let dx = max(b.min.x - a.max.x, a.min.x - b.max.x), dy = max(b.min.y - a.max.y, a.min.y - b.max.y)
        #expect(max(dx, dy) >= BedLayout.gap - 0.01)
    } }
}

@Test func arrangeSaysWhenThingsDontFit() {
    #expect(BedLayout.arrange([[100, 100], [100, 100]]) == nil)
    #expect(BedLayout.arrange([[160, 10]]) == nil)
}

@Test func freeSpotAvoidsOthers() throws {
    let middle = Box(min: [-20, -20, 0], max: [20, 20, 10])
    let c = try #require(BedLayout.freeSpot(for: [30, 30], avoiding: [middle]))
    let new = Box(min: [c.x - 15, c.y - 15, 0], max: [c.x + 15, c.y + 15, 10])
    #expect(BedLayout.overlaps([middle, new]).isEmpty)
    #expect(BedLayout.freeSpot(for: [140, 140], avoiding: [middle]) == nil)
}

@Test func rayPicksTheNearFace() throws {
    let cube = PlacedModel(mesh: box(20, 20, 20, at: .zero))
    // Looking straight down at the cube's top.
    let hit = try #require(cube.hit(Ray(origin: [3, 4, 100], direction: [0, 0, -1])))
    #expect(abs(hit.t - 80) < 0.001)
    #expect(simd_distance(cube.worldNormal(ofTriangle: hit.triangle), [0, 0, 1]) < 1e-4)
    #expect(cube.hit(Ray(origin: [50, 50, 100], direction: [0, 0, -1])) == nil)
}

@Test func layFlatPutsTheChosenFaceDown() {
    // A wedge: its sloped face should end up on the bed.
    var m = PlacedModel(mesh: Mesh(vertices: wedge()))
    let normals = m.transformedMesh().faceNormals()
    let slope = normals.first { $0.z > 0.1 && $0.z < 0.99 }!
    m.layFlat(normal: slope)
    let after = m.transformedMesh().faceNormals()
    #expect(after.contains { simd_distance($0, [0, 0, -1]) < 1e-3 })
    #expect(abs(m.bounds.min.z) < 1e-3)
}

@Test func bestFlatFaceIsTheBigOne() throws {
    // A 40 × 30 × 4 plate stood on its thin edge: laying flat should pick a big face.
    var m = PlacedModel(mesh: box(4, 30, 40, at: .zero))
    let n = try #require(m.bestFlatNormal())
    m.layFlat(normal: n)
    #expect(abs(m.size.z - 4) < 1e-3)
}

/// A wedge 20 long, 10 wide, rising from 0 to 10 mm.
func wedge() -> [SIMD3<Float>] {
    let a: SIMD3<Float> = [0, 0, 0], b: SIMD3<Float> = [20, 0, 0], c: SIMD3<Float> = [20, 10, 0], d: SIMD3<Float> = [0, 10, 0]
    let e: SIMD3<Float> = [20, 0, 10], f: SIMD3<Float> = [20, 10, 10]
    return [a, c, b, a, d, c,           // bottom
            a, b, e, d, f, c,           // sides
            b, c, f, b, f, e,           // back wall
            a, e, f, a, f, d]           // slope
}

@Test func arrangePrefersSquareLayouts() throws {
    let sizes = [SIMD2<Float>](repeating: [30, 30], count: 4)
    let c = try #require(BedLayout.arrange(sizes))
    let xs = Set(c.map { Int($0.x.rounded()) }), ys = Set(c.map { Int($0.y.rounded()) })
    #expect(xs.count == 2 && ys.count == 2)     // 2 × 2, not a row of 4
}
