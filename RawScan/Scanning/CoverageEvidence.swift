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

    /// Conservative frustum rejection for the anchor bounds. Each test is linear before
    /// perspective division, so all eight corners must fail the SAME plane to reject a box.
    func maySee(lower: SIMD3<Float>, upper: SIMD3<Float>) -> Bool {
        var outside: UInt8 = 0b11111
        for corner in 0..<8 {
            let point = SIMD4<Float>(corner & 1 == 0 ? lower.x : upper.x,
                                     corner & 2 == 0 ? lower.y : upper.y,
                                     corner & 4 == 0 ? lower.z : upper.z, 1)
            let p = worldToCamera * point
            let z = -p.z
            let uv = focal * SIMD2(p.x, -p.y) + principal * z
            let margin: Float = 0.0001
            if z >= 0.05 - margin { outside &= ~1 }
            if uv.x >= -margin { outside &= ~2 }
            if uv.y >= -margin { outside &= ~4 }
            if uv.x <= z + margin { outside &= ~8 }
            if uv.y <= z + margin { outside &= ~16 }
            if outside == 0 { return true }
        }
        return false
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

/// Advice at the viewfinder centre. Only the accumulated evidence can produce .confirmed.
enum CoverageGuide: Equatable {
    enum Side: Equatable { case either, left, right }
    case findingMesh, firstPhoto, unverified, moveCloser, faceSurface
    case move(Side, centimetres: Int)
    case ready, confirmed
}

extension CoverageEvidence {
    /// Estimate the remaining screen-horizontal translation while aiming at this triangle.
    /// Each saved ray offers two possible moves. Pick the shortest, keeping an existing
    /// sideways move going when possible. A rotation about the camera adds no parallax.
    func guide(center: SIMD3<Float>, normal: SIMD3<Float>, camera: SIMD3<Float>,
               screenRight: SIMD3<Float>) -> CoverageGuide {
        if level == .confirmed { return .confirmed }
        let offset = camera - center
        let distance = simd_length(offset)
        guard distance > 0.05 else { return .findingMesh }
        guard distance < 5 else { return .moveCloser }
        let current = offset / distance
        guard simd_dot(normal, current) >= 0.35 else { return .faceSurface }
        guard !directions.isEmpty else { return level == .uncovered ? .firstPhoto : .unverified }

        let lateral = screenRight - current * simd_dot(screenRight, current)
        guard simd_length_squared(lateral) > 0.001 else { return .findingMesh }
        let right = simd_normalize(lateral)
        var best = Float.infinity
        var side = CoverageGuide.Side.either
        for saved in directions {
            let a = min(1, simd_dot(saved, current))
            if a <= Self.maxDot { return .ready }
            let b = simd_dot(saved, right)
            // After a sideways shift d*tan(theta), the new ray has dot product
            // a*cos(theta) - abs(b)*sin(theta) with the saved ray on the nearer side.
            let either = abs(b) * distance < 0.01
            let angle = acos(min(1, Self.maxDot / sqrt(a * a + b * b)))
            // Near the starting position avoid flickering arrows. Quote enough for either side.
            let delta = atan2(abs(b), a)
            let shift = distance * tan(either ? angle + delta : angle - delta)
            if shift < best {
                best = shift
                side = either ? .either : (b > 0 ? .left : .right)
            }
        }
        guard best.isFinite else { return .findingMesh }
        // Check the actual rounded instruction against the same 5 m limit as photo coverage.
        let cm = max(1, Int(ceil(best * 100)))
        let step = Float(cm) / 100
        guard distance * distance + step * step < 25 else { return .moveCloser }
        return .move(side, centimetres: cm)
    }
}

/// One extra automatic attempt when the usual movement gate would miss the second angle.
/// A failed verification must not fill the scan with identical attempts. A later
/// position can still qualify even if the last shot was also a guided shot.
struct SecondAngleGate {
    private var readyAt: SIMD3<Float>?
    private var attemptedAt: SIMD3<Float>?
    private let tolerance: Float = 0.03

    mutating func update(_ guide: CoverageGuide, at position: SIMD3<Float>) -> CoverageGuide {
        readyAt = nil
        if let attempt = attemptedAt, simd_distance(attempt, position) >= tolerance {
            attemptedAt = nil
        }
        guard guide == .ready else { return guide }
        guard attemptedAt == nil else { return .unverified }
        readyAt = position
        return .ready
    }

    func ready(at position: SIMD3<Float>) -> Bool {
        guard let readyAt else { return false }
        return simd_distance(readyAt, position) < tolerance
    }

    mutating func requested(at position: SIMD3<Float>) {
        if ready(at: position) { attemptedAt = position }
        readyAt = nil
    }
}
