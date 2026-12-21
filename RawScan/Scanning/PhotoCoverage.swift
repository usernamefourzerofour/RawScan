import Foundation
import ARKit
import RealityKit
import SwiftUI
import simd

/// Draws the live LiDAR mesh as a magenta net, and the parts seen by at least one full-resolution photo as a lime
/// net with a light lime fill, so the user can see where photos are still missing. Replaces RealityKit's
/// distance-coloured debug mesh. Display only: nothing is saved and the mesh itself is not changed.
///
/// A triangle counts as photographed when its center projects inside a photo, faces that camera, is at most
/// `maxDistance` away and is not hidden behind something nearer in the photo's depth map.
/// Call everything from the main queue; the projection runs on a background queue.
final class PhotoCoverage {
    private struct Photo {
        let worldToCamera: simd_float4x4
        let position: SIMD3<Float>
        let fx, fy, cx, cy: Float
        let width, height: Float
        /// Depth in meters along the camera axis, row by row; empty if the photo had no depth.
        let depth: [Float]
        let depthWidth: Int
        let depthHeight: Int
    }

    private struct AnchorState {
        var anchor: ARMeshAnchor
        var changed = true
        var covered: [Bool] = []
        var testedPhotos = 0
        var shownCount = -1
    }

    private let maxDistance: Float = 5
    /// Lifts the overlay off the mesh along the normal so it does not flicker against the mesh lines (meters).
    private let lift: Float = 0.004

