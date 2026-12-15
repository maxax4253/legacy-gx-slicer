import AppKit
import JustPrintCore
import RealityKit

/// Builds the RealityKit entities for the bed, build volume and model.
/// Scene units are millimetres with Y up. Printer (x, y, z) maps to scene (x, z, -y),
/// so the printer's front edge faces the default camera.
@MainActor
enum BedScene {
    static func scenePoint(_ p: SIMD3<Float>) -> SIMD3<Float> { [p.x, p.z, -p.y] }
    static func printerPoint(_ s: SIMD3<Float>) -> SIMD3<Float> { [s.x, -s.z, s.y] }

    /// Printer-to-scene axes as a matrix (a pure rotation, so its inverse is its transpose).
    private static let basis = simd_float4x4(columns: (
        [1, 0, 0, 0], [0, 0, -1, 0], [0, 1, 0, 0], [0, 0, 0, 1]))

    /// The entity transform that shows a printer-space model transform in the scene.
    /// The render mesh is already in scene axes, so this is basis × M × basis⁻¹.
    static func sceneTransform(_ t: ModelTransform) -> Transform {
        Transform(matrix: basis * t.matrix * basis.transpose)
    }

    /// Converts a printer-space mesh to a flat-shaded RealityKit mesh.
    static func meshResource(for mesh: Mesh) async throws -> MeshResource {
        let normals = mesh.faceNormals()
        var positions = [SIMD3<Float>]()
        var vnormals = [SIMD3<Float>]()
        positions.reserveCapacity(mesh.vertices.count)
        vnormals.reserveCapacity(mesh.vertices.count)
        for (i, v) in mesh.vertices.enumerated() {
            positions.append(scenePoint(v))
            vnormals.append(scenePoint(normals[i / 3]))
        }
        var d = MeshDescriptor(name: "model")
        d.positions = MeshBuffers.Positions(positions)
        d.normals = MeshBuffers.Normals(vnormals)
        d.primitives = .triangles((0..<UInt32(positions.count)).map { $0 })
        return try await MeshResource(from: [d])
    }

    /// Chosen faces of a model, lifted a hair off its surface, for the red overhang layer.
    static func overlayMesh(for mesh: Mesh, triangles: [Int]) async throws -> MeshResource? {
        guard !triangles.isEmpty else { return nil }
        let normals = mesh.faceNormals()
        var positions = [SIMD3<Float>]()
        var vnormals = [SIMD3<Float>]()
        positions.reserveCapacity(triangles.count * 3)
        for t in triangles {
            let n = normals[t]
            for k in 0..<3 {
                positions.append(scenePoint(mesh.vertices[t * 3 + k] + n * 0.05))
                vnormals.append(scenePoint(n))
            }
        }
        var d = MeshDescriptor(name: "overhangs")
        d.positions = MeshBuffers.Positions(positions)
        d.normals = MeshBuffers.Normals(vnormals)
        d.primitives = .triangles((0..<UInt32(positions.count)).map { $0 })
        return try await MeshResource(from: [d])
    }

    /// Drawn through the model (no depth test), half see-through, so overhangs underneath show
    /// from any camera angle.
    static let overhangMaterial: UnlitMaterial = {
        var m = UnlitMaterial(color: NSColor(srgbRed: 0.93, green: 0.26, blue: 0.36, alpha: 1))
        m.blending = .transparent(opacity: .init(floatLiteral: 0.85))
        m.readsDepth = false
        m.writesDepth = false
        m.faceCulling = .none
        return m
    }()

    /// The static stage: plate, grid, build volume outline and lights.
    static func makeStage() -> Entity {
        let stage = Entity()
        stage.name = "stage"

        let plate = ModelEntity(mesh: .generateBox(width: Voxel.bedSize, height: 2, depth: Voxel.bedSize, cornerRadius: 1.5))
        plate.name = "plate"
        plate.position = [0, -1.05, 0]
        stage.addChild(plate)

        let grid = Entity()
        grid.name = "grid"
        let h = Voxel.halfBed
        for i in stride(from: -h, through: h, by: 10) {
            let major = Int(i.rounded()) % 50 == 0
            let w: Float = major ? 0.45 : 0.25
            let x = ModelEntity(mesh: .generateBox(width: w, height: 0.02, depth: Voxel.bedSize))
            x.position = [i, 0.01, 0]
            x.name = major ? "major" : "minor"
            let z = ModelEntity(mesh: .generateBox(width: Voxel.bedSize, height: 0.02, depth: w))
            z.position = [0, 0.01, i]
            z.name = x.name
            grid.addChild(x)
            grid.addChild(z)
        }
        stage.addChild(grid)

        // A small notch on the front edge so you always know which way the printer faces.
        let front = ModelEntity(mesh: .generateBox(width: 16, height: 0.6, depth: 2.4, cornerRadius: 0.3))
        front.name = "frontMark"
        front.position = [0, 0.05, h - 4]
        grid.addChild(front)

        let volume = Entity()
        volume.name = "volume"
        let t: Float = 0.6, H = Voxel.maxHeight
        let edges: [(SIMD3<Float>, SIMD3<Float>)] = [
            // four uprights
            ([-h, H / 2, -h], [t, H, t]), ([h, H / 2, -h], [t, H, t]),
            ([-h, H / 2, h], [t, H, t]), ([h, H / 2, h], [t, H, t]),
            // top rectangle
            ([0, H, -h], [2 * h, t, t]), ([0, H, h], [2 * h, t, t]),
            ([-h, H, 0], [t, t, 2 * h]), ([h, H, 0], [t, t, 2 * h]),
        ]
        for (pos, size) in edges {
            let e = ModelEntity(mesh: .generateBox(size: size))
            e.position = pos
            volume.addChild(e)
        }
        stage.addChild(volume)

        let key = DirectionalLight()
        key.light.intensity = 2600
        key.look(at: .zero, from: [120, 300, 220], relativeTo: nil)
        stage.addChild(key)
        let fill = DirectionalLight()
        fill.light.intensity = 900
        fill.look(at: .zero, from: [-260, 120, -120], relativeTo: nil)
        stage.addChild(fill)
        return stage
    }

    /// Recolours the stage for light or dark mode.
    static func applyColors(_ c: Theme.SceneColors, to stage: Entity) {
        func unlit(_ color: NSColor) -> UnlitMaterial { UnlitMaterial(color: color) }
        if let plate = stage.findEntity(named: "plate") as? ModelEntity {
            var m = PhysicallyBasedMaterial()
            m.baseColor = .init(tint: c.plate)
            m.roughness = .init(floatLiteral: 0.9)
            m.metallic = .init(floatLiteral: 0)
            plate.model?.materials = [m]
        }
        stage.findEntity(named: "grid")?.children.forEach { e in
            guard let me = e as? ModelEntity else { return }
            me.model?.materials = [unlit(e.name == "minor" ? c.gridMinor : c.gridMajor)]
        }
        if let mark = stage.findEntity(named: "frontMark") as? ModelEntity {
            mark.model?.materials = [unlit(NSColor(Theme.accent))]
        }
        stage.findEntity(named: "volume")?.children.forEach {
            ($0 as? ModelEntity)?.model?.materials = [unlit(c.volume)]
        }
    }

    static func modelMaterial(color: NSColor) -> PhysicallyBasedMaterial {
        var m = PhysicallyBasedMaterial()
        m.baseColor = .init(tint: color)
        m.roughness = .init(floatLiteral: 0.55)
        m.metallic = .init(floatLiteral: 0)
        m.faceCulling = .none   // open or badly wound STLs still look solid
        return m
    }
}
