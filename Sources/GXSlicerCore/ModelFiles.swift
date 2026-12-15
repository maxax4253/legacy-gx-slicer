import Compression
import Foundation
import simd

/// One object read from a model file, in printer millimetres, positioned as the file placed it.
public struct ModelPart: Sendable {
    public var name: String
    public var mesh: Mesh
}

public enum ModelFileError: Error, LocalizedError, Equatable {
    case unsupported(String)
    case notAZip
    case zip(String)
    case missingModel
    case badModel(String)
    case empty

    public var errorDescription: String? {
        switch self {
        case .unsupported(let ext): "Legacy GX Slicer opens STL, OBJ and 3MF files, not .\(ext)."
        case .notAZip: "This 3MF file is damaged (it isn't a valid archive)."
        case .zip(let s): "This 3MF file couldn't be unpacked: \(s)."
        case .missingModel: "This 3MF file has no 3D model inside."
        case .badModel(let s): "The model data is damaged: \(s)."
        case .empty: "The file contains no triangles."
        }
    }
}

/// Reads STL, OBJ and 3MF files.
public enum ModelFiles {
    public static let extensions = ["stl", "obj", "3mf"]

    public static func read(url: URL) throws -> [ModelPart] {
        let ext = url.pathExtension.lowercased()
        let name = url.deletingPathExtension().lastPathComponent
        let parts: [ModelPart]
        switch ext {
        case "stl": parts = [ModelPart(name: name, mesh: try STL.read(url: url))]
        case "obj": parts = [ModelPart(name: name, mesh: try OBJ.read(Data(contentsOf: url)))]
        case "3mf": parts = try ThreeMF.read(Data(contentsOf: url), fallbackName: name)
        default: throw ModelFileError.unsupported(ext)
        }
        try checkFinite(parts)
        return parts
    }

    /// Coordinates like NaN or infinity (from a broken exporter) would wreck placement and slicing.
    static func checkFinite(_ parts: [ModelPart]) throws {
        for p in parts {
            for v in p.mesh.vertices where !(v.x.isFinite && v.y.isFinite && v.z.isFinite) {
                throw ModelFileError.badModel("“\(p.name)” has a corner at an impossible position")
            }
        }
    }
}

// MARK: - OBJ

/// Wavefront OBJ: `v x y z` vertices and `f a b c …` faces (polygons are fanned into triangles).
/// Units aren't stored in OBJ; like other slicers, Legacy GX Slicer takes them as millimetres.
public enum OBJ {
    public static func read(_ data: Data) throws -> Mesh {
        var positions = [SIMD3<Float>]()
        var tris = [SIMD3<Float>]()
        var lineNo = 0
        for raw in data.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: true) {
            lineNo += 1
            guard raw.count >= 2 else { continue }
            let first = raw[raw.startIndex], second = raw[raw.startIndex + 1]
            let isVertex = first == UInt8(ascii: "v") && (second == 32 || second == 9)
            let isFace = first == UInt8(ascii: "f") && (second == 32 || second == 9)
            guard isVertex || isFace else { continue }
            let fields = String(decoding: raw.dropFirst(2), as: UTF8.self)
                .split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\r" })
            if isVertex {
                guard fields.count >= 3, let x = Float(fields[0]), let y = Float(fields[1]), let z = Float(fields[2]) else {
                    throw ModelFileError.badModel("vertex on line \(lineNo)")
                }
                positions.append([x, y, z])
            } else {
                var idx = [Int]()
                for f in fields {
                    // "7", "7/2", "7//3", "7/2/3"; negative counts back from the latest vertex.
                    guard let i = Int(f.split(separator: "/", omittingEmptySubsequences: false)[0]) else {
                        throw ModelFileError.badModel("face on line \(lineNo)")
                    }
                    let resolved = i < 0 ? positions.count + i : i - 1
                    guard positions.indices.contains(resolved) else { throw ModelFileError.badModel("face on line \(lineNo) uses a missing vertex") }
                    idx.append(resolved)
                }
                guard idx.count >= 3 else { continue }
                for k in 1..<(idx.count - 1) {
                    tris += [positions[idx[0]], positions[idx[k]], positions[idx[k + 1]]]
                }
            }
        }
        guard !tris.isEmpty else { throw ModelFileError.empty }
        return Mesh(vertices: tris)
    }
}

// MARK: - 3MF

/// 3MF: a zip holding XML. Reads every build item (with its transform, following components,
/// including those stored in other model files as Bambu Studio and PrusaSlicer write them).
public enum ThreeMF {
    public static func read(_ data: Data, fallbackName: String) throws -> [ModelPart] {
        let zip = try ZipArchive(data)
        var rootPath = "3D/3dmodel.model"
        if let rels = try? zip.file("_rels/.rels"), let target = startPart(rels) { rootPath = target }
        let doc = try ModelDoc.load(path: rootPath, zip: zip)
        var parts = [ModelPart]()
        for (n, item) in doc.items.enumerated() {
            var verts = [SIMD3<Float>]()
            try doc.collect(object: item.objectID, path: item.path ?? doc.path, transform: item.transform,
                            zip: zip, into: &verts, depth: 0)
            guard !verts.isEmpty else { continue }
            let name = doc.names[item.objectID].flatMap { $0.isEmpty ? nil : $0 }
                ?? (doc.items.count > 1 ? "\(fallbackName) \(n + 1)" : fallbackName)
            parts.append(ModelPart(name: name, mesh: Mesh(vertices: verts.map { $0 * doc.unitScale })))
        }
        guard !parts.isEmpty else { throw ModelFileError.empty }
        return parts
    }

