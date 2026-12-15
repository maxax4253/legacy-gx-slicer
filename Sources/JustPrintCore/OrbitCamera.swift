import Foundation
import simd

public enum CameraPreset: String, CaseIterable, Identifiable, Sendable {
    case home, front, top, side
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .home: "Home View"
        case .front: "Front"
        case .top: "Top"
        case .side: "Right Side"
        }
    }
    public var shortcut: Character {
        switch self {
        case .home: "0"
        case .front: "1"
        case .top: "2"
        case .side: "3"
        }
    }
}

/// A camera that circles a target point. Scene units are millimetres, Y up,
/// and the front of the printer faces +Z (printer Y = scene -Z).
public struct OrbitCamera: Equatable, Sendable {
    public init() {}

    public var target = SIMD3<Float>(0, 55, 0)
    public var yaw: Float = 0.45          // radians, 0 = looking from the front
    public var pitch: Float = 0.42        // radians above the bed
    public var distance: Float = 480

    public static let minDistance: Float = 40
    public static let maxDistance: Float = 1500

    public var position: SIMD3<Float> {
        target + distance * SIMD3(cos(pitch) * sin(yaw), sin(pitch), cos(pitch) * cos(yaw))
    }

    public mutating func orbit(dx: Float, dy: Float) {
        yaw -= dx * 0.008
        pitch = min(max(pitch + dy * 0.008, -0.2), .pi / 2 - 0.01)
    }

    public mutating func zoom(factor: Float) {
        distance = min(max(distance * factor, Self.minDistance), Self.maxDistance)
    }

    /// Moves the target across the screen; dx/dy are in screen points.
    public mutating func pan(dx: Float, dy: Float) {
        let forward = simd_normalize(target - position)
        let right = simd_normalize(simd_cross(forward, [0, 1, 0]))
        let up = simd_cross(right, forward)
        let scale = distance * 0.0016
        target += (-dx * right + dy * up) * scale
        target = simd_clamp(target, [-200, -50, -200], [200, 250, 200])
    }

    public mutating func apply(_ preset: CameraPreset) {
        let keepTarget = SIMD3<Float>(0, target.y, 0)
        switch preset {
        case .home: self = OrbitCamera(); target.y = keepTarget.y
        case .front: yaw = 0; pitch = 0.12; target = keepTarget
        case .top: yaw = 0; pitch = .pi / 2 - 0.01; target = [0, 0, 0]
        case .side: yaw = .pi / 2; pitch = 0.12; target = keepTarget
        }
    }

    /// Aims at the middle height of a freshly loaded model.
    public mutating func frame(height: Float) {
        target = [0, min(max(height / 2, 40), 75), 0]
    }
}

/// A line from the eye through a point on screen, in scene coordinates.
public struct Ray: Sendable {
    public var origin: SIMD3<Float>
    public var direction: SIMD3<Float>
    public init(origin: SIMD3<Float>, direction: SIMD3<Float>) {
        self.origin = origin
        self.direction = simd_normalize(direction)
    }
    public func at(_ t: Float) -> SIMD3<Float> { origin + t * direction }
}

extension OrbitCamera {
    /// Vertical field of view, matching the RealityKit camera (checked against a screenshot).
    public static let fieldOfViewDegrees: Float = 35

    /// The ray through a point in a view of the given size. The point is measured from the top-left.
    public func ray(x: Float, y: Float, width: Float, height: Float) -> Ray {
        let forward = simd_normalize(target - position)
        let right = simd_normalize(simd_cross(forward, [0, 1, 0]))
        let up = simd_cross(right, forward)
        let t = tan(Self.fieldOfViewDegrees * .pi / 360)
        let nx = (2 * x / width - 1) * t * width / height
        let ny = (1 - 2 * y / height) * t
        return Ray(origin: position, direction: forward + nx * right + ny * up)
    }

    /// Where a scene point lands on screen (top-left origin), or nil if it is behind the camera.
    public func project(_ p: SIMD3<Float>, width: Float, height: Float) -> SIMD2<Float>? {
        let forward = simd_normalize(target - position)
        let right = simd_normalize(simd_cross(forward, [0, 1, 0]))
        let up = simd_cross(right, forward)
        let v = p - position
        let z = simd_dot(v, forward)
        guard z > 0 else { return nil }
        let t = tan(Self.fieldOfViewDegrees * .pi / 360)
        let nx = simd_dot(v, right) / z / (t * width / height)
        let ny = simd_dot(v, up) / z / t
        return [(nx + 1) / 2 * width, (1 - ny) / 2 * height]
    }
}

/// Scene axes (Y up, front = +Z) versus printer axes (Z up, front = −Y).
public enum SceneAxes {
    public static func scene(_ p: SIMD3<Float>) -> SIMD3<Float> { [p.x, p.z, -p.y] }
    public static func printer(_ s: SIMD3<Float>) -> SIMD3<Float> { [s.x, -s.z, s.y] }
}

extension Ray {
    public var inPrinterSpace: Ray {
        Ray(origin: SceneAxes.printer(origin), direction: SceneAxes.printer(direction))
    }

    /// Where the ray meets the horizontal plane at height z (printer space).
    public func hitPlane(z: Float) -> SIMD3<Float>? {
        guard abs(direction.z) > 1e-6 else { return nil }
        let t = (z - origin.z) / direction.z
        return t > 0 ? at(t) : nil
    }
}

extension Box {
    /// Distance along the ray to the box, or nil if it misses (slab test).
    public func hit(_ ray: Ray) -> Float? {
        var tmin: Float = 0, tmax = Float.greatestFiniteMagnitude
        for i in 0..<3 {
            if abs(ray.direction[i]) < 1e-9 {
                if ray.origin[i] < min[i] || ray.origin[i] > max[i] { return nil }
                continue
            }
            var t1 = (min[i] - ray.origin[i]) / ray.direction[i]
            var t2 = (max[i] - ray.origin[i]) / ray.direction[i]
            if t1 > t2 { swap(&t1, &t2) }
            tmin = Swift.max(tmin, t1)
            tmax = Swift.min(tmax, t2)
            if tmin > tmax { return nil }
        }
        return tmin
    }
}
