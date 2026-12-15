import Foundation
import Testing
import simd
@testable import JustPrintCore

@Test func objReadsQuadsAndNegativeIndices() throws {
    let obj = """
    # a 10 mm square made of one quad, then one triangle using negative indices
    v 0 0 0
    v 10 0 0
    v 10 10 0
    v 0 10 0
    vn 0 0 1
    f 1/1/1 2/2/1 3/3/1 4/4/1
    v 0 0 5
    f -1 1 2
    """
    let m = try OBJ.read(Data(obj.utf8))
    #expect(m.triangleCount == 3)
    #expect(m.bounds.max == [10, 10, 5])
}

@Test func objRejectsMissingVertices() {
    #expect(throws: ModelFileError.self) { try OBJ.read(Data("v 0 0 0\nf 1 2 3\n".utf8)) }
}

/// Zips files with the system zip tool (deflated, like real 3MF files).
func makeZip(_ files: [String: String]) throws -> Data {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("jp3mf-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    for (name, text) in files {
        let url = dir.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
    p.currentDirectoryURL = dir
    p.arguments = ["-q", "-r", "out.zip"] + files.keys.sorted()
    try p.run()
    p.waitUntilExit()
    return try Data(contentsOf: dir.appendingPathComponent("out.zip"))
}

let tetra = """
<mesh><vertices><vertex x="0" y="0" z="0"/><vertex x="1" y="0" z="0"/><vertex x="0" y="1" z="0"/><vertex x="0" y="0" z="1"/></vertices>
<triangles><triangle v1="0" v2="2" v3="1"/><triangle v1="0" v2="1" v3="3"/><triangle v1="1" v2="2" v3="3"/><triangle v1="0" v2="3" v3="2"/></triangles></mesh>
"""

@Test func threeMFReadsItemsUnitsTransformsAndComponents() throws {
    let model = """
    <?xml version="1.0" encoding="UTF-8"?>
    <model unit="centimeter" xmlns="http://schemas.microsoft.com/3dmanufacturing/core/2015/02"
           xmlns:p="http://schemas.microsoft.com/3dmanufacturing/production/2015/06">
     <resources>
      <object id="1" name="Tetra" type="model">\(tetra)</object>
      <object id="2" name="Pair" type="model"><components>
        <component objectid="1"/>
        <component objectid="9" p:path="/3D/Objects/other.model" transform="1 0 0 0 1 0 0 0 1 5 0 0"/>
      </components></object>
     </resources>
     <build>
      <item objectid="1" transform="2 0 0 0 2 0 0 0 2 10 0 0"/>
      <item objectid="2"/>
     </build>
    </model>
    """
    let other = """
    <?xml version="1.0"?><model unit="centimeter" xmlns="http://schemas.microsoft.com/3dmanufacturing/core/2015/02">
    <resources><object id="9">\(tetra)</object></resources><build/></model>
    """
    let rels = """
    <?xml version="1.0"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
    <Relationship Target="/3D/3dmodel.model" Id="rel0" Type="http://schemas.microsoft.com/3dmanufacturing/2013/01/3dmodel"/></Relationships>
    """
    let data = try makeZip(["_rels/.rels": rels, "3D/3dmodel.model": model, "3D/Objects/other.model": other])
    let parts = try ThreeMF.read(data, fallbackName: "file")
    #expect(parts.count == 2)
    #expect(parts[0].name == "Tetra")
    #expect(parts[0].mesh.triangleCount == 4)
    // Scaled ×2 and moved 10 cm along X, in centimetres → mm.
    #expect(parts[0].mesh.bounds.min == [100, 0, 0])
    #expect(parts[0].mesh.bounds.max == [120, 20, 20])
    // The second item: its own tetra plus one from the other file, 5 cm to the right.
    #expect(parts[1].name == "Pair")
    #expect(parts[1].mesh.triangleCount == 8)
    #expect(parts[1].mesh.bounds.max.x == 60)
}

@Test func threeMFRejectsNonZip() {
    #expect(throws: ModelFileError.notAZip) { try ThreeMF.read(Data("not a zip at all, sorry".utf8), fallbackName: "x") }
}
