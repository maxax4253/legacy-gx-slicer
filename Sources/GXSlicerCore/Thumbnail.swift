import Foundation
import simd

/// Draws the small preview the printer shows on its screen: the model, shaded,
/// on black, seen from the front and a little above. Software rendering, so it works
/// without a window and is the same every time.
public enum Thumbnail {
    public static let modelColour = SIMD3<Float>(0.20, 0.80, 0.72)   // Legacy GX Slicer teal

    /// Returns top-down RGB bytes, `width × height × 3`.
    public static func render(_ mesh: Mesh, width: Int = GX.previewWidth, height: Int = GX.previewHeight,
                              supersample: Int = 4) -> [UInt8] {
        let W = width * supersample, H = height * supersample
        var colour = [SIMD3<Float>](repeating: .zero, count: W * H)
        var depth = [Float](repeating: .infinity, count: W * H)

        // Camera: turn 25° about Z, then tilt 25° down.
        let yaw: Float = 25 * .pi / 180, tilt: Float = 25 * .pi / 180
        let rz = simd_float3x3(simd_quatf(angle: -yaw, axis: [0, 0, 1]))
        let rx = simd_float3x3(simd_quatf(angle: -(.pi / 2 - tilt), axis: [1, 0, 0]))
        let view = rx * rz   // after this, screen x = right, y = up, z = towards viewer
        let light = simd_normalize(SIMD3<Float>(-0.4, 0.6, 1))

        let verts = mesh.vertices.map { view * $0 }
        guard let first = verts.first else { return [UInt8](repeating: 0, count: width * height * 3) }
        var lo = first, hi = first
        for v in verts { lo = simd_min(lo, v); hi = simd_max(hi, v) }
        let span = hi - lo
        let scale = 0.86 * min(Float(W) / max(span.x, 1e-3), Float(H) / max(span.y, 1e-3))
        let centre = (lo + hi) / 2

        func screen(_ v: SIMD3<Float>) -> SIMD3<Float> {
            [Float(W) / 2 + (v.x - centre.x) * scale, Float(H) / 2 - (v.y - centre.y) * scale, -v.z]
        }

        for t in 0..<(verts.count / 3) {
            let a = verts[3 * t], b = verts[3 * t + 1], c = verts[3 * t + 2]
            var n = simd_cross(b - a, c - a)
            let len = simd_length(n)
            guard len > 0 else { continue }
            n /= len
            let shade = 0.25 + 0.75 * abs(simd_dot(n, light))
            let col = modelColour * shade
            let p0 = screen(a), p1 = screen(b), p2 = screen(c)
            let minX = max(Int(min(p0.x, p1.x, p2.x)), 0), maxX = min(Int(max(p0.x, p1.x, p2.x)) + 1, W - 1)
            let minY = max(Int(min(p0.y, p1.y, p2.y)), 0), maxY = min(Int(max(p0.y, p1.y, p2.y)) + 1, H - 1)
            guard minX <= maxX, minY <= maxY else { continue }
            let area = (p1.x - p0.x) * (p2.y - p0.y) - (p1.y - p0.y) * (p2.x - p0.x)
            guard abs(area) > 1e-9 else { continue }
            for y in minY...maxY {
                for x in minX...maxX {
                    let px = Float(x) + 0.5, py = Float(y) + 0.5
                    let w0 = ((p1.x - px) * (p2.y - py) - (p1.y - py) * (p2.x - px)) / area
                    let w1 = ((p2.x - px) * (p0.y - py) - (p2.y - py) * (p0.x - px)) / area
                    let w2 = 1 - w0 - w1
                    guard w0 >= 0, w1 >= 0, w2 >= 0 else { continue }
                    let z = w0 * p0.z + w1 * p1.z + w2 * p2.z
                    let i = y * W + x
                    if z < depth[i] {
                        depth[i] = z
                        colour[i] = col
                    }
                }
            }
        }

        var out = [UInt8](repeating: 0, count: width * height * 3)
        let samples = Float(supersample * supersample)
        for y in 0..<height {
            for x in 0..<width {
                var sum = SIMD3<Float>.zero
                for sy in 0..<supersample {
                    for sx in 0..<supersample {
                        sum += colour[(y * supersample + sy) * W + x * supersample + sx]
                    }
                }
                let c = simd_clamp(sum / samples, .zero, SIMD3(repeating: 1)) * 255
                let i = (y * width + x) * 3
                out[i] = UInt8(c.x.rounded()); out[i + 1] = UInt8(c.y.rounded()); out[i + 2] = UInt8(c.z.rounded())
            }
        }
        return out
    }
}
