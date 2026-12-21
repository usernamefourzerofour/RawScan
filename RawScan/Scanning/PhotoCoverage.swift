import Foundation
import ARKit
import RealityKit
import SwiftUI
import simd

/// Live guidance for saved photos. The display is an estimate, never a texture or an export mask.
/// ARKit delegates call on main. Projection and descriptor construction run on the serial queue.
final class PhotoCoverage {
    private struct AnchorState {
        var anchor: ARMeshAnchor
        var changed = true
        var evidence: [CoverageEvidence] = []
        var testedPhotos = 0
    }

    /// Lifts the overlay off the mesh along the normal so it does not flicker against the mesh lines (meters).
    private let lift: Float = 0.004

    private let queue = DispatchQueue(label: "rawscan.coverage", qos: .userInitiated)
    // Owned by `queue`.
    private var photos: [CoveragePhoto] = []
    private var anchors: [UUID: AnchorState] = [:]
    private var generation = 0
    // Owned by the main queue.
    private var busy = false
    private var mainGeneration = 0
    private let root = AnchorEntity(world: matrix_identity_float4x4)
    private var entities: [UUID: ModelEntity] = [:]
    private var activeIDs = Set<UUID>()
    /// Slots 0–2 match CoverageEvidence.Level. Slot 3 adds a translucent fill to confirmed faces.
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
                make(UIColor(Theme.uncertain), opacity: 0.9 * netOpacity, lines: true),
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
        activeIDs.removeAll()
        queue.async {
            self.generation += 1
            self.photos.removeAll()
            self.anchors.removeAll()
        }
    }

    func addPhoto(cameraTransform: simd_float4x4, intrinsics: simd_float3x3, imageWidth: Int, imageHeight: Int,
                  depth: Data?, confidence: Data?, depthWidth: Int, depthHeight: Int, reliableTracking: Bool) {
        queue.async {
            let photo = CoveragePhoto(cameraTransform: cameraTransform, intrinsics: intrinsics,
                                      imageWidth: imageWidth, imageHeight: imageHeight, depth: depth,
                                      confidence: confidence, depthWidth: depthWidth, depthHeight: depthHeight,
                                      reliableTracking: reliableTracking)
            self.photos.append(photo)
        }
    }

    func update(_ meshAnchors: [ARMeshAnchor]) {
        guard !meshAnchors.isEmpty else { return }
        for anchor in meshAnchors { activeIDs.insert(anchor.identifier) }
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
        for id in ids {
            activeIDs.remove(id)
            entities.removeValue(forKey: id)?.removeFromParent()
        }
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
            guard anchors[id]?.changed == true || anchors[id]?.testedPhotos != photos.count,
                  var state = anchors.removeValue(forKey: id) else { continue }
            defer { anchors[id] = state }
            var needsRedraw = state.changed

            let geometry = state.anchor.geometry
            let positions = Self.worldVectors(geometry.vertices, transform: state.anchor.transform, w: 1)
            let normals = Self.worldVectors(geometry.normals, transform: state.anchor.transform, w: 0)
            let faces = geometry.faces
            let faceCount = faces.count
            guard faces.indexCountPerPrimitive == 3, positions.count == normals.count,
                  faces.bytesPerIndex == 2 || faces.bytesPerIndex == 4 else {
                changes.append((id, nil))
                continue
            }

            let firstPhoto: Int
            if state.changed || state.evidence.count != faceCount {
                needsRedraw = true
                state.evidence = Array(repeating: CoverageEvidence(), count: faceCount)
                firstPhoto = 0
            } else {
                firstPhoto = state.testedPhotos
            }
            let indices = Self.faceIndices(faces)
            for face in 0..<faceCount where state.evidence[face].level != .confirmed {
                let a = indices[face * 3], b = indices[face * 3 + 1], c = indices[face * 3 + 2]
                guard a < positions.count, b < positions.count, c < positions.count else { continue }
                let center = (positions[a] + positions[b] + positions[c]) / 3
                let normal = simd_normalize(normals[a] + normals[b] + normals[c])
                let previous = state.evidence[face].level
                for photo in photos[firstPhoto...] {
                    let view = photo.view(center: center, normal: normal, a: positions[a],
                                          b: positions[b], c: positions[c])
                    state.evidence[face].record(view)
                    if state.evidence[face].level == .confirmed { break }
                }
                if previous != state.evidence[face].level { needsRedraw = true }
            }
            state.changed = false
            state.testedPhotos = photos.count
            if needsRedraw {
                changes.append((id, faceCount == 0 ? nil : descriptor(state.evidence, indices: indices,
                                                                      positions: positions, normals: normals)))
            }
        }
        return changes
    }

    private func descriptor(_ evidence: [CoverageEvidence], indices: [Int], positions: [SIMD3<Float>],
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
        for face in evidence.indices {
            let a = indices[face * 3], b = indices[face * 3 + 1], c = indices[face * 3 + 2]
            guard a < positions.count, b < positions.count, c < positions.count else { continue }
            let level = evidence[face].level
            addFace(face, material: level.rawValue)
            if level == .confirmed { addFace(face, material: 3) }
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
        for (id, descriptor) in changes where activeIDs.contains(id) {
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
