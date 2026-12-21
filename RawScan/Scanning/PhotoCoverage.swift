import Foundation
import ARKit
import RealityKit
import SwiftUI
import simd

/// Live guidance for saved photos. The display is an estimate, never a texture or an export mask.
/// ARKit delegates call on main. Projection and descriptor construction run on the serial queue.
final class PhotoCoverage {
    private struct AnchorState {
        let surface: CoverageSurface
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
    private var refreshPending = false
    private var firstDraw = true
    private var ray: CoverageRay?
    var onGuide: ((CoverageGuide, Int, SIMD3<Float>) -> Void)?
    private var mainGeneration = 0
    private let root = AnchorEntity(world: matrix_identity_float4x4)
    private var entities: [UUID: ModelEntity] = [:]
    private var activeIDs = Set<UUID>()
    // Retain at most the newest update per anchor while projection is busy.
    private var staged: [UUID: ARMeshAnchor] = [:]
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
        refreshPending = false
        firstDraw = true
        ray = nil
        for entity in entities.values { entity.removeFromParent() }
        entities.removeAll()
        activeIDs.removeAll()
        staged.removeAll()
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
        if !activeIDs.isEmpty { refresh() }
    }

    func update(_ meshAnchors: [ARMeshAnchor]) {
        guard !meshAnchors.isEmpty else { return }
        for anchor in meshAnchors {
            activeIDs.insert(anchor.identifier)
            staged[anchor.identifier] = anchor
        }
        // An anchor can be added empty and receive its first triangles in didUpdate.
        if firstDraw, meshAnchors.contains(where: { $0.geometry.faces.count > 0 }) {
            refresh()
        }
    }

    func remove(_ ids: [UUID]) {
        guard !ids.isEmpty else { return }
        for id in ids {
            activeIDs.remove(id)
            staged.removeValue(forKey: id)
            entities.removeValue(forKey: id)?.removeFromParent()
        }
        if activeIDs.isEmpty {
            firstDraw = true
            ray = nil
        }
        queue.async {
            for id in ids { self.anchors.removeValue(forKey: id) }
        }
    }

    func refresh(aim: CoverageRay?) {
        ray = aim
        refresh()
    }

    /// Coalesce changes while busy, without losing the first anchor or a newly committed photo.
    private func refresh() {
        guard !busy else {
            refreshPending = true
            return
        }
        let geometryOnly = firstDraw
        let aim = ray
        let updates = staged
        staged.removeAll()
        busy = true
        queue.async {
            let generation = self.generation
            let changes = self.computeChanges(updates, geometryOnly: geometryOnly)
            let guide = geometryOnly ? nil : aim.map { self.guide(for: $0) }
            let photoCount = self.photos.count
            DispatchQueue.main.async {
                self.busy = false
                if generation == self.mainGeneration {
                    self.apply(changes)
                    if geometryOnly, !self.entities.isEmpty {
                        self.firstDraw = false
                        // Project saved photos only after handing the initial mesh to RealityKit.
                        if photoCount > 0 { self.refreshPending = true }
                    }
                    if let guide, let aim { self.onGuide?(guide, photoCount, aim.origin) }
                }
                // A new session may already have queued a draw while the old one finished.
                if self.refreshPending {
                    self.refreshPending = false
                    self.refresh()
                }
            }
        }
    }

    // MARK: - Background

    private func guide(for ray: CoverageRay) -> CoverageGuide {
        var nearest = Float.infinity
        var result = CoverageGuide.findingMesh
        for state in anchors.values {
            guard let hit = state.surface.hit(ray, before: nearest),
                  let face = state.surface.triangle(hit.face) else { continue }
            nearest = hit.distance
            let evidence = state.evidence[hit.face]
            result = evidence.guide(center: face.center, normal: face.normal,
                                    camera: ray.origin, screenRight: ray.screenRight)
        }
        return result
    }

