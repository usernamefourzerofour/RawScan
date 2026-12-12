import Foundation
import ARKit
import RealityKit

/// LiDAR capture: ARKit scene reconstruction plus a keyframe (image, depth, confidence, pose) about once a second.
final class LiDARMeshSession: NSObject, ObservableObject, ARSessionDelegate {
    enum State: Equatable {
        case ready, recording, exporting, failed(String)
    }

    @Published private(set) var state: State = .ready
    @Published private(set) var trackingText = ""
    @Published private(set) var keyframeCount = 0
    @Published private(set) var meshAnchorCount = 0

    let arView = ARView(frame: .zero, cameraMode: .ar, automaticallyConfigureSession: false)
    var captureKeyframes = true
    var keyframeInterval: TimeInterval = 1.0

    private let folder: URL
    private let ioQueue = DispatchQueue(label: "rawscan.lidar.io")
    private var framesWriter: JSONLinesWriter?
    private var lastKeyframeTime: TimeInterval = 0
    private var startedAt = Date()

    init(folder: URL) {
        self.folder = folder
        super.init()
        arView.session.delegate = self
        arView.debugOptions.insert(.showSceneUnderstanding)
        arView.renderOptions.insert(.disableMotionBlur)
    }

    /// Starts the camera and world tracking only. No mesh is built before `record()`, so everything in
    /// `mesh.obj` was captured during the recording.
    func startPreview() {
        arView.session.run(makeConfiguration(meshing: false), options: [.resetTracking, .removeExistingAnchors])
    }

    /// Restarts the session with scene reconstruction: tracking and the mesh start from zero here, so the
    /// world origin is where the phone is when recording starts.
    func record() {
        startedAt = Date()
        lastKeyframeTime = 0
        if captureKeyframes {
            try? FileManager.default.createDirectory(at: folder.appendingPathComponent("keyframes"),
                                                     withIntermediateDirectories: true)
            framesWriter = JSONLinesWriter(url: folder.appendingPathComponent("frames.jsonl"), queue: ioQueue)
        }
        arView.session.run(makeConfiguration(meshing: true), options: [.resetTracking, .removeExistingAnchors])
        state = .recording
    }