    static func startPart(_ rels: Data) -> String? {
        let s = String(decoding: rels, as: UTF8.self)
        guard let r = s.range(of: #"Target="([^"]+)"[^>]*Type="[^"]*3dmodel""#, options: .regularExpression)
                ?? s.range(of: #"Type="[^"]*3dmodel"[^>]*Target="([^"]+)""#, options: .regularExpression) else { return nil }
        let tag = String(s[r])
        guard let t = tag.range(of: #"Target="[^"]+""#, options: .regularExpression) else { return nil }
        var path = String(tag[t].dropFirst(8).dropLast())
        if path.hasPrefix("/") { path.removeFirst() }
        return path
    }

    /// 3MF transforms: "m00 m01 m02 m10 m11 m12 m20 m21 m22 m30 m31 m32", applied to row vectors.
    static func matrix(_ s: String?) -> simd_float4x4 {
        guard let s else { return matrix_identity_float4x4 }
        let v = s.split(separator: " ").compactMap { Float($0) }
        guard v.count == 12 else { return matrix_identity_float4x4 }
        return simd_float4x4(columns: (SIMD4(v[0], v[1], v[2], 0), SIMD4(v[3], v[4], v[5], 0),
                                       SIMD4(v[6], v[7], v[8], 0), SIMD4(v[9], v[10], v[11], 1)))
    }

    final class ModelDoc {
        struct Item { var objectID: String; var transform: simd_float4x4; var path: String? }
        struct Component { var objectID: String; var transform: simd_float4x4; var path: String? }
        struct Object { var vertices: [SIMD3<Float>] = []; var triangles: [SIMD3<Int>] = []; var components: [Component] = [] }

        let path: String
        var unitScale: Float = 1
        var objects: [String: Object] = [:]
        var names: [String: String] = [:]
        var items: [Item] = []
        private var others: [String: ModelDoc] = [:]

        init(path: String) { self.path = path }

        static func load(path: String, zip: ZipArchive) throws -> ModelDoc {
            guard let data = try? zip.file(path) else { throw ModelFileError.missingModel }
            let doc = ModelDoc(path: path)
            let parser = XMLParser(data: data)
            let reader = Reader(doc: doc)
            parser.delegate = reader
            guard parser.parse() else {
                throw ModelFileError.badModel(parser.parserError?.localizedDescription ?? "unreadable XML")
            }
            if let e = reader.error { throw e }
            return doc
        }

        func collect(object id: String, path: String, transform: simd_float4x4, zip: ZipArchive,
                     into out: inout [SIMD3<Float>], depth: Int) throws {
            guard depth < 16 else { throw ModelFileError.badModel("components nest too deeply") }
            let doc: ModelDoc
            let normal = path.hasPrefix("/") ? String(path.dropFirst()) : path
            if normal == self.path {
                doc = self
            } else if let d = others[normal] {
                doc = d
            } else {
                doc = try ModelDoc.load(path: normal, zip: zip)
                others[normal] = doc
            }
            guard let obj = doc.objects[id] else { throw ModelFileError.badModel("missing object \(id)") }
            for t in obj.triangles {
                for i in [t.x, t.y, t.z] {
                    guard obj.vertices.indices.contains(i) else { throw ModelFileError.badModel("triangle uses a missing vertex") }
                    let p = transform * SIMD4(obj.vertices[i], 1)
                    out.append([p.x, p.y, p.z])
                }
            }
            for c in obj.components {
                try doc.collect(object: c.objectID, path: c.path ?? doc.path, transform: transform * c.transform,
                                zip: zip, into: &out, depth: depth + 1)
            }
        }
    }

    final class Reader: NSObject, XMLParserDelegate {
        let doc: ModelDoc
        var current: String?
        var object = ModelDoc.Object()
        var error: ModelFileError?

        init(doc: ModelDoc) { self.doc = doc }

        func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?,
                    qualifiedName: String?, attributes a: [String: String] = [:]) {
            let name = element.split(separator: ":").last.map(String.init) ?? element
            switch name {
            case "model":
                switch a["unit"]?.lowercased() ?? "millimeter" {
                case "micron": doc.unitScale = 0.001
                case "centimeter": doc.unitScale = 10
                case "inch": doc.unitScale = 25.4
                case "foot": doc.unitScale = 304.8
                case "meter": doc.unitScale = 1000
                default: doc.unitScale = 1
                }
            case "object":
                current = a["id"]
                object = ModelDoc.Object()
                if let id = a["id"] { doc.names[id] = a["name"] }
            case "vertex":
                guard let x = a["x"].flatMap(Float.init), let y = a["y"].flatMap(Float.init), let z = a["z"].flatMap(Float.init) else {
                    error = .badModel("vertex"); parser.abortParsing(); return
                }
                object.vertices.append([x, y, z])
            case "triangle":
                guard let v1 = a["v1"].flatMap(Int.init), let v2 = a["v2"].flatMap(Int.init), let v3 = a["v3"].flatMap(Int.init) else {
                    error = .badModel("triangle"); parser.abortParsing(); return
                }
                object.triangles.append([v1, v2, v3])
            case "component":
                guard let id = a["objectid"] else { return }
                object.components.append(.init(objectID: id, transform: ThreeMF.matrix(a["transform"]),
                                               path: pathAttribute(a)))
            case "item":
                guard let id = a["objectid"] else { return }
                doc.items.append(.init(objectID: id, transform: ThreeMF.matrix(a["transform"]), path: pathAttribute(a)))
            default: break
            }
        }

        func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
            let name = element.split(separator: ":").last.map(String.init) ?? element
            if name == "object", let id = current {
                doc.objects[id] = object
                current = nil
            }
        }

        private func pathAttribute(_ a: [String: String]) -> String? {
            a.first(where: { $0.key == "path" || $0.key.hasSuffix(":path") })?.value
        }
    }
}

// MARK: - Zip

/// A minimal zip reader (stored and deflated entries), enough for 3MF.
public struct ZipArchive {
    struct Entry { var method: UInt16; var compressed: Int; var size: Int; var localOffset: Int }
    let data: Data
    let entries: [String: Entry]