    private let queue = DispatchQueue(label: "rawscan.coverage", qos: .userInitiated)
    // Owned by `queue`.
    private var photos: [Photo] = []
    private var anchors: [UUID: AnchorState] = [:]
    private var generation = 0
    // Owned by the main queue.
    private var busy = false
    private var mainGeneration = 0
    private let root = AnchorEntity(world: matrix_identity_float4x4)
    private var entities: [UUID: ModelEntity] = [:]
    /// Per-face material indices in the descriptors: 0 magenta net, 1 lime net, 2 lime fill.
    private let materials: [UnlitMaterial] = {
        let lime = UIColor(Theme.accent)
        let magenta = UIColor(Theme.uncovered)
        func make(_ color: UIColor, opacity: Float, lines: Bool) -> UnlitMaterial {
            var material = UnlitMaterial(color: color)
            material.blending = .transparent(opacity: .init(floatLiteral: opacity))
            if #available(iOS 18.0, *) {
                material.triangleFillMode = lines ? .lines : .fill
            }
            return material
        }
        // A net needs iOS 18 (line fill mode); iOS 17 draws faint surfaces instead.
        let netOpacity: Float
        if #available(iOS 18.0, *) { netOpacity = 1 } else { netOpacity = 0.25 }
        return [make(magenta, opacity: 0.6 * netOpacity, lines: true),
                make(lime, opacity: 0.95 * netOpacity, lines: true),
                make(lime, opacity: 0.22, lines: false)]
    }()

    init(arView: ARView) {
        arView.scene.addAnchor(root)
    }

    /// Forgets all photos and removes the overlay (a new recording).
    func reset() {
        mainGeneration += 1
        for entity in entities.values { entity.removeFromParent() }
        entities.removeAll()
        queue.async {
            self.generation += 1
            self.photos.removeAll()
            self.anchors.removeAll()
        }
    }

    func addPhoto(cameraTransform: simd_float4x4, intrinsics: simd_float3x3, imageWidth: Int, imageHeight: Int,
                  depth: Data?, depthWidth: Int, depthHeight: Int) {
        queue.async {
            // Every second depth pixel is enough for the occlusion test and keeps memory small.
            var samples: [Float] = []
            var width = 0
            var height = 0
            if let depth, depthWidth > 1, depthHeight > 1, depth.count >= depthWidth * depthHeight * 4 {
                width = depthWidth / 2
                height = depthHeight / 2
                samples.reserveCapacity(width * height)
                depth.withUnsafeBytes { raw in
                    let values = raw.bindMemory(to: Float.self)
                    for y in 0..<height {
                        for x in 0..<width { samples.append(values[(y * 2) * depthWidth + x * 2]) }
                    }
                }
            }
            self.photos.append(Photo(
                worldToCamera: cameraTransform.inverse,
                position: SIMD3(cameraTransform.columns.3.x, cameraTransform.columns.3.y, cameraTransform.columns.3.z),
                fx: intrinsics[0][0], fy: intrinsics[1][1], cx: intrinsics[2][0], cy: intrinsics[2][1],
                width: Float(imageWidth), height: Float(imageHeight),
                depth: samples, depthWidth: width, depthHeight: height))
        }
    }

    func update(_ meshAnchors: [ARMeshAnchor]) {
        guard !meshAnchors.isEmpty else { return }
        queue.async {
            for anchor in meshAnchors {
                var state = self.anchors[anchor.identifier] ?? AnchorState(anchor: anchor)
                state.anchor = anchor
                state.changed = true
                self.anchors[anchor.identifier] = state
            }
        }
    }

    func remove(_ ids: [UUID]) {
        guard !ids.isEmpty else { return }
        for id in ids { entities.removeValue(forKey: id)?.removeFromParent() }
        queue.async {
            for id in ids { self.anchors.removeValue(forKey: id) }
        }
    }

    /// Brings the overlay up to date with new photos and mesh changes. Skipped while the last update still runs.
    func refresh() {
        guard !busy else { return }
        busy = true
        queue.async {
            let generation = self.generation
            let changes = self.computeChanges()
            DispatchQueue.main.async {
                self.busy = false
                // Dropped if `reset()` ran meanwhile.
                guard generation == self.mainGeneration else { return }
                self.apply(changes)
            }
        }
    }

    // MARK: - Background

    private func computeChanges() -> [(UUID, MeshDescriptor?)] {
        var changes: [(UUID, MeshDescriptor?)] = []
        for id in Array(anchors.keys) {
            guard var state = anchors[id] else { continue }
            if !state.changed && state.testedPhotos == photos.count { continue }
            let needsRedraw = state.changed

            let geometry = state.anchor.geometry
            let positions = Self.worldVectors(geometry.vertices, transform: state.anchor.transform, w: 1)
            let normals = Self.worldVectors(geometry.normals, transform: state.anchor.transform, w: 0)
            let faces = geometry.faces
            let faceCount = faces.count
            guard faces.indexCountPerPrimitive == 3, positions.count == normals.count else { continue }

            let firstPhoto: Int
            if state.changed || state.covered.count != faceCount {
                state.covered = Array(repeating: false, count: faceCount)
                firstPhoto = 0
            } else {
                firstPhoto = state.testedPhotos
            }
            let indices = Self.faceIndices(faces)
            for face in 0..<faceCount where !state.covered[face] {
                let a = indices[face * 3], b = indices[face * 3 + 1], c = indices[face * 3 + 2]
                guard a < positions.count, b < positions.count, c < positions.count else { continue }
                let center = (positions[a] + positions[b] + positions[c]) / 3
                let normal = simd_normalize(normals[a] + normals[b] + normals[c])
                for photo in photos[firstPhoto...] where sees(photo, center: center, normal: normal) {
                    state.covered[face] = true
                    break
                }
            }
            state.changed = false
            state.testedPhotos = photos.count

            let coveredCount = state.covered.reduce(0) { $0 + ($1 ? 1 : 0) }
            if needsRedraw || coveredCount != state.shownCount {
                state.shownCount = coveredCount
                changes.append((id, faceCount == 0 ? nil : descriptor(state.covered, indices: indices,
                                                                      positions: positions, normals: normals)))
            }
            anchors[id] = state
        }
        return changes
    }

    private func sees(_ photo: Photo, center: SIMD3<Float>, normal: SIMD3<Float>) -> Bool {
        let toCamera = photo.position - center
        let distance = simd_length(toCamera)
        guard distance > 0.05, distance < maxDistance, simd_dot(normal, toCamera / distance) > 0.15 else { return false }
        // ARKit camera space: x right, y up, looking down -z. Image: x right, y down.
        let p = photo.worldToCamera * SIMD4<Float>(center, 1)
        let z = -p.z
        guard z > 0.05 else { return false }
        let u = photo.fx * p.x / z + photo.cx
        let v = -photo.fy * p.y / z + photo.cy
        guard u >= 0, u < photo.width, v >= 0, v < photo.height else { return false }
        if !photo.depth.isEmpty {
            let x = min(photo.depthWidth - 1, Int(u / photo.width * Float(photo.depthWidth)))
            let y = min(photo.depthHeight - 1, Int(v / photo.height * Float(photo.depthHeight)))
            let depth = photo.depth[y * photo.depthWidth + x]
            if depth > 0, z > depth + max(0.05, depth * 0.05) { return false }
        }
        return true
    }

    private func descriptor(_ covered: [Bool], indices: [Int], positions: [SIMD3<Float>],
                            normals: [SIMD3<Float>]) -> MeshDescriptor {
        var points: [SIMD3<Float>] = []
        var triangles: [UInt32] = []
        var faceMaterials: [UInt32] = []
        func addFace(_ face: Int, material: UInt32) {
            for corner in 0..<3 {
                let i = indices[face * 3 + corner]
                guard i < positions.count else { continue }
                triangles.append(UInt32(points.count))
                points.append(positions[i] + simd_normalize(normals[i]) * lift)
            }
            faceMaterials.append(material)
        }
        for face in covered.indices {
            let a = indices[face * 3], b = indices[face * 3 + 1], c = indices[face * 3 + 2]
            guard a < positions.count, b < positions.count, c < positions.count else { continue }
            addFace(face, material: covered[face] ? 1 : 0)
            if covered[face] { addFace(face, material: 2) }
        }
        var descriptor = MeshDescriptor(name: "mesh")
        descriptor.positions = MeshBuffers.Positions(points)
        descriptor.primitives = .triangles(triangles)
        descriptor.materials = .perFace(faceMaterials)
        return descriptor
    }

    private static func worldVectors(_ source: ARGeometrySource, transform: simd_float4x4,
                                     w: Float) -> [SIMD3<Float>] {
        let pointer = source.buffer.contents().advanced(by: source.offset)
        var result: [SIMD3<Float>] = []
        result.reserveCapacity(source.count)
        for i in 0..<source.count {
            let p = pointer.advanced(by: i * source.stride).assumingMemoryBound(to: Float.self)
            let world = transform * SIMD4<Float>(p[0], p[1], p[2], w)
            result.append(SIMD3(world.x, world.y, world.z))
        }
        return result
    }

    private static func faceIndices(_ faces: ARGeometryElement) -> [Int] {
        let pointer = faces.buffer.contents()
        let total = faces.count * faces.indexCountPerPrimitive
        var result: [Int] = []
        result.reserveCapacity(total)
        for i in 0..<total {
            let address = pointer.advanced(by: i * faces.bytesPerIndex)
            if faces.bytesPerIndex == 4 {
                result.append(Int(address.assumingMemoryBound(to: UInt32.self).pointee))
            } else {
                result.append(Int(address.assumingMemoryBound(to: UInt16.self).pointee))
            }
        }
        return result
    }

    // MARK: - Main

    private func apply(_ changes: [(UUID, MeshDescriptor?)]) {
        for (id, descriptor) in changes {
            guard let descriptor, let mesh = try? MeshResource.generate(from: [descriptor]) else {
                entities.removeValue(forKey: id)?.removeFromParent()
                continue
            }
            if let entity = entities[id] {
                entity.model?.mesh = mesh
            } else {
                let entity = ModelEntity(mesh: mesh, materials: materials)
                root.addChild(entity)
                entities[id] = entity
            }
        }
    }
}
