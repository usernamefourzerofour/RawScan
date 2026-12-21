import simd

/// A snapshot of the viewfinder ray, never a retained ARFrame.
struct CoverageRay {
    let origin: SIMD3<Float>
    let direction: SIMD3<Float>
    let screenRight: SIMD3<Float>
}

/// The same world-space triangles used to draw an anchor. Use the nearest hit, including
/// uncovered foreground objects, so the guide cannot accidentally refer to the wall behind.
struct CoverageSurface {
    let positions: [SIMD3<Float>]
    let normals: [SIMD3<Float>]
    let indices: [Int]
    let lower, upper: SIMD3<Float>

    init(positions: [SIMD3<Float>], normals: [SIMD3<Float>], indices: [Int]) {
        self.positions = positions
        self.normals = normals
        self.indices = indices
        var low = SIMD3<Float>(repeating: .infinity)
        var high = -low
        for point in positions {
            low = simd_min(low, point)
            high = simd_max(high, point)
        }
        lower = low
        upper = high
    }

    var count: Int { indices.count / 3 }

    func triangle(_ face: Int) -> (a: SIMD3<Float>, b: SIMD3<Float>, c: SIMD3<Float>,
                                    center: SIMD3<Float>, normal: SIMD3<Float>)? {
        let start = face * 3
        let i = indices[start], j = indices[start + 1], k = indices[start + 2]
        guard i < positions.count, j < positions.count, k < positions.count else { return nil }
        let a = positions[i], b = positions[j], c = positions[k]
        let normal = simd_normalize(normals[i] + normals[j] + normals[k])
        return (a, b, c, (a + b + c) / 3, normal)
    }

    func hit(_ ray: CoverageRay, before limit: Float) -> (face: Int, distance: Float)? {
        // Reject whole anchors before scanning triangles. Handle axis-parallel rays explicitly.
        var near: Float = 0, far = limit
        for axis in 0..<3 {
            let origin = ray.origin[axis], direction = ray.direction[axis]
            if abs(direction) < 1e-8 {
                guard origin >= lower[axis], origin <= upper[axis] else { return nil }
            } else {
                let t1 = (lower[axis] - origin) / direction
                let t2 = (upper[axis] - origin) / direction
                near = max(near, min(t1, t2))
                far = min(far, max(t1, t2))
                if near > far { return nil }
            }
        }

        // Two-sided Möller–Trumbore test. Only calculate the normal for the winning face.
        var best = limit
        var result: Int?
        for face in 0..<count {
            let start = face * 3
            let i = indices[start], j = indices[start + 1], k = indices[start + 2]
            guard i < positions.count, j < positions.count, k < positions.count else { continue }
            let a = positions[i], e1 = positions[j] - a, e2 = positions[k] - a
            let p = simd_cross(ray.direction, e2)
            let determinant = simd_dot(e1, p)
            guard abs(determinant) > 1e-9 else { continue }
            let offset = ray.origin - a
            let u = simd_dot(offset, p) / determinant
            guard u >= 0, u <= 1 else { continue }
            let q = simd_cross(offset, e1)
            let v = simd_dot(ray.direction, q) / determinant
            guard v >= 0, u + v <= 1 else { continue }
            let t = simd_dot(e2, q) / determinant
            if t > 0, t < best {
                best = t
                result = face
            }
        }
        return result.map { ($0, best) }
    }
}
