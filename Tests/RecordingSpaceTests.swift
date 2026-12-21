import XCTest
import simd
@testable import RawScan

final class RecordingSpaceTests: XCTestCase {
    // Portrait camera with 90 degrees of yaw, at a nonzero preview position.
    private func camera(pitch: Float) -> simd_float4x4 {
        let c = cos(pitch), s = sin(pitch)
        return simd_float4x4(columns: (
            SIMD4(-s, -c, 0, 0), SIMD4(0, 0, -1, 0), SIMD4(c, -s, 0, 0), SIMD4(3, -1, 4, 1)
        ))
    }

    private func assertPose(_ actual: simd_float4x4, _ expected: simd_float4x4,
                            file: StaticString = #filePath, line: UInt = #line) {
        for column in 0..<4 {
            for row in 0..<4 {
                XCTAssertEqual(actual[column][row], expected[column][row], accuracy: 1e-5,
                               file: file, line: line)
            }
        }
    }

    func testFreshSessionUsesIdentity() {
        let pose = camera(pitch: 0.4)
        assertPose(RecordingSpace().transform(pose), pose)
    }

    func testRebasesOriginAndHeadingWhileKeepingPitchAndPortraitRoll() {
        let pitch: Float = 0.6
        let pose = camera(pitch: pitch)
        let space = RecordingSpace(camera: pose)
        let c = cos(pitch), s = sin(pitch)
        let expected = simd_float4x4(columns: (
            SIMD4(0, -c, -s, 0), SIMD4(1, 0, 0, 0), SIMD4(0, -s, c, 0), SIMD4(0, 0, 0, 1)
        ))
        assertPose(space.transform(pose), expected)
    }

    func testVerticalViewsUsePortraitRightEvenAcrossThePole() {
        for sign: Float in [-1, 1] {
            for offset: Float in [-0.001, 0, 0.001] {
                let pose = camera(pitch: sign * .pi / 2 + offset)
                let space = RecordingSpace(camera: pose)
                let aligned = space.transform(pose)
                XCTAssertLessThan(simd_distance(aligned.columns.1, SIMD4(1, 0, 0, 0)), 1e-5)
                XCTAssertLessThan(simd_distance(aligned.columns.3, SIMD4(0, 0, 0, 1)), 1e-5)
                XCTAssertEqual(aligned.columns.2.y, -sign, accuracy: 1e-5)
            }
        }
    }

    func testCameraAndMeshStayRegisteredAfterMoving() {
        let space = RecordingSpace(camera: camera(pitch: -0.3))
        var later = camera(pitch: 0.7)
        later.columns.3 = SIMD4(5, 0, 3, 1)
        var anchor = matrix_identity_float4x4
        anchor.columns.3 = SIMD4(2, 1, -3, 1)
        let cameraFromAnchor = space.transform(later).inverse * space.transform(anchor)
        assertPose(cameraFromAnchor, later.inverse * anchor)
    }
}
