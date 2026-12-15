import Foundation
import Testing
@testable import JustPrintCore

/// A 10 mm cube as 12 triangles, offset so it is not centred.
private func cubeTriangles(size s: Float = 10, offset o: SIMD3<Float> = [20, 30, 5]) -> [[SIMD3<Float>]] {
    let p: [SIMD3<Float>] = [[0,0,0],[s,0,0],[s,s,0],[0,s,0],[0,0,s],[s,0,s],[s,s,s],[0,s,s]].map { $0 + o }
    let f = [[0,2,1],[0,3,2],[4,5,6],[4,6,7],[0,1,5],[0,5,4],[1,2,6],[1,6,5],[2,3,7],[2,7,6],[3,0,4],[3,4,7]]
    return f.map { $0.map { p[$0] } }
}

private func binarySTL(_ tris: [[SIMD3<Float>]], header: String = "binary") -> Data {
    var d = Data(header.utf8.prefix(80))
    d.append(Data(count: 80 - d.count))
    var n = UInt32(tris.count).littleEndian
    d.append(Data(bytes: &n, count: 4))
    for t in tris {
        for f in [Float](repeating: 0, count: 3) + t.flatMap({ [$0.x, $0.y, $0.z] }) {
            var b = f.bitPattern.littleEndian
            d.append(Data(bytes: &b, count: 4))
        }
        d.append(contentsOf: [0, 0])
    }
    return d
}

private func asciiSTL(_ tris: [[SIMD3<Float>]]) -> Data {
    var s = "solid cube\n"
    for t in tris {
        s += "  facet normal 0 0 0\n    outer loop\n"
        for v in t { s += "      vertex \(v.x) \(v.y) \(v.z)\n" }
        s += "    endloop\n  endfacet\n"
    }
    return Data((s + "endsolid cube\n").utf8)
}

@Test func readsBinary() throws {
    let m = try STL.read(data: binarySTL(cubeTriangles()))
    #expect(m.triangleCount == 12)
    #expect(m.bounds == Box(min: [20, 30, 5], max: [30, 40, 15]))
}

@Test func readsBinaryThatStartsWithSolid() throws {
    let m = try STL.read(data: binarySTL(cubeTriangles(), header: "solid but actually binary"))
    #expect(m.triangleCount == 12)
}

@Test func readsASCII() throws {
    let m = try STL.read(data: asciiSTL(cubeTriangles()))
    #expect(m.triangleCount == 12)
    #expect(m.bounds.size == [10, 10, 10])
}

@Test func centresOnBed() throws {
    let m = try STL.read(data: binarySTL(cubeTriangles())).centredOnBed()
    #expect(m.bounds == Box(min: [-5, -5, 0], max: [5, 5, 10]))
}

@Test func normalsPointOutward() throws {
    let m = try STL.read(data: binarySTL(cubeTriangles()))
    let n = m.faceNormals()
    #expect(n[0] == [0, 0, -1])  // bottom face
    #expect(n[2] == [0, 0, 1])   // top face
}

@Test func rejectsBadFiles() {
    #expect(throws: STLError.empty) { try STL.read(data: Data()) }
    #expect(throws: STLError.notSTL) { try STL.read(data: Data("hello".utf8)) }
    var cut = binarySTL(cubeTriangles())
    cut.removeLast(10)
    #expect(throws: STLError.truncated) { try STL.read(data: cut) }
}
