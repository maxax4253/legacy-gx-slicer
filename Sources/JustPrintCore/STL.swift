import Foundation
import simd

public enum STLError: Error, LocalizedError, Equatable {
    case empty
    case truncated
    case notSTL
    case noTriangles
    case badNumber(line: Int)

    public var errorDescription: String? {
        switch self {
        case .empty: return "The file is empty."
        case .truncated: return "The STL file is cut short. It may not have finished downloading."
        case .notSTL: return "This doesn't look like an STL file."
        case .noTriangles: return "The STL file has no triangles in it."
        case .badNumber(let line): return "The STL file has an unreadable number on line \(line)."
        }
    }
}

/// Reads binary and ASCII STL files.
public enum STL {
    public static func read(url: URL) throws -> Mesh {
        try read(data: Data(contentsOf: url, options: .mappedIfSafe))
    }

    public static func read(data: Data) throws -> Mesh {
        guard !data.isEmpty else { throw STLError.empty }
        // Some binary files also start with "solid", so trust the size first:
        // a binary STL is exactly 84 bytes plus 50 per triangle.
        if data.count >= 84 {
            let n = data.withUnsafeBytes { Int($0.loadUnaligned(fromByteOffset: 80, as: UInt32.self).littleEndian) }
            if 84 + 50 * n == data.count { return try binary(data, count: n) }
        }
        let head = String(decoding: data.prefix(512), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if head.lowercased().hasPrefix("solid") && head.lowercased().contains("facet") {
            return try ascii(data)
        }
        if data.count >= 84 { throw STLError.truncated }
        throw STLError.notSTL
    }

    static func binary(_ data: Data, count n: Int) throws -> Mesh {
        guard n > 0 else { throw STLError.noTriangles }
        var verts = [SIMD3<Float>]()
        verts.reserveCapacity(n * 3)
        data.withUnsafeBytes { raw in
            for t in 0..<n {
                let base = 84 + 50 * t + 12   // skip the stored normal
                for v in 0..<3 {
                    let o = base + 12 * v
                    let x = Float(bitPattern: raw.loadUnaligned(fromByteOffset: o, as: UInt32.self).littleEndian)
                    let y = Float(bitPattern: raw.loadUnaligned(fromByteOffset: o + 4, as: UInt32.self).littleEndian)
                    let z = Float(bitPattern: raw.loadUnaligned(fromByteOffset: o + 8, as: UInt32.self).littleEndian)
                    verts.append(SIMD3(x, y, z))
                }
            }
        }
        return try checked(verts)
    }

    static func ascii(_ data: Data) throws -> Mesh {
        var verts = [SIMD3<Float>]()
        var lineNo = 0
        for line in String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline) {
            lineNo += 1
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.first?.lowercased() == "vertex" else { continue }
            guard parts.count >= 4, let x = Float(parts[1]), let y = Float(parts[2]), let z = Float(parts[3]) else {
                throw STLError.badNumber(line: lineNo)
            }
            verts.append(SIMD3(x, y, z))
        }
        guard verts.count % 3 == 0 else { throw STLError.truncated }
        guard !verts.isEmpty else { throw STLError.noTriangles }
        return try checked(verts)
    }

    private static func checked(_ verts: [SIMD3<Float>]) throws -> Mesh {
        for v in verts where !(v.x.isFinite && v.y.isFinite && v.z.isFinite) {
            throw STLError.notSTL
        }
        return Mesh(vertices: verts)
    }
}