    private func makeConfiguration(meshing: Bool) -> ARWorldTrackingConfiguration {
        let configuration = ARWorldTrackingConfiguration()
        configuration.environmentTexturing = .none
        // Scene depth also during the preview, for the Apple Watch live viewer. It is only saved while recording.
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
            configuration.frameSemantics.insert(.sceneDepth)
        }
        guard meshing else { return configuration }
        if ARWorldTrackingConfiguration.supportsSceneReconstruction(.meshWithClassification) {
            configuration.sceneReconstruction = .meshWithClassification
        } else {
            configuration.sceneReconstruction = .mesh
        }
        return configuration
    }

    func cancel() {
        arView.session.pause()
    }

    /// Stops the session and writes mesh.obj. Calls back on the main queue.
    func finish(completion: @escaping (Result<CaptureResult, Error>) -> Void) {
        state = .exporting
        let anchors = arView.session.currentFrame?.anchors.compactMap { $0 as? ARMeshAnchor } ?? []
        arView.session.pause()
        let duration = Date().timeIntervalSince(startedAt)
        let keyframes = keyframeCount
        let folder = self.folder
        let startedAt = self.startedAt
        // Waits for queued keyframe lines, then closes frames.jsonl (must not run on ioQueue itself).
        framesWriter?.close()
        framesWriter = nil

        ioQueue.async {
            do {
                let stats = try MeshExporter.writeOBJ(anchors: anchors, to: folder.appendingPathComponent("mesh.obj"))
                var files = [ScanFile(path: "mesh.obj", description: "Raw ARKit mesh in world coordinates (meters), grouped by classification.")]
                if keyframes > 0 {
                    files.append(ScanFile(path: "frames.jsonl", description: "One line per keyframe: pose, intrinsics and file names."))
                    files.append(ScanFile(path: "keyframes/", description: "Keyframe images (JPEG), LiDAR depth (Float32) and confidence (UInt8)."))
                }
                let result = CaptureResult(
                    folder: folder,
                    mode: .lidarMesh,
                    startedAt: startedAt,
                    duration: duration,
                    coordinateSystem: "ARKit world: right-handed, Y up (gravity), origin where recording started, meters",
                    files: files,
                    stats: ["meshAnchors": stats.anchors, "vertices": stats.vertices,
                            "faces": stats.faces, "keyframes": keyframes]
                )
                DispatchQueue.main.async { completion(.success(result)) }
            } catch {
                DispatchQueue.main.async {
                    self.state = .failed(error.localizedDescription)
                    completion(.failure(error))
                }
            }
        }
    }

    // MARK: - ARSessionDelegate (main queue)

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        let anchors = frame.anchors.reduce(0) { $0 + ($1 is ARMeshAnchor ? 1 : 0) }
        if anchors != meshAnchorCount { meshAnchorCount = anchors }
        sendWatchPreview(frame)
        guard state == .recording, captureKeyframes,
              frame.timestamp - lastKeyframeTime >= keyframeInterval,
              case .normal = frame.camera.trackingState else { return }
        lastKeyframeTime = frame.timestamp
        saveKeyframe(frame)
    }

    func session(_ session: ARSession, cameraDidChangeTrackingState camera: ARCamera) {
        switch camera.trackingState {
        case .normal:
            trackingText = ""
        case .notAvailable:
            trackingText = String(localized: "Tracking not available")
        case .limited(let reason):
            switch reason {
            case .excessiveMotion: trackingText = String(localized: "Move more slowly")
            case .insufficientFeatures: trackingText = String(localized: "Not enough detail – point at something with texture")
            case .initializing: trackingText = String(localized: "Starting…")
            case .relocalizing: trackingText = String(localized: "Relocalizing…")
            @unknown default: trackingText = String(localized: "Tracking limited")
            }
        }
    }

    func session(_ session: ARSession, didFailWithError error: Error) {
        state = .failed(error.localizedDescription)
    }

    // MARK: - Apple Watch preview

    private func sendWatchPreview(_ frame: ARFrame) {
        let link = WatchLink.shared
        guard link.wantsPreview else { return }
        // Rendered right away so the frame is not retained. The back camera's images are landscape-right.
        let data: Data?
        switch link.previewKind {
        case .color: data = WatchPreview.color(from: frame.capturedImage, orientation: .right)
        case .depth: data = frame.sceneDepth.flatMap { WatchPreview.depth(from: $0.depthMap, orientation: .right) }
        }
        if let data { link.sendPreview(data) }
    }

    // MARK: - Keyframes

    private struct KeyframeLine: Encodable {
        var index: Int
        var timestamp: Double
        var image: String
        var depth: String?
        var confidence: String?
        var imageWidth: Int
        var imageHeight: Int
        var depthWidth: Int?
        var depthHeight: Int?
        var intrinsics: [Float]
        var cameraTransform: [Float]
        var trackingState: String
    }

    private func saveKeyframe(_ frame: ARFrame) {
        keyframeCount += 1
        let index = keyframeCount
        let name = String(format: "%06d", index)

        // Copy everything out of the ARFrame here so ARKit can reuse its buffers.
        let image = frame.capturedImage
        let imageWidth = CVPixelBufferGetWidth(image)
        let imageHeight = CVPixelBufferGetHeight(image)
        let jpeg = CaptureIO.jpegData(from: image)
        var depthBytes: Data?
        var confidenceBytes: Data?
        var depthSize: (Int, Int)?
        if let depth = frame.sceneDepth {
            depthBytes = CaptureIO.packedBytes(of: depth.depthMap, bytesPerPixel: 4)
            depthSize = (CVPixelBufferGetWidth(depth.depthMap), CVPixelBufferGetHeight(depth.depthMap))
            if let confidence = depth.confidenceMap {
                confidenceBytes = CaptureIO.packedBytes(of: confidence, bytesPerPixel: 1)
            }
        }

        let line = KeyframeLine(
            index: index,
            timestamp: frame.timestamp,
            image: "keyframes/image_\(name).jpg",
            depth: depthBytes == nil ? nil : "keyframes/depth_\(name).bin",
            confidence: confidenceBytes == nil ? nil : "keyframes/confidence_\(name).bin",
            imageWidth: imageWidth,
            imageHeight: imageHeight,
            depthWidth: depthSize?.0,
            depthHeight: depthSize?.1,
            intrinsics: CaptureIO.rowMajor(frame.camera.intrinsics),
            cameraTransform: CaptureIO.rowMajor(frame.camera.transform),
            trackingState: "normal"
        )

        let folder = self.folder
        ioQueue.async {
            let keyframes = folder.appendingPathComponent("keyframes")
            try? jpeg?.write(to: keyframes.appendingPathComponent("image_\(name).jpg"))
            try? depthBytes?.write(to: keyframes.appendingPathComponent("depth_\(name).bin"))
            try? confidenceBytes?.write(to: keyframes.appendingPathComponent("confidence_\(name).bin"))
        }
        framesWriter?.append(line)
    }
}
