import Foundation
import ARKit
import RealityKit

/// How often LiDAR mode takes full-resolution photos by itself. The camera button works with every setting.
enum PhotoRate: String, CaseIterable, Identifiable {
    case manual, few, normal, many

    var id: String { rawValue }

    var label: String {
        switch self {
        case .manual: String(localized: "Manual")
        case .few: String(localized: "Few")
        case .normal: String(localized: "Normal")
        case .many: String(localized: "Many")
        }
    }

    var caption: String {
        switch self {
        case .manual: String(localized: "Only when you tap the camera.")
        case .few: String(localized: "About every 2 seconds.")
        case .normal: String(localized: "About every second.")
        case .many: String(localized: "About twice a second.")
        }
    }

    /// Automatic photos per second, roughly, for the size estimate.
    var photosPerSecond: Double {
        switch self {
        case .manual: 0
        case .few: 0.5
        case .normal: 1
        case .many: 2
        }
    }

    /// Shortest time between automatic photos (seconds), and how far the phone must have moved or turned since
    /// the last photo (meters, radians). nil: no automatic photos.
    var automatic: (interval: TimeInterval, move: Float, turn: Float)? {
        switch self {
        case .manual: return nil
        case .few: return (1.8, 0.15, 10 * .pi / 180)
        case .normal: return (0.8, 0.08, 6 * .pi / 180)
        case .many: return (0.4, 0.04, 3 * .pi / 180)
        }
    }
}

/// The resolution of LiDAR mode's photos. Both are taken by the camera at that size; nothing is scaled.
enum PhotoResolution: String, CaseIterable, Identifiable {
    /// ARKit high-resolution frame capture (12 MP on current iPhones).
    case full
    /// The camera stream ARKit tracks with (1920×1440): smaller files, no switch to high-resolution capture.
    case stream

    var id: String { rawValue }

    var label: String {
        switch self {
        case .full: String(localized: "12 MP")
        case .stream: String(localized: "2 MP")
        }
    }

    /// Rough JPEG size of one photo, for the size estimate.
    var megabytesPerPhoto: Double {
        switch self {
        case .full: 5
        case .stream: 1
        }
    }
}

/// LiDAR capture: ARKit scene reconstruction plus a keyframe (image, depth, confidence, pose) about once a second,
/// and sharp full-resolution photos with their pose (ARKit high-resolution frame capture).
final class LiDARMeshSession: NSObject, ObservableObject, ARSessionDelegate {
    enum State: Equatable {
        case ready, recording, exporting, failed(String)
    }

    @Published private(set) var state: State = .ready
    @Published private(set) var trackingText = ""
    @Published private(set) var keyframeCount = 0
    @Published private(set) var meshAnchorCount = 0
    /// Full-resolution photos saved in this recording.
    @Published private(set) var photoCount = 0
    /// Viewfinder guide for automatic photos: whether the phone moves slowly enough for a sharp photo.
    enum PhotoGuide { case hidden, steady, tooFast }
    @Published private(set) var photoGuide: PhotoGuide = .hidden

    let arView = ARView(frame: .zero, cameraMode: .ar, automaticallyConfigureSession: false)
    var captureKeyframes = true
    var keyframeInterval: TimeInterval = 1.0
    var photoRate: PhotoRate = .normal
    var photoResolution: PhotoResolution = .full

    private let folder: URL
    private let ioQueue = DispatchQueue(label: "rawscan.lidar.io")
    private var framesWriter: JSONLinesWriter?
    private var lastKeyframeTime: TimeInterval = 0
    private var startedAt = Date()

