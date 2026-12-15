import Foundation
import simd
import Testing
@testable import JustPrintCore

private let W: Float = 1280, H: Float = 820

@Test func centreRayHitsTarget() {
    let cam = OrbitCamera()
    let r = cam.ray(x: W / 2, y: H / 2, width: W, height: H)
    let expected = simd_normalize(cam.target - cam.position)
    #expect(simd_length(r.direction - expected) < 1e-5)
}

/// Pixel positions of the bed corners measured in a real screenshot of the app (home view, 1280 × 820).
@Test func projectionMatchesScreenshot() {
    let cam = OrbitCamera()
    let frontLeft = cam.project(SceneAxes.scene([-75, -75, 0]), width: W, height: H)!
    let frontRight = cam.project(SceneAxes.scene([75, -75, 0]), width: W, height: H)!
    #expect(simd_length(frontLeft - [363, 588]) < 4)
    #expect(simd_length(frontRight - [750, 697]) < 4)
}

@Test func clickOnBedCornerLandsOnCorner() {
    let cam = OrbitCamera()
    let corner = SIMD3<Float>(75, 75, 0)
    let px = cam.project(SceneAxes.scene(corner), width: W, height: H)!
    let hit = cam.ray(x: px.x, y: px.y, width: W, height: H).inPrinterSpace.hitPlane(z: 0)!
    #expect(simd_length(hit - corner) < 0.01)
}

@Test func rayHitsModelBox() {
    let cam = OrbitCamera()
    let box = Box(min: [-10, -10, 0], max: [10, 10, 20])
    let px = cam.project(SceneAxes.scene([0, 0, 10]), width: W, height: H)!
    #expect(box.hit(cam.ray(x: px.x, y: px.y, width: W, height: H).inPrinterSpace) != nil)
    #expect(box.hit(cam.ray(x: 5, y: 5, width: W, height: H).inPrinterSpace) == nil)
}
