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

    static func writeOBJ(anchors: [ARMeshAnchor], to url: URL) throws -> Stats {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }

        var text = ""
        text.reserveCapacity(2 << 20)
        func flushIfNeeded(force: Bool = false) {
            if force || text.utf8.count > (1 << 20) {
                handle.write(Data(text.utf8))
                text.removeAll(keepingCapacity: true)
            }
        }

        var stats = Stats()
        text += "# RawScan LiDAR mesh. Units: meters. ARKit world coordinates (right-handed, Y up).\n"
        text += "# One object per ARKit mesh anchor; faces grouped by ARKit classification.\n"

        for anchor in anchors {
            let geometry = anchor.geometry
            let transform = anchor.transform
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
                flushIfNeeded()
            }

            // Normals (one per vertex), rotated into world space.
            let normals = geometry.normals
            let normalPointer = normals.buffer.contents().advanced(by: normals.offset)
            for i in 0..<normals.count {
                let n = normalPointer.advanced(by: i * normals.stride).assumingMemoryBound(to: Float.self)
                let world = transform * SIMD4<Float>(n[0], n[1], n[2], 0)
                text += "vn \(world.x) \(world.y) \(world.z)\n"
                flushIfNeeded()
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
                        let i = vertexBase + index(face, corner) + 1
                        line += " \(i)//\(i)"
                    }
                    text += line + "\n"
                    flushIfNeeded()
                }
            }

            stats.vertices += vertices.count
            stats.faces += faces.count
        }

        flushIfNeeded(force: true)
        return stats
    }
}