    private static func surface(for anchor: ARMeshAnchor) -> CoverageSurface? {
        let geometry = anchor.geometry
        let faces = geometry.faces
        guard faces.count > 0, faces.indexCountPerPrimitive == 3,
              geometry.vertices.count == geometry.normals.count,
              faces.bytesPerIndex == 2 || faces.bytesPerIndex == 4 else { return nil }
        return CoverageSurface(positions: worldVectors(geometry.vertices, transform: anchor.transform, w: 1),
                               normals: worldVectors(geometry.normals, transform: anchor.transform, w: 0),
                               indices: faceIndices(faces))
    }

    private func computeChanges(_ updates: [UUID: ARMeshAnchor], geometryOnly: Bool) -> [(UUID, MeshDescriptor?)] {
        var changes: [(UUID, MeshDescriptor?)] = []
        for (id, anchor) in updates {
            guard let surface = Self.surface(for: anchor) else {
                anchors.removeValue(forKey: id)
                changes.append((id, nil))
                continue
            }
            anchors[id] = AnchorState(surface: surface,
                                      evidence: Array(repeating: CoverageEvidence(), count: surface.count))
        }
        for id in Array(anchors.keys) {
            var needsRedraw = updates[id] != nil
            guard needsRedraw || anchors[id]?.testedPhotos != photos.count,
                  var state = anchors.removeValue(forKey: id) else { continue }
            defer { anchors[id] = state }
            let surface = state.surface
            if !geometryOnly, state.testedPhotos < photos.count {
                // A revised mesh has to be tested again. Skip entire photos only when their
                // image cannot contain any part of this anchor.
                let untested = photos[state.testedPhotos...].filter {
                    $0.maySee(lower: surface.lower, upper: surface.upper)
                }
                state.testedPhotos = photos.count
                if !untested.isEmpty {
                    for index in 0..<surface.count where state.evidence[index].level != .confirmed {
                        guard let face = surface.triangle(index) else { continue }
                        let previous = state.evidence[index].level
                        for photo in untested {
                            let view = photo.view(center: face.center, normal: face.normal,
                                                  a: face.a, b: face.b, c: face.c)
                            state.evidence[index].record(view)
                            if state.evidence[index].level == .confirmed { break }
                        }
                        if state.evidence[index].level != previous { needsRedraw = true }
                    }
                }
            }
            if needsRedraw {
                changes.append((id, descriptor(state.evidence, surface: surface)))
            }
        }
        return changes
    }

    private func descriptor(_ evidence: [CoverageEvidence], surface: CoverageSurface) -> MeshDescriptor {
        // Preserve the indexed mesh. Even the lime fill reuses the line vertices.
        let points = surface.positions.indices.map { index in
            let normal = surface.normals[index]
            let offset = simd_length_squared(normal) > 0 ? simd_normalize(normal) * lift : .zero
            return surface.positions[index] + offset
        }
        var triangles: [UInt32] = []
        var faceMaterials: [UInt32] = []
        triangles.reserveCapacity(surface.indices.count)
        faceMaterials.reserveCapacity(evidence.count)
        for face in evidence.indices {
            let start = face * 3
            let a = surface.indices[start], b = surface.indices[start + 1], c = surface.indices[start + 2]
            guard a < points.count, b < points.count, c < points.count else { continue }
            let level = evidence[face].level
            triangles.append(contentsOf: [UInt32(a), UInt32(b), UInt32(c)])
            faceMaterials.append(level.rawValue)
            if level == .confirmed {
                triangles.append(contentsOf: [UInt32(a), UInt32(b), UInt32(c)])
                faceMaterials.append(3)
            }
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
            guard let descriptor else {
                entities.removeValue(forKey: id)?.removeFromParent()
                continue
            }
            guard let mesh = try? MeshResource.generate(from: [descriptor]) else { continue }
            if let entity = entities[id] {
                // A geometry-only first pass only referenced magenta. Supply every material
                // again when previously unused slots become visible.
                entity.model = ModelComponent(mesh: mesh, materials: materials)
            } else {
                let entity = ModelEntity(mesh: mesh, materials: materials)
                root.addChild(entity)
                entities[id] = entity
            }
        }
    }
}
