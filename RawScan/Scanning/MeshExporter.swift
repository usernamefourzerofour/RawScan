import Foundation
import ARKit

/// Writes ARKit mesh anchors to a Wavefront OBJ file in world coordinates.
/// The only processing is the anchor-to-world transform; no merging, welding, decimation or cleaning.
enum MeshExporter {
    struct Stats {
        var anchors = 0
        var vertices = 0
        var faces = 0
    }

    static func classificationName(_ value: UInt8) -> String {
        switch ARMeshClassification(rawValue: Int(value)) {
        case .wall: return "wall"
        case .floor: return "floor"
        case .ceiling: return "ceiling"
        case .table: return "table"
        case .seat: return "seat"
        case .window: return "window"
        case .door: return "door"
        default: return "none"
        }
    }

    private struct EmptyMesh: LocalizedError {
        var errorDescription: String? {
            String(localized: "No mesh triangles were captured. Move slowly and wait for the mesh to appear before stopping.")
        }
    }

    static func writeOBJ(anchors: [ARMeshAnchor], to url: URL,
                         space: RecordingSpace = RecordingSpace()) throws -> Stats {
        guard anchors.contains(where: { $0.geometry.faces.count > 0 }) else { throw EmptyMesh() }
        // Only publish mesh.obj once all writes have succeeded. Leave interrupted data
        // clearly marked as partial in the recovery folder alongside any saved images.
        let partial = url.appendingPathExtension("partial")
        try Data().write(to: partial, options: .withoutOverwriting)
        let handle = try FileHandle(forWritingTo: partial)
        let stats: Stats
        do {
            stats = try write(anchors: anchors, to: handle, space: space)
            try handle.synchronize()
            try handle.close()
        } catch {
            try? handle.close()
            throw error
        }
        try FileManager.default.moveItem(at: partial, to: url)
        return stats
    }

    private static func write(anchors: [ARMeshAnchor], to handle: FileHandle, space: RecordingSpace) throws -> Stats {
        var text = ""
        text.reserveCapacity(2 << 20)
        func flushIfNeeded(force: Bool = false) throws {
            if force || text.utf8.count > (1 << 20) {
                try handle.write(contentsOf: Data(text.utf8))
                text.removeAll(keepingCapacity: true)
            }
        }

        var stats = Stats()
        text += "# RawScan LiDAR mesh. Units: meters. ARKit world coordinates (right-handed, Y up).\n"
        text += "# One object per ARKit mesh anchor; faces grouped by ARKit classification.\n"

        for anchor in anchors {
            let geometry = anchor.geometry
            guard geometry.vertices.count == geometry.normals.count,
                  geometry.faces.indexCountPerPrimitive == 3,
                  geometry.faces.bytesPerIndex == 2 || geometry.faces.bytesPerIndex == 4 else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let transform = space.transform(anchor.transform)
            let vertexBase = stats.vertices // OBJ indices are global and 1-based.

            stats.anchors += 1
            text += "o anchor_\(stats.anchors)\n"

            // Vertices.
            let vertices = geometry.vertices
            let vertexPointer = vertices.buffer.contents().advanced(by: vertices.offset)
            for i in 0..<vertices.count {
                let p = vertexPointer.advanced(by: i * vertices.stride).assumingMemoryBound(to: Float.self)
                let world = transform * SIMD4<Float>(p[0], p[1], p[2], 1)
                text += "v \(world.x) \(world.y) \(world.z)\n"
                try flushIfNeeded()
            }

            // Normals (one per vertex), rotated into world space.
            let normals = geometry.normals
            let normalPointer = normals.buffer.contents().advanced(by: normals.offset)
            for i in 0..<normals.count {
                let n = normalPointer.advanced(by: i * normals.stride).assumingMemoryBound(to: Float.self)
                let world = transform * SIMD4<Float>(n[0], n[1], n[2], 0)
                text += "vn \(world.x) \(world.y) \(world.z)\n"
                try flushIfNeeded()
            }

            // Faces, grouped by classification.
            let faces = geometry.faces
            let indexPointer = faces.buffer.contents()
            let perFace = faces.indexCountPerPrimitive
            let bytesPerIndex = faces.bytesPerIndex

            func index(_ face: Int, _ corner: Int) -> Int {
                let pointer = indexPointer.advanced(by: (face * perFace + corner) * bytesPerIndex)
                if bytesPerIndex == 4 {
                    return Int(pointer.assumingMemoryBound(to: UInt32.self).pointee)
                }
                return Int(pointer.assumingMemoryBound(to: UInt16.self).pointee)
            }

            var facesByClass: [UInt8: [Int]] = [:]
            if let classification = geometry.classification {
                guard classification.count >= faces.count else { throw CocoaError(.fileReadCorruptFile) }
                let classPointer = classification.buffer.contents().advanced(by: classification.offset)
                for face in 0..<faces.count {
                    let value = classPointer.advanced(by: face * classification.stride)
                        .assumingMemoryBound(to: UInt8.self).pointee
                    facesByClass[value, default: []].append(face)
                }
            } else {
                facesByClass[0] = Array(0..<faces.count)
            }

            for (value, faceList) in facesByClass.sorted(by: { $0.key < $1.key }) {
                text += "g \(classificationName(value))\n"
                for face in faceList {
                    var line = "f"
                    for corner in 0..<perFace {
                        let local = index(face, corner)
                        guard local < vertices.count else { throw CocoaError(.fileReadCorruptFile) }
                        let i = vertexBase + local + 1
                        line += " \(i)//\(i)"
                    }
                    text += line + "\n"
                    try flushIfNeeded()
                }
            }

            stats.vertices += vertices.count
            stats.faces += faces.count
        }

        try flushIfNeeded(force: true)
        return stats
    }
}
