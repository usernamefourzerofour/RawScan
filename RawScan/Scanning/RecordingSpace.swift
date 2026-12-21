import simd

/// One rigid change of coordinates shared by all exported camera and mesh poses.
/// Live rendering stays in ARKit's original, continuously tracked world.
struct RecordingSpace {
    private let worldToRecording: simd_float4x4

    /// ARKit already started tracking at the recording origin.
    init() {
        worldToRecording = matrix_identity_float4x4
    }

    /// Keep gravity vertical and put the origin at the camera when Record was tapped.
    init(camera: simd_float4x4) {
        let up = SIMD3<Float>(0, 1, 0)
        let z = camera.columns.2
        var back = SIMD3<Float>(z.x, 0, z.z)
        if simd_length_squared(back) < 0.05 * 0.05 {
            // Looking almost straight up or down makes the projected viewing direction
            // unstable. In portrait, the sensor's +Y axis points to screen right.
            let y = camera.columns.1
            back = simd_cross(SIMD3(y.x, 0, y.z), up)
        }
        back = simd_normalize(back)
        let right = simd_cross(up, back)
        let recordingToWorld = simd_float4x4(columns: (
            SIMD4(right, 0), SIMD4(up, 0), SIMD4(back, 0), camera.columns.3
        ))
        worldToRecording = recordingToWorld.inverse
    }

    func transform(_ pose: simd_float4x4) -> simd_float4x4 {
        worldToRecording * pose
    }
}