    // Full-resolution photos. Taken automatically at `photoRate` while the phone moves slowly and has
    // moved or turned since the last photo, or by hand with `takePhoto()`. Only one capture runs at a time.
    private var photosWriter: JSONLinesWriter?
    /// Draws the live mesh: a magenta net, lime where it is already in a photo.
    private var coverage: PhotoCoverage!
    private var lastCoverageRefresh: TimeInterval = 0
    private var photoInFlight = false
    private var lastPhotoTimestamp: TimeInterval = 0
    private var lastPhotoTransform: simd_float4x4?
    private var previousTransform: simd_float4x4?
    private var previousTimestamp: TimeInterval = 0
    /// Smoothed camera speed (meters per second, radians per second); single frame-to-frame values jitter too much.
    private var smoothedSpeed: Float?
    private var smoothedAngularSpeed: Float = 0

    /// Automatic photos are only taken below these smoothed speeds, to avoid motion blur.
    private let steadySpeed: Float = 0.3
    private let steadyAngularSpeed: Float = 0.6

    init(folder: URL) {
        self.folder = folder
        super.init()
        arView.session.delegate = self
        coverage = PhotoCoverage(arView: arView)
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
        lastPhotoTimestamp = 0
        lastPhotoTransform = nil
        smoothedSpeed = nil
        coverage.reset()
        photoCount = 0
        if captureKeyframes {
            try? FileManager.default.createDirectory(at: folder.appendingPathComponent("keyframes"),
                                                     withIntermediateDirectories: true)
            try? FileManager.default.createDirectory(at: folder.appendingPathComponent("photos"),
                                                     withIntermediateDirectories: true)
            framesWriter = JSONLinesWriter(url: folder.appendingPathComponent("frames.jsonl"), queue: ioQueue)
            photosWriter = JSONLinesWriter(url: folder.appendingPathComponent("photos.jsonl"), queue: ioQueue)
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
        // The video format Apple recommends for full-resolution photos during the session.
        if captureKeyframes, photoResolution == .full,
           let format = ARWorldTrackingConfiguration.recommendedVideoFormatForHighResolutionFrameCapturing {
            configuration.videoFormat = format
        }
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
        let photos = photoCount
        let folder = self.folder
        let startedAt = self.startedAt
        // Waits for queued keyframe lines, then closes frames.jsonl (must not run on ioQueue itself).
        framesWriter?.close()
        framesWriter = nil
        // A photo that arrives after this is dropped.
        photosWriter?.close()
        photosWriter = nil
        photoGuide = .hidden
        coverage.reset()

        ioQueue.async {
            do {
                let stats = try MeshExporter.writeOBJ(anchors: anchors, to: folder.appendingPathComponent("mesh.obj"))
                var files = [ScanFile(path: "mesh.obj", description: "Raw ARKit mesh in world coordinates (meters), grouped by classification.")]
                if keyframes > 0 {
                    files.append(ScanFile(path: "frames.jsonl", description: "One line per keyframe: pose, intrinsics and file names."))
                    files.append(ScanFile(path: "keyframes/", description: "Keyframe images (JPEG), LiDAR depth (Float32) and confidence (UInt8)."))
                }
                if photos > 0 {
                    files.append(ScanFile(path: "photos.jsonl", description: "One line per full-resolution photo: pose, intrinsics, file names and the nearest keyframe."))
                    files.append(ScanFile(path: "photos/", description: "Full-resolution photos (JPEG) from the wide camera, taken during the scan."))
                } else {
                    // Created at the start of the recording when photos are on; nothing was written to it.
                    try? FileManager.default.removeItem(at: folder.appendingPathComponent("photos.jsonl"))
                    try? FileManager.default.removeItem(at: folder.appendingPathComponent("photos"))
                }
                let result = CaptureResult(
                    folder: folder,
                    mode: .lidarMesh,
                    startedAt: startedAt,
                    duration: duration,
                    coordinateSystem: "ARKit world: right-handed, Y up (gravity), origin where recording started, meters",
                    files: files,
                    stats: ["meshAnchors": stats.anchors, "vertices": stats.vertices,
                            "faces": stats.faces, "keyframes": keyframes, "photos": photos]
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
        // The live mesh is drawn by `coverage` (magenta, lime where photographed), also without photos.
        if state == .recording, frame.timestamp - lastCoverageRefresh >= 0.5 {
            lastCoverageRefresh = frame.timestamp
            coverage.refresh()
        }
        guard state == .recording, captureKeyframes, case .normal = frame.camera.trackingState else {
            previousTransform = nil
            smoothedSpeed = nil
            setPhotoGuide(.hidden)
            return
        }
        if frame.timestamp - lastKeyframeTime >= keyframeInterval {
            lastKeyframeTime = frame.timestamp
            saveKeyframe(frame)
        }
        updateSpeed(transform: frame.camera.transform, timestamp: frame.timestamp)
        updatePhotoGuide()
        if shouldTakeAutomaticPhoto(transform: frame.camera.transform, timestamp: frame.timestamp) {
            capturePhoto(trigger: "auto")
        }
    }

    func session(_ session: ARSession, didAdd anchors: [ARAnchor]) {
        guard state == .recording else { return }
        coverage.update(anchors.compactMap { $0 as? ARMeshAnchor })
    }

    func session(_ session: ARSession, didUpdate anchors: [ARAnchor]) {
        guard state == .recording else { return }
        coverage.update(anchors.compactMap { $0 as? ARMeshAnchor })
    }

    func session(_ session: ARSession, didRemove anchors: [ARAnchor]) {
        coverage.remove(anchors.compactMap { $0 as? ARMeshAnchor }.map(\.identifier))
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

    // MARK: - Full-resolution photos

    /// Takes a full-resolution photo now (the shutter button). Ignored while another photo is being taken.
    func takePhoto() {
        capturePhoto(trigger: "manual")
    }

    /// Tracks a smoothed camera speed from the camera pose of consecutive frames.
    private func updateSpeed(transform: simd_float4x4, timestamp: TimeInterval) {
        defer {
            previousTransform = transform
            previousTimestamp = timestamp
        }
        guard let previous = previousTransform else { return }
        let dt = Float(timestamp - previousTimestamp)
        guard dt > 0 else { return }
        let speed = Self.distance(previous, transform) / dt
        let angularSpeed = Self.angle(previous, transform) / dt
        // Exponential average over roughly the last 0.2 s at 60 fps.
        let k: Float = 0.08
        if let smoothed = smoothedSpeed {
            smoothedSpeed = smoothed + k * (speed - smoothed)
            smoothedAngularSpeed += k * (angularSpeed - smoothedAngularSpeed)
        } else {
            smoothedSpeed = speed
            smoothedAngularSpeed = angularSpeed
        }
    }

    /// Too fast above the photo limits; steady again only clearly below them, so the guide does not flicker.
    private func updatePhotoGuide() {
        guard photoRate.automatic != nil, photosWriter != nil, let smoothedSpeed else {
            setPhotoGuide(.hidden)
            return
        }
        if smoothedSpeed >= steadySpeed || smoothedAngularSpeed >= steadyAngularSpeed {
            setPhotoGuide(.tooFast)
        } else if photoGuide != .tooFast
                    || (smoothedSpeed < 0.8 * steadySpeed && smoothedAngularSpeed < 0.8 * steadyAngularSpeed) {
            setPhotoGuide(.steady)
        }
    }

    private func setPhotoGuide(_ guide: PhotoGuide) {
        if photoGuide != guide { photoGuide = guide }
    }

    private func shouldTakeAutomaticPhoto(transform: simd_float4x4, timestamp: TimeInterval) -> Bool {
        guard !photoInFlight, photosWriter != nil, let rate = photoRate.automatic,
              let smoothedSpeed, smoothedSpeed < steadySpeed, smoothedAngularSpeed < steadyAngularSpeed,
              timestamp - lastPhotoTimestamp >= rate.interval else { return false }
        guard let last = lastPhotoTransform else { return true }
        return Self.distance(last, transform) >= rate.move || Self.angle(last, transform) >= rate.turn
    }

    private func capturePhoto(trigger: String) {
        guard state == .recording, photosWriter != nil, !photoInFlight else { return }
        photoInFlight = true
        switch photoResolution {
        case .full:
            arView.session.captureHighResolutionFrame { [weak self] frame, _ in
                DispatchQueue.main.async { self?.savePhoto(frame, trigger: trigger) }
            }
        case .stream:
            // The current camera frame as it is; savePhoto copies what it needs right away.
            savePhoto(arView.session.currentFrame, trigger: trigger)
        }
    }

    private struct PhotoLine: Encodable {
        var index: Int
        var timestamp: Double
        var trigger: String
        var image: String
        var imageWidth: Int
        var imageHeight: Int
        var cameraImageWidth: Int
        var cameraImageHeight: Int
        var depth: String?
        var confidence: String?
        var depthWidth: Int?
        var depthHeight: Int?
        var intrinsics: [Float]
        var cameraTransform: [Float]
        var nearestKeyframe: Int?
    }

    private func savePhoto(_ frame: ARFrame?, trigger: String) {
        photoInFlight = false
        guard let frame, state == .recording, let writer = photosWriter else { return }
        photoCount += 1
        let index = photoCount
        let name = String(format: "%06d", index)
        lastPhotoTimestamp = frame.timestamp
        lastPhotoTransform = frame.camera.transform

        // The full-resolution image is kept only until it is encoded on ioQueue; one photo at a time.
        let image = frame.capturedImage
        let imageWidth = CVPixelBufferGetWidth(image)
        let imageHeight = CVPixelBufferGetHeight(image)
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

        let line = PhotoLine(
            index: index,
            timestamp: frame.timestamp,
            trigger: trigger,
            image: "photos/photo_\(name).jpg",
            imageWidth: imageWidth,
            imageHeight: imageHeight,
            cameraImageWidth: Int(frame.camera.imageResolution.width),
            cameraImageHeight: Int(frame.camera.imageResolution.height),
            depth: depthBytes == nil ? nil : "photos/depth_\(name).bin",
            confidence: confidenceBytes == nil ? nil : "photos/confidence_\(name).bin",
            depthWidth: depthSize?.0,
            depthHeight: depthSize?.1,
            intrinsics: CaptureIO.rowMajor(frame.camera.intrinsics),
            cameraTransform: CaptureIO.rowMajor(frame.camera.transform),
            nearestKeyframe: keyframeCount > 0 ? keyframeCount : nil
        )
        writer.append(line)
        coverage.addPhoto(cameraTransform: frame.camera.transform, intrinsics: frame.camera.intrinsics,
                          imageWidth: imageWidth, imageHeight: imageHeight, depth: depthBytes,
                          depthWidth: depthSize?.0 ?? 0, depthHeight: depthSize?.1 ?? 0)

        let folder = self.folder
        ioQueue.async {
            let photos = folder.appendingPathComponent("photos")
            try? CaptureIO.jpegData(from: image, quality: 0.92)?.write(to: photos.appendingPathComponent("photo_\(name).jpg"))
            try? depthBytes?.write(to: photos.appendingPathComponent("depth_\(name).bin"))
            try? confidenceBytes?.write(to: photos.appendingPathComponent("confidence_\(name).bin"))
        }
    }

    private static func distance(_ a: simd_float4x4, _ b: simd_float4x4) -> Float {
        simd_distance(simd_make_float3(a.columns.3), simd_make_float3(b.columns.3))
    }

    /// The angle of the rotation between two camera orientations, in radians.
    private static func angle(_ a: simd_float4x4, _ b: simd_float4x4) -> Float {
        let qa = simd_quatf(a), qb = simd_quatf(b)
        let dot = min(abs(simd_dot(qa.vector, qb.vector)), 1)
        return 2 * acos(dot)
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
