import XCTest
import simd
@testable import RawScan

final class CoverageGuideTests: XCTestCase {
    private let wall = SIMD3<Float>(0, 0, -2)
    private let normal = SIMD3<Float>(0, 0, 1)
    private let right = SIMD3<Float>(1, 0, 0)

    // A small wall patch, with a matching depth sample even when the camera pans.
    private func view(x: Float = 0, yaw: Float = 0, confidence: UInt8 = 2) -> CoveragePhoto.View {
        var pose = simd_float4x4(simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0)))
        pose.columns.3.x = x
        let depth = -(pose.inverse * SIMD4<Float>(wall, 1)).z
        let samples = [Float](repeating: depth, count: 100)
        let k = simd_float3x3(columns: (SIMD3(80, 0, 0), SIMD3(0, 80, 0), SIMD3(50, 50, 1)))
        let photo = CoveragePhoto(cameraTransform: pose, intrinsics: k, imageWidth: 100, imageHeight: 100,
                                  depth: samples.withUnsafeBytes { Data($0) },
                                  confidence: Data(repeating: confidence, count: 100),
                                  depthWidth: 10, depthHeight: 10, reliableTracking: true)
        return photo.view(center: wall, normal: normal, a: SIMD3(-0.1, -0.05, -2),
                          b: SIMD3(0.1, -0.05, -2), c: SIMD3(0, 0.1, -2))
    }

    func testPanAddsNoParallaxAndGuideFollowsScreenDirection() {
        var evidence = CoverageEvidence()
        evidence.record(view())
        let panned = view(yaw: .pi / 12)
        guard case .supported = panned else { return XCTFail("Panned wall must still pass depth checks") }
        evidence.record(panned)
        func guide(_ x: Float, flipped: Bool = false) -> CoverageGuide {
            evidence.guide(center: wall, normal: normal, camera: SIMD3(x, 0, 0),
                           screenRight: flipped ? -right : right)
        }
        // 2 m × tan(8°) = 28.1 cm. Round up, including the final fraction of a centimetre.
        XCTAssertEqual(guide(0), .move(.either, centimetres: 29))
        XCTAssertEqual(guide(0.25), .move(.right, centimetres: 4))
        XCTAssertEqual(guide(-0.25), .move(.left, centimetres: 4))
        XCTAssertEqual(guide(0.25, flipped: true), .move(.left, centimetres: 4))
        XCTAssertEqual(guide(0.28), .move(.right, centimetres: 1))
    }

    func testReadyRequiresAnotherVerifiedPhotoToTurnGreen() {
        var evidence = CoverageEvidence()
        let camera = SIMD3<Float>(0.29, 0, 0)
        func guide() -> CoverageGuide {
            evidence.guide(center: wall, normal: normal, camera: camera, screenRight: right)
        }
        XCTAssertEqual(guide(), .firstPhoto)
        evidence.record(view(confidence: 0))
        XCTAssertEqual(guide(), .unverified)
        evidence.record(view())
        XCTAssertEqual(guide(), .ready)
        evidence.record(view(x: camera.x, confidence: 0))
        XCTAssertEqual(guide(), .ready)
        XCTAssertEqual(evidence.level, .uncertain)
        evidence.record(view(x: camera.x))
        XCTAssertEqual(guide(), .confirmed)
    }

    func testRangeAndIncidenceTakePriorityOverSidewaysAdvice() {
        var evidence = CoverageEvidence()
        evidence.record(view())
        XCTAssertEqual(evidence.guide(center: wall, normal: normal, camera: wall,
                                      screenRight: right), .findingMesh)
        XCTAssertEqual(evidence.guide(center: wall, normal: normal, camera: SIMD3(0, 0, 3),
                                      screenRight: right), .moveCloser)
        XCTAssertEqual(evidence.guide(center: wall, normal: right, camera: .zero,
                                      screenRight: right), .faceSurface)
    }

    func testRayPicksNearestFaceRegardlessOfWindingAndRespectsCloserAnchor() throws {
        let surface = CoverageSurface(
            positions: [SIMD3(-1, -1, -2), SIMD3(1, -1, -2), SIMD3(0, 2, -2),
                        SIMD3(-1, -1, -1), SIMD3(1, -1, -1), SIMD3(0, 2, -1)],
            normals: Array(repeating: normal, count: 6), indices: [0, 1, 2, 5, 4, 3])
        let ray = CoverageRay(origin: .zero, direction: -normal, screenRight: right)
        let hit = try XCTUnwrap(surface.hit(ray, before: .infinity))
        XCTAssertEqual(hit.face, 1)
        XCTAssertEqual(hit.distance, 1, accuracy: 1e-5)
        XCTAssertEqual(try XCTUnwrap(surface.triangle(hit.face)).center, SIMD3(0, 0, -1))
        XCTAssertNil(surface.hit(ray, before: 0.9))
    }

    func testAxisParallelRaysMissOutsideBoundsAndInsideEmptyPartOfBounds() {
        let surface = CoverageSurface(positions: [SIMD3(-1, -1, -2), SIMD3(1, -1, -2), SIMD3(0, 1, -2)],
                                      normals: Array(repeating: normal, count: 3), indices: [0, 1, 2])
        let origins: [SIMD3<Float>] = [SIMD3(2, 0, 0), SIMD3(0.9, 0.9, 0), SIMD3(0, 0, -3)]
        for origin in origins {
            let ray = CoverageRay(origin: origin, direction: -normal, screenRight: right)
            XCTAssertNil(surface.hit(ray, before: .infinity))
        }
    }

    func testOneExtraShotAtThresholdHonoursTimeMotionAndManualMode() {
        var gate = SecondAngleGate()
        let position = SIMD3<Float>(0.29, 0, 0)
        func shouldShoot(_ rate: PhotoRate, elapsed: TimeInterval = 2, steady: Bool = true) -> Bool {
            rate.shouldCapture(elapsed: elapsed, distance: 0.02, turn: 0, steady: steady,
                               secondAngleReady: gate.ready(at: position))
        }
        XCTAssertFalse(shouldShoot(.normal))
        XCTAssertEqual(gate.update(.ready, at: position), .ready)
        XCTAssertFalse(shouldShoot(.manual))
        XCTAssertFalse(shouldShoot(.normal, elapsed: 0.79))
        XCTAssertFalse(shouldShoot(.normal, steady: false))
        XCTAssertTrue(shouldShoot(.few))
        XCTAssertTrue(shouldShoot(.normal))
        XCTAssertFalse(gate.ready(at: .zero))
        gate.requested(at: position)
        XCTAssertFalse(shouldShoot(.normal))
        XCTAssertEqual(gate.update(.ready, at: position), .unverified)
        XCTAssertFalse(shouldShoot(.normal))
        let later = SIMD3<Float>(0.35, 0, 0)
        XCTAssertEqual(gate.update(.ready, at: later), .ready)
        XCTAssertTrue(gate.ready(at: later))
        XCTAssertEqual(gate.update(.confirmed, at: later), .confirmed)
        XCTAssertFalse(gate.ready(at: later))
    }

    func testEstimateUsesBestVerifiedAngleAndActualRange() {
        var evidence = CoverageEvidence()
        evidence.record(.supported(normal))
        let halfMetre = SIMD3<Float>(0, 0, -0.5)
        XCTAssertEqual(evidence.guide(center: halfMetre, normal: normal, camera: .zero,
                                      screenRight: right), .move(.either, centimetres: 8))
        // 4.951 m would be just within range after an exact step, but not after 70 cm.
        XCTAssertEqual(evidence.guide(center: SIMD3(0, 0, -4.951), normal: normal, camera: .zero,
                                      screenRight: right), .moveCloser)
        // A previous camera to the left gives a shorter move to the right than the first photo.
        evidence.record(.supported(simd_normalize(SIMD3<Float>(-0.15, 0, 2))))
        XCTAssertEqual(evidence.guide(center: wall, normal: normal, camera: .zero,
                                      screenRight: right), .move(.right, centimetres: 13))
        XCTAssertEqual(evidence.guide(center: SIMD3(0, 0, -4.999), normal: normal, camera: .zero,
                                      screenRight: right), .moveCloser)
    }

    func testFrustumCullingCannotDropAnAnchorThatSurroundsTheView() {
        let k = simd_float3x3(columns: (SIMD3(80, 0, 0), SIMD3(0, 80, 0), SIMD3(50, 50, 1)))
        let photo = CoveragePhoto(cameraTransform: matrix_identity_float4x4, intrinsics: k,
                                  imageWidth: 100, imageHeight: 100, depth: nil, confidence: nil,
                                  depthWidth: 0, depthHeight: 0, reliableTracking: false)
        // No corner projects inside the image. Its centre still does.
        XCTAssertTrue(photo.maySee(lower: SIMD3(-3, -3, -2), upper: SIMD3(3, 3, -2)))
        XCTAssertTrue(photo.maySee(lower: SIMD3(-1, -1, -1), upper: SIMD3(1, 1, 1)))
        XCTAssertFalse(photo.maySee(lower: SIMD3(2, 0, -2), upper: SIMD3(3, 1, -1)))
        XCTAssertFalse(photo.maySee(lower: SIMD3(-1, -1, 1), upper: SIMD3(1, 1, 3)))
    }
}
