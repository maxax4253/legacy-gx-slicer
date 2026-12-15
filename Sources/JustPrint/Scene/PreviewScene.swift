import AppKit
import JustPrintCore
import RealityKit

/// The sliced toolpath in 3D. Built once per slice, layer by layer in the background; the layer
/// slider and legend then only switch entities on and off.
@MainActor
final class PreviewScene {
    let root = Entity()
    private var layers: [Entity] = []            // children: one ModelEntity per kind
    private var task: Task<Void, Never>?
    private(set) var sliceID: UUID?
    private var view = (shown: Int.max, hidden: Set<Toolpath.Kind>(), single: false)

    /// 0...1 while building, nil when done.
    var onProgress: ((Double?) -> Void)?
    /// The top Z of each layer and the line types present, once the file is read.
    var onLayers: (([Float], Set<Toolpath.Kind>) -> Void)?

    init() {
        root.name = "preview"   // positions are converted to scene axes when the meshes are made
    }

    static func color(_ k: Toolpath.Kind) -> NSColor {
        switch k {
        case .outerWall: NSColor(srgbRed: 0.91, green: 0.35, blue: 0.29, alpha: 1)
        case .innerWall: NSColor(srgbRed: 0.36, green: 0.75, blue: 0.42, alpha: 1)
        case .skin: NSColor(srgbRed: 0.95, green: 0.76, blue: 0.31, alpha: 1)
        case .infill: NSColor(srgbRed: 0.91, green: 0.60, blue: 0.29, alpha: 1)
        case .support: NSColor(srgbRed: 0.29, green: 0.64, blue: 0.91, alpha: 1)
        case .supportInterface: NSColor(srgbRed: 0.56, green: 0.49, blue: 0.91, alpha: 1)
        case .adhesion: NSColor(srgbRed: 0.60, green: 0.65, blue: 0.69, alpha: 1)
        case .travel: NSColor(srgbRed: 0.75, green: 0.78, blue: 0.82, alpha: 1)
        }
    }

    private static let materials: [Toolpath.Kind: RealityKit.Material] = {
        var out: [Toolpath.Kind: RealityKit.Material] = [:]
        for k in Toolpath.Kind.allCases {
            if k == .travel {
                out[k] = UnlitMaterial(color: color(k).withAlphaComponent(0.7))
            } else {
                var m = PhysicallyBasedMaterial()
                m.baseColor = .init(tint: color(k))
                m.roughness = .init(floatLiteral: 0.6)
                m.metallic = .init(floatLiteral: 0)
                m.faceCulling = .none
                out[k] = m
            }
        }
        return out
    }()

    /// Starts building the preview for a slice (does nothing if it's already that slice).
    func load(_ gx: Data, sliceID: UUID) {
        guard sliceID != self.sliceID else { return }
        task?.cancel()
        root.children.removeAll()
        layers = []
        self.sliceID = sliceID
        onProgress?(0)
        task = Task { [weak self] in
            guard let toolpath = await Task.detached(priority: .userInitiated, operation: { try? Toolpath.parse(gx: gx) }).value
            else { self?.onProgress?(nil); return }
            guard let self, !Task.isCancelled else { return }
            self.onLayers?(toolpath.layers.map(\.z), Set(toolpath.layers.flatMap { $0.segments.map(\.kind) }))
            let total = toolpath.layers.count
            var i = 0
            while i < total {
                let chunk = Array(toolpath.layers[i..<min(i + 40, total)])
                let geometry = await Task.detached(priority: .userInitiated) { chunk.map { ToolpathMesh.build($0) } }.value
                guard !Task.isCancelled else { return }
                // Each mesh takes about a frame to be accepted, so make a whole chunk's at once.
                var jobs: [(layer: Int, kind: Toolpath.Kind, task: Task<MeshResource?, Never>)] = []
                for (li, g) in geometry.enumerated() {
                    for (kind, geo) in g {
                        jobs.append((li, kind, Task { @MainActor in try? await Self.mesh(geo) }))
                    }
                }
                var made: [Int: [(Toolpath.Kind, MeshResource)]] = [:]
                for job in jobs {
                    if let mesh = await job.task.value { made[job.layer, default: []].append((job.kind, mesh)) }
                }
                guard !Task.isCancelled else { return }
                for li in geometry.indices {
                    let layer = Entity()
                    for (kind, mesh) in (made[li] ?? []).sorted(by: { $0.0.rawValue < $1.0.rawValue }) {
                        let e = ModelEntity(mesh: mesh, materials: [Self.materials[kind]!])
                        e.name = "\(kind.rawValue)"
                        layer.addChild(e)
                    }
                    self.layers.append(layer)
                    self.root.addChild(layer)
                    self.apply(layer, index: self.layers.count - 1)
                }
                i += chunk.count
                self.onProgress?(Double(i) / Double(max(total, 1)))
            }
            self.onProgress?(nil)
        }
    }

    func clear() {
        task?.cancel()
        root.children.removeAll()
        layers = []
        sliceID = nil
    }

    /// Shows layers 0...shown (only `shown` when single), without the hidden kinds.
    func show(upTo shown: Int, hidden: Set<Toolpath.Kind>, single: Bool) {
        guard view.shown != shown || view.hidden != hidden || view.single != single else { return }
        view = (shown, hidden, single)
        for (i, layer) in layers.enumerated() { apply(layer, index: i) }
    }

    private func apply(_ layer: Entity, index i: Int) {
        layer.isEnabled = view.single ? i == view.shown : i <= view.shown
        guard layer.isEnabled else { return }
        for child in layer.children {
            if let raw = Int(child.name), let k = Toolpath.Kind(rawValue: raw) {
                child.isEnabled = !view.hidden.contains(k)
            }
        }
    }

    /// Copies the geometry straight into a LowLevelMesh buffer (scene axes), which is far
    /// quicker than MeshDescriptor for hundreds of meshes.
    private static func mesh(_ g: ToolpathGeometry) async throws -> MeshResource {
        var d = LowLevelMesh.Descriptor()
        d.vertexAttributes = [
            .init(semantic: .position, format: .float3, offset: 0),
            .init(semantic: .normal, format: .float3, offset: 12),
        ]
        d.vertexLayouts = [.init(bufferIndex: 0, bufferStride: 24)]
        d.vertexCapacity = g.positions.count
        d.indexCapacity = g.indices.count
        d.indexType = .uint32
        let mesh = try LowLevelMesh(descriptor: d)
        var lo = SIMD3<Float>(repeating: .infinity), hi = SIMD3<Float>(repeating: -.infinity)
        mesh.withUnsafeMutableBytes(bufferIndex: 0) { raw in
            let f = raw.bindMemory(to: Float.self)
            for i in g.positions.indices {
                let p = BedScene.scenePoint(g.positions[i]), n = BedScene.scenePoint(g.normals[i])
                lo = simd_min(lo, p); hi = simd_max(hi, p)
                f[i * 6] = p.x; f[i * 6 + 1] = p.y; f[i * 6 + 2] = p.z
                f[i * 6 + 3] = n.x; f[i * 6 + 4] = n.y; f[i * 6 + 5] = n.z
            }
        }
        mesh.withUnsafeMutableIndices { raw in
            let ix = raw.bindMemory(to: UInt32.self)
            for (i, v) in g.indices.enumerated() { ix[i] = v }
        }
        mesh.parts.replaceAll([LowLevelMesh.Part(indexCount: g.indices.count, topology: .triangle,
                                                 bounds: BoundingBox(min: lo, max: hi))])
        return try await MeshResource(from: mesh)
    }
}