    public init(_ data: Data) throws {
        self.data = data
        let bytes = [UInt8](data)
        func u16(_ o: Int) -> Int { Int(bytes[o]) | Int(bytes[o + 1]) << 8 }
        func u32(_ o: Int) -> Int { u16(o) | u16(o + 2) << 16 }
        guard bytes.count >= 22 else { throw ModelFileError.notAZip }
        // End of central directory: search back over a possible comment.
        var eocd = -1
        var i = bytes.count - 22
        while i >= max(0, bytes.count - 22 - 65_535) {
            if bytes[i] == 0x50, bytes[i + 1] == 0x4b, bytes[i + 2] == 5, bytes[i + 3] == 6 { eocd = i; break }
            i -= 1
        }
        guard eocd >= 0 else { throw ModelFileError.notAZip }
        let count = u16(eocd + 10)
        var p = u32(eocd + 16)
        guard p != 0xFFFF_FFFF else { throw ModelFileError.zip("ZIP64 archives aren't supported") }
        var entries = [String: Entry]()
        for _ in 0..<count {
            guard p + 46 <= bytes.count, u32(p) == 0x0201_4b50 else { throw ModelFileError.zip("bad directory") }
            let nameLen = u16(p + 28), extra = u16(p + 30), comment = u16(p + 32)
            guard p + 46 + nameLen <= bytes.count else { throw ModelFileError.zip("bad directory") }
            let name = String(decoding: bytes[(p + 46)..<(p + 46 + nameLen)], as: UTF8.self)
            entries[name] = Entry(method: UInt16(u16(p + 10)), compressed: u32(p + 20), size: u32(p + 24), localOffset: u32(p + 42))
            p += 46 + nameLen + extra + comment
        }
        self.entries = entries
    }

    public var names: [String] { Array(entries.keys) }

    /// A file's contents. Names are matched without regard to case or a leading slash.
    public func file(_ name: String) throws -> Data {
        let want = name.hasPrefix("/") ? String(name.dropFirst()) : name
        guard let e = entries[want] ?? entries.first(where: { $0.key.lowercased() == want.lowercased() })?.value else {
            throw ModelFileError.zip("\(want) not found")
        }
        let o = e.localOffset
        guard o + 30 <= data.count else { throw ModelFileError.zip("bad entry") }
        let h = data.subdata(in: o..<(o + 30))
        let nameLen = Int(h[26]) | Int(h[27]) << 8, extra = Int(h[28]) | Int(h[29]) << 8
        let start = o + 30 + nameLen + extra
        guard start + e.compressed <= data.count else { throw ModelFileError.zip("truncated") }
        let body = data.subdata(in: start..<(start + e.compressed))
        switch e.method {
        case 0: return body
        case 8:
            guard e.size > 0 else { return Data() }
            var out = Data(count: e.size)
            let n = out.withUnsafeMutableBytes { dst in
                body.withUnsafeBytes { src in
                    compression_decode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, e.size,
                                              src.bindMemory(to: UInt8.self).baseAddress!, body.count,
                                              nil, COMPRESSION_ZLIB)
                }
            }
            guard n == e.size else { throw ModelFileError.zip("couldn't decompress \(want)") }
            return out
        default: throw ModelFileError.zip("compression method \(e.method) isn't supported")
        }
    }
}
