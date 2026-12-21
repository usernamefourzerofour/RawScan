import XCTest
import simd
@testable import RawScan

final class CoverageTests: XCTestCase {
    // A small wall triangle centred two metres in front of a camera looking along -Z.
    private func view(_ x: Float, z: Float = 2, confidence: UInt8? = 1, reliable: Bool = true,
                      blockedCorner: Bool = false, missing: Bool = false) -> CoveragePhoto.View {
        var pose = matrix_identity_float4x4
        pose.columns.3.x = x
        let k = simd_float3x3(columns: (SIMD3(80, 0, 0), SIMD3(0, 80, 0), SIMD3(50, 50, 1)))
        var depth = [Float](repeating: z, count: 400)
        if blockedCorner { depth[10 * 20 + 8] = 1 }
        let bytes = depth.withUnsafeBytes { Data($0) }
        let photo = CoveragePhoto(cameraTransform: pose, intrinsics: k, imageWidth: 100, imageHeight: 100,
                                  depth: missing ? nil : bytes, confidence: confidence.map { Data(repeating: $0, count: 400) },
                                  depthWidth: 20, depthHeight: 20, reliableTracking: reliable)
        return photo.view(center: SIMD3(0, 0, -2), normal: SIMD3(0, 0, 1),
                          a: SIMD3(-0.2, -0.1, -2), b: SIMD3(0.2, -0.1, -2), c: SIMD3(0, 0.2, -2))
    }

    func testNeedsParallaxAndRetainsConfirmation() {
        var evidence = CoverageEvidence()
        XCTAssertEqual(evidence.level, .uncovered)
        let stationary = view(0)
        for _ in 0..<500 { evidence.record(stationary) }
        evidence.record(view(0.05))
        XCTAssertEqual(evidence.level, .uncertain)
        evidence.record(view(0.32))
        evidence.record(.possible)
        XCTAssertEqual(evidence.level, .confirmed)
    }

    func testPairNeedNotIncludeFirstPhoto() {
        var evidence = CoverageEvidence()
        evidence.record(view(0))
        evidence.record(view(0.16))
        XCTAssertEqual(evidence.level, .uncertain)
        evidence.record(view(-0.16))
        XCTAssertEqual(evidence.level, .confirmed)
    }

    func testForegroundObjectAndOutsideImageGiveNoCoverage() {
        var evidence = CoverageEvidence()
        evidence.record(view(0, z: 1))
        evidence.record(view(2))
        XCTAssertEqual(evidence.level, .uncovered)
    }

    func testUnverifiedViewsCannotConfirmWithOneGoodView() {
        for weak in [view(0, z: .nan), view(0, z: 3), view(0, confidence: 0), view(0, confidence: nil),
                     view(0, reliable: false), view(0, blockedCorner: true), view(0, missing: true)] {
            var evidence = CoverageEvidence()
            evidence.record(weak)
            XCTAssertEqual(evidence.level, .uncertain)
            evidence.record(view(0.4, confidence: 2))
            XCTAssertEqual(evidence.level, .uncertain)
        }
    }
}
