import Foundation
import simd

/// Only used for the live overlay. The original sensor buffers on disk remain lossless.
struct CoveragePhoto {
    let position: SIMD3<Float>
    private let worldToCamera: simd_float4x4
    private let focal, principal: SIMD2<Float>
    private let reliable: Bool
    private let width, height: Int
    // Full spatial resolution. Low 15 bits are millimetres. High bit means confidence 1 or 2.
    private let samples: [UInt16]

    init(cameraTransform: simd_float4x4, intrinsics: simd_float3x3, imageWidth: Int, imageHeight: Int,
         depth: Data?, confidence: Data?, depthWidth: Int, depthHeight: Int, reliableTracking: Bool) {
        let t = cameraTransform.columns.3
        position = SIMD3(t.x, t.y, t.z)
        worldToCamera = cameraTransform.inverse
        // Normalize K using its reference size, which can differ from both JPEG and depth dimensions.
        let reference = SIMD2(Float(imageWidth), Float(imageHeight))
        focal = SIMD2(intrinsics[0][0], intrinsics[1][1]) / reference
        principal = SIMD2(intrinsics[2][0], intrinsics[2][1]) / reference
        reliable = reliableTracking
        width = depthWidth
        height = depthHeight
        guard reliableTracking, depthWidth > 0, depthHeight > 0, let depth,
              depth.count == depthWidth * depthHeight * MemoryLayout<Float>.size else {
            samples = []
            return
        }
        let count = depthWidth * depthHeight
        let quality = confidence?.count == count ? confidence : nil
        var packed = [UInt16](repeating: 0, count: count)
        depth.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            for i in 0..<count {
                let z = bytes.loadUnaligned(fromByteOffset: 4 * i, as: Float.self)
                guard z.isFinite, z > 0, z < 32 else { continue }
                let q = quality.map { $0[$0.startIndex + i] } ?? 0
                packed[i] = UInt16((z * 1000).rounded()) | ((q == 1 || q == 2) ? 0x8000 : 0)
            }
        }
        samples = packed
    }

    private enum Sample { case outside, blocked, uncertain, verified }

    private func test(_ point: SIMD3<Float>) -> Sample {
        let p = worldToCamera * SIMD4<Float>(point, 1)
        let z = -p.z
        guard z > 0.05 else { return .outside }
        let uv = focal * (SIMD2(p.x, -p.y) / z) + principal
        guard uv.x >= 0, uv.y >= 0, uv.x < 1, uv.y < 1 else { return .outside }
        guard !samples.isEmpty else { return .uncertain }
        let x = min(width - 1, Int(uv.x * Float(width)))
        let y = min(height - 1, Int(uv.y * Float(height)))
        let sample = samples[y * width + x]
        let measured = Float(sample & 0x7fff) / 1000
        guard measured > 0, sample & 0x8000 != 0 else { return .uncertain }
        let tolerance = max(0.03, measured * 0.03)
        if z > measured + tolerance { return .blocked }
        guard abs(measured - z) <= tolerance,
              uv.x >= 0.01, uv.x <= 0.99, uv.y >= 0.01, uv.y <= 0.99 else { return .uncertain }
        return .verified
    }

    enum View { case unseen, possible, supported(SIMD3<Float>) }

    func view(center: SIMD3<Float>, normal: SIMD3<Float>,
              a: SIMD3<Float>, b: SIMD3<Float>, c: SIMD3<Float>) -> View {
        let delta = position - center
        let distance = simd_length(delta)
        guard distance > 0.05, distance < 5 else { return .unseen }
        let direction = delta / distance
        let incidence = simd_dot(normal, direction)
        guard incidence > 0.15 else { return .unseen }
        let middle = test(center)
        guard middle != .outside, middle != .blocked else { return .unseen }
        guard reliable, middle == .verified, incidence >= 0.35 else { return .possible }

        // Probe toward each corner as well. A depth edge cannot be rescued by two good neighbours.
        var good = 0
        for corner in [a, b, c] {
            switch test(center + (corner - center) * 0.8) {
            case .outside, .blocked: return .possible
            case .uncertain: break
            case .verified: good += 1
            }
        }
        return good >= 2 ? .supported(direction) : .possible
    }
}

struct CoverageEvidence {
    enum Level: UInt32 { case uncovered = 0, uncertain = 1, confirmed = 2 }
    private(set) var level: Level = .uncovered
    private var directions: [SIMD3<Float>] = []
    private static let maxDot = cos(Float.pi * 8 / 180)

    private static let duplicateDot = cos(Float.pi * 0.1 / 180)

    /// Use the actual directions from the triangle to the two cameras. A pan in place is one view.
    mutating func record(_ view: CoveragePhoto.View) {
        guard level != .confirmed else { return }
        switch view {
        case .unseen: break
        case .possible: level = .uncertain
        case .supported(let direction):
            level = .uncertain
            var duplicate = false
            for previous in directions {
                let dot = simd_dot(previous, direction)
                if dot <= Self.maxDot {
                    level = .confirmed
                    directions = []
                    return
                }
                if dot >= Self.duplicateDot { duplicate = true }
            }
            // Bound work during long pans. Dropping evidence can only leave a face amber.
            guard !duplicate else { return }
            if directions.count < 16 { directions.append(direction) }
            else { directions[15] = direction }
        }
    }
}
