import Foundation
import ARKit
import AVFoundation
import RoomPlan
import UIKit

/// The three capture modes in v1.
enum ScanMode: String, Codable, CaseIterable, Identifiable {
    /// ARKit scene reconstruction with the LiDAR scanner: a raw triangle mesh plus keyframes.
    case lidarMesh
    /// Apple RoomPlan: walls, doors, windows and objects as parametric geometry, plus the raw capture data.
    case roomPlan
    /// Front TrueDepth camera: raw depth maps, colour frames and calibration. No meshing on the phone.
    case trueDepth

    var id: String { rawValue }

    var title: String {
        switch self {
        case .lidarMesh: return String(localized: "LiDAR mesh")
        case .roomPlan: return String(localized: "Room (RoomPlan)")
        case .trueDepth: return String(localized: "TrueDepth object")
        }
    }

    var subtitle: String {
        switch self {
        case .lidarMesh: return String(localized: "Rooms, façades and large objects. Range about 5 m.")
        case .roomPlan: return String(localized: "Walls, doors, windows and furniture as clean geometry.")
        case .trueDepth: return String(localized: "Small objects at 20–50 cm with the front camera.")
        }
    }

    /// Short name for cards and lists.
    var shortTitle: String {
        switch self {
        case .lidarMesh: return String(localized: "LiDAR mesh")
        case .roomPlan: return String(localized: "Room")
        case .trueDepth: return String(localized: "TrueDepth")
        }
    }

    /// What the mode records, in a few words.
    var specs: String {
        switch self {
        case .lidarMesh: return String(localized: "rooms · objects · up to 5 m")
        case .roomPlan: return String(localized: "floor plan · walls · furniture")
        case .trueDepth: return String(localized: "small objects · 20–50 cm")
        }
    }

    var systemImage: String {
        switch self {
        case .lidarMesh: return "cube.transparent"
        case .roomPlan: return "square.split.bottomrightquarter"
        case .trueDepth: return "faceid"
        }
    }

    var isSupported: Bool {
        switch self {
        case .lidarMesh:
            return ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh)
        case .roomPlan:
            return RoomCaptureSession.isSupported
        case .trueDepth:
            return AVCaptureDevice.default(.builtInTrueDepthCamera, for: .video, position: .front) != nil
        }
    }
}

/// A file in a scan folder, described for the AI agent that reads it.
struct ScanFile: Codable, Hashable {
    var path: String
    var description: String
}

struct DeviceInfo: Codable, Hashable {
    /// Hardware identifier such as "iPhone16,1".
    var model: String
    var systemName: String
    var systemVersion: String

    static var current: DeviceInfo {
        var info = utsname()
        uname(&info)
        let model = withUnsafePointer(to: &info.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) { String(cString: $0) }
        }
        return DeviceInfo(model: model,
                          systemName: UIDevice.current.systemName,
                          systemVersion: UIDevice.current.systemVersion)
    }
}

/// Written as `scan.json` in every scan folder. This is the entry point for an agent.
struct ScanMetadata: Codable, Hashable {
    /// 2: adds `lighting`. Version 1 scans have no `lighting` field.
    /// 3: lidarMesh scans can have full-resolution photos (`photos.jsonl`, `photos/`).
    /// 4: standalone LiDAR bases. 5: photo reliability and per-archive manifests on export.
    static let currentVersion = 5
    var formatVersion: Int = ScanMetadata.currentVersion
    var id: UUID
    var name: String
    var mode: ScanMode
    var createdAt: Date
    var durationSeconds: Double
    /// Free text from the user, e.g. room name and reference measurements taken with a tape measure.
    var notes: String
    var units: String = "meters"
    var coordinateSystem: String
    /// Light added by the app during the recording: "ambient" (none), "torch" (rear flash LED, at least
    /// part of the time) or "screen" (white screen at full brightness, TrueDepth). Nil in version 1 scans.
    var lighting: String?
    var device: DeviceInfo
    var appVersion: String
    var files: [ScanFile]
    var stats: [String: Int]
}

/// A scan on disk.
struct ScanRecord: Identifiable, Hashable {
    var metadata: ScanMetadata
    var folder: URL
    var id: UUID { metadata.id }
}

/// What a capture screen hands back when it is done.
struct CaptureResult {
    var folder: URL
    var mode: ScanMode
    var startedAt: Date
    var duration: TimeInterval
    var coordinateSystem: String
    var files: [ScanFile]
    var stats: [String: Int]
    /// See `ScanMetadata.lighting`.
    var lighting = "ambient"
}
