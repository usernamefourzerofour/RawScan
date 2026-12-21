import Foundation
import Combine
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

    /// The last few centimetres to a second angle may be shorter than the usual movement gate.
    /// The time and stability limits still apply, and a stationary failed attempt cannot loop.
    func shouldCapture(elapsed: TimeInterval, distance: Float, turn: Float, steady: Bool,
                       secondAngleReady: Bool) -> Bool {
        guard let rate = automatic, steady, elapsed >= rate.interval else { return false }
        return secondAngleReady || distance >= rate.move || turn >= rate.turn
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
    @Published private(set) var saveWarning = ""
    /// Photos committed to disk, including the corresponding pose row.
    @Published private(set) var photoCount = 0
    /// Motion and saved coverage are independent. Both are shown for manual and automatic photos.
    enum PhotoGuide { case hidden, steady, tooFast }
    @Published private(set) var photoGuide: PhotoGuide = .hidden
    @Published private(set) var coverageGuide: CoverageGuide = .findingMesh

    let arView = ARView(frame: .zero, cameraMode: .ar, automaticallyConfigureSession: false)
    var captureKeyframes = true
    var keyframeInterval: TimeInterval = 1.0
    var photoRate: PhotoRate = .normal
    var photoResolution: PhotoResolution = .full

    private let folder: URL
    private let ioQueue = DispatchQueue(label: "rawscan.lidar.io")
    private var framesWriter: JSONLinesWriter?
    private var lastKeyframeTime: TimeInterval = 0
    private var keyframeInFlight = false
    private var requestedKeyframes = 0
    /// Serial IO queue only. A high-resolution response can arrive after a newer keyframe.
    private var committedKeyframeTimes: [TimeInterval] = []
    private var requestedPhotos = 0
    private var warningID = 0
    private var startedAt = Date()
    private var recordingSpace = RecordingSpace()
    private var previewCutoff: TimeInterval = 0

    // Full-resolution photos. Taken automatically at `photoRate` while the phone moves slowly and has
    // moved or turned since the last photo, or by hand with `takePhoto()`. Only one capture runs at a time.
    private var photosWriter: JSONLinesWriter?
    /// Receives only photos that can also be found by a reader of the exported scan.
    private var coverage: PhotoCoverage!
    private var lastCoverageRefresh: TimeInterval = 0
    private var secondAngle = SecondAngleGate()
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
        coverage.onGuide = { [weak self] guide, count, position in
            guard let self, self.state == .recording, self.meshAnchorCount > 0,
                  count == self.photoCount else { return }
            // Keep the distance moving during a slow JPEG write, but do not arm another shot.
            let next = self.photoInFlight ? guide : self.secondAngle.update(guide, at: position)
            if self.coverageGuide != next { self.coverageGuide = next }
        }
        arView.renderOptions.insert(.disableMotionBlur)
    }

    /// Starts the camera and world tracking only. No mesh is built before `record()`, so everything in
    /// `mesh.obj` was captured during the recording.
    func startPreview() {
        arView.session.run(makeConfiguration(meshing: false), options: [.resetTracking, .removeExistingAnchors])
    }

    /// Keep a tracked preview warm. Only the reconstruction starts here. The live overlay stays
    /// in ARKit world space, while all exported poses and mesh anchors share the new origin.
    func record() {
        guard state == .ready else { return }
        startedAt = Date()
        lastKeyframeTime = 0
        lastPhotoTimestamp = 0
        lastPhotoTransform = nil
        previousTransform = nil
        smoothedSpeed = nil
        coverage.reset()
        coverageGuide = .findingMesh
        secondAngle = SecondAngleGate()
        lastCoverageRefresh = 0
        saveWarning = ""
        keyframeInFlight = false
        photoInFlight = false
        requestedPhotos = 0
        requestedKeyframes = 0
        ioQueue.async { self.committedKeyframeTimes.removeAll() }
        photoCount = 0
        keyframeCount = 0
        meshAnchorCount = 0
        if captureKeyframes {
            do {
                for directory in ["keyframes", "photos"] {
                    try FileManager.default.createDirectory(at: folder.appendingPathComponent(directory),
                                                            withIntermediateDirectories: true)
                }
                framesWriter = try JSONLinesWriter(url: folder.appendingPathComponent("frames.jsonl"), queue: ioQueue)
                photosWriter = try JSONLinesWriter(url: folder.appendingPathComponent("photos.jsonl"), queue: ioQueue)
            } catch {
                framesWriter = nil
                state = .failed(error.localizedDescription)
                return
            }
        }
        let session = arView.session
        let configuration = makeConfiguration(meshing: true)
        let preview = session.currentFrame
        previewCutoff = preview?.timestamp ?? 0
        if let camera = preview?.camera, case .normal = camera.trackingState {
            recordingSpace = RecordingSpace(camera: camera.transform)
            session.run(configuration, options: [.resetSceneReconstruction, .removeExistingAnchors])
        } else {
            recordingSpace = RecordingSpace()
            session.run(configuration, options: [.resetTracking, .removeExistingAnchors, .resetSceneReconstruction])
        }
        state = .recording
    }

    private func makeConfiguration(meshing: Bool) -> ARWorldTrackingConfiguration {
        let configuration = ARWorldTrackingConfiguration()
        configuration.environmentTexturing = .none
        // Scene depth also during the preview, for the Apple Watch live viewer. It is only saved while recording.
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) {
            configuration.frameSemantics.insert(.sceneDepth)
        }
        // Use the same camera format in preview and recording whenever settings are unchanged.
        if captureKeyframes, photoResolution == .full,
           let format = ARWorldTrackingConfiguration.recommendedVideoFormatForHighResolutionFrameCapturing {
            configuration.videoFormat = format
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
        coverage.reset()
        state = .ready
        let frames = framesWriter
        let photos = photosWriter
        framesWriter = nil
        photosWriter = nil
        ioQueue.async {
            try? frames?.closeOnQueue()
            try? photos?.closeOnQueue()
        }
    }

    /// Stops the session and writes mesh.obj. Calls back on the main queue.
    func finish(completion: @escaping (Result<CaptureResult, Error>) -> Void) {
        guard state == .recording else { return }
        state = .exporting
        let anchors = arView.session.currentFrame?.anchors.compactMap { $0 as? ARMeshAnchor } ?? []
        arView.session.pause()
        let duration = Date().timeIntervalSince(startedAt)
        let frames = framesWriter
        let pictures = photosWriter
        let frameRequests = requestedKeyframes
        let photoRequests = requestedPhotos
        let folder = self.folder
        let startedAt = self.startedAt
        let space = recordingSpace
        // Discard late ARKit responses and let queued disk operations finish before closing the lists.
        framesWriter = nil
        photosWriter = nil
        photoGuide = .hidden
        coverage.reset()

        ioQueue.async {
            do {
                try frames?.closeOnQueue()
                try pictures?.closeOnQueue()
                let keyframes = frames?.count ?? 0
                let photos = pictures?.count ?? 0
                let stats = try MeshExporter.writeOBJ(anchors: anchors, to: folder.appendingPathComponent("mesh.obj"),
                                                      space: space)
                var files = [ScanFile(path: "mesh.obj", description: "Raw ARKit mesh in world coordinates (meters), grouped by classification.")]
                if keyframes > 0 {
                    files.append(ScanFile(path: "frames.jsonl", description: "One line per keyframe: pose, intrinsics and file names."))
                    files.append(ScanFile(path: "keyframes/", description: "Keyframe images (JPEG), LiDAR depth (Float32) and confidence (UInt8)."))
                } else if frames != nil {
                    try FileManager.default.removeItem(at: folder.appendingPathComponent("frames.jsonl"))
                    try FileManager.default.removeItem(at: folder.appendingPathComponent("keyframes"))
                }
                if photos > 0 {
                    files.append(ScanFile(path: "photos.jsonl", description: "Saved photos with camera pose, intrinsics, tracking reliability and file paths."))
                    files.append(ScanFile(path: "photos/", description: "Wide-camera JPEGs and associated raw depth and confidence maps where available."))
                } else if pictures != nil {
                    try FileManager.default.removeItem(at: folder.appendingPathComponent("photos.jsonl"))
                    try FileManager.default.removeItem(at: folder.appendingPathComponent("photos"))
                }
                let result = CaptureResult(
                    folder: folder,
                    mode: .lidarMesh,
                    startedAt: startedAt,
                    duration: duration,
                    coordinateSystem: "ARKit world: right-handed, Y up (gravity), origin where recording started, meters",
                    files: files,
                    stats: ["meshAnchors": stats.anchors, "vertices": stats.vertices,
                            "faces": stats.faces, "keyframes": keyframes, "photos": photos,
                            "failedKeyframes": frameRequests - keyframes, "failedPhotos": photoRequests - photos]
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
        guard state != .recording || frame.timestamp > previewCutoff else { return }
        let anchors = frame.anchors.reduce(0) { $0 + ($1 is ARMeshAnchor ? 1 : 0) }
        if anchors != meshAnchorCount {
            meshAnchorCount = anchors
            if anchors == 0 {
                coverageGuide = .findingMesh
                secondAngle = SecondAngleGate()
            }
        }
        sendWatchPreview(frame)
        // Show the mesh even when photo capture is off.
        if state == .recording, anchors > 0, frame.timestamp - lastCoverageRefresh >= 0.25 {
            lastCoverageRefresh = frame.timestamp
            let aim = captureKeyframes ? viewfinderRay() : nil
            if aim == nil, coverageGuide != .findingMesh {
                coverageGuide = .findingMesh
                secondAngle = SecondAngleGate()
            }
            coverage.refresh(aim: aim)
        }
        guard state == .recording, captureKeyframes, case .normal = frame.camera.trackingState else {
            previousTransform = nil
            smoothedSpeed = nil
            setPhotoGuide(.hidden)
            return
        }
        if frame.timestamp - lastKeyframeTime >= keyframeInterval {
            lastKeyframeTime = frame.timestamp
            requestedKeyframes += 1
            if !keyframeInFlight, let writer = framesWriter {
                keyframeInFlight = true
                queueSample(Sample(frame), writer: writer, trigger: nil, reliableTracking: true)
            }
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
        guard state != .exporting else { return }
        if state == .recording { cancel() }
        state = .failed(error.localizedDescription)
    }

    /// Read the actual centre and horizontal direction of the full-screen AR view. Both
    /// points move with the display projection, independent of the sensor's landscape axes.
    private func viewfinderRay() -> CoverageRay? {
        let bounds = arView.bounds
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let offset = CGPoint(x: bounds.midX + bounds.width * 0.25, y: bounds.midY)
        guard !bounds.isEmpty, let ray = arView.ray(through: center),
              let right = arView.ray(through: offset) else { return nil }
        let forward = simd_normalize(ray.direction)
        let sideways = right.direction - forward * simd_dot(forward, right.direction)
        return CoverageRay(origin: ray.origin, direction: forward, screenRight: simd_normalize(sideways))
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
        guard photosWriter != nil, let smoothedSpeed else {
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
        guard !photoInFlight, photosWriter != nil, photoRate.automatic != nil else { return false }
        let distance = lastPhotoTransform.map { Self.distance($0, transform) } ?? .infinity
        let turn = lastPhotoTransform.map { Self.angle($0, transform) } ?? 0
        return photoRate.shouldCapture(elapsed: timestamp - lastPhotoTimestamp, distance: distance,
                                       turn: turn, steady: steady,
                                       secondAngleReady: secondAngle.ready(at: simd_make_float3(transform.columns.3)))
    }

    private var steady: Bool {
        guard let smoothedSpeed else { return false }
        return smoothedSpeed < steadySpeed && smoothedAngularSpeed < steadyAngularSpeed
    }

    private func capturePhoto(trigger: String) {
        guard state == .recording, let writer = photosWriter, !photoInFlight,
              let current = arView.session.currentFrame, current.timestamp > previewCutoff else { return }
        secondAngle.requested(at: simd_make_float3(current.camera.transform.columns.3))
        photoInFlight = true
        requestedPhotos += 1
        // Throttle even failed requests, e.g. if high-resolution capture is temporarily unavailable.
        let steadyAtRequest: Bool
        lastPhotoTimestamp = current.timestamp
        if case .normal = current.camera.trackingState { steadyAtRequest = steady } else { steadyAtRequest = false }
        switch photoResolution {
        case .full:
            arView.session.captureHighResolutionFrame { [weak self] frame, _ in
                // The callback need not run on the main queue. Extract data before crossing queues.
                let sample = frame.map(Sample.init)
                DispatchQueue.main.async {
                    self?.receivePhoto(sample, writer: writer, trigger: trigger, steadyAtRequest: steadyAtRequest)
                }
            }
        case .stream:
            receivePhoto(Sample(current), writer: writer, trigger: trigger,
                         steadyAtRequest: steadyAtRequest)
        }
    }

    private func warn(_ message: String) {
        saveWarning = message
        warningID += 1
        let sequence = warningID
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, self.warningID == sequence else { return }
            self.saveWarning = ""
        }
    }

    private func receivePhoto(_ sample: Sample?, writer: JSONLinesWriter, trigger: String, steadyAtRequest: Bool) {
        // Writer identity also protects a subsequent recording from a stale high-resolution callback.
        guard state == .recording, photosWriter === writer else { return }
        guard let sample, sample.timestamp > previewCutoff else {
            photoInFlight = false
            warn(String(localized: "Photo not captured. Try again."))
            return
        }
        lastPhotoTimestamp = sample.timestamp
        queueSample(sample, writer: writer, trigger: trigger,
                    reliableTracking: sample.normalTracking && steadyAtRequest && steady)
    }

    /// Keep a maximum of one camera buffer per stream while the serial IO queue encodes its JPEG.
    /// The ARFrame and scene depth buffers are released immediately.
    private struct Sample {
        let image: CVPixelBuffer
        let timestamp: TimeInterval
        let transform: simd_float4x4
        let intrinsics: simd_float3x3
        let cameraWidth: Int
        let cameraHeight: Int
        let normalTracking: Bool
        let depth: Data?
        let confidence: Data?
        let depthWidth: Int
        let depthHeight: Int

        init(_ frame: ARFrame) {
            image = frame.capturedImage
            timestamp = frame.timestamp
            transform = frame.camera.transform
            intrinsics = frame.camera.intrinsics
            cameraWidth = Int(frame.camera.imageResolution.width)
            cameraHeight = Int(frame.camera.imageResolution.height)
            if case .normal = frame.camera.trackingState { normalTracking = true } else { normalTracking = false }
            let map = frame.sceneDepth?.depthMap
            let w = map.map { CVPixelBufferGetWidth($0) } ?? 0
            let h = map.map { CVPixelBufferGetHeight($0) } ?? 0
            let bytes = map.map { CaptureIO.packedBytes(of: $0, bytesPerPixel: 4) }
            if w > 0, h > 0, let bytes, bytes.count == w * h * 4 {
                depth = bytes
                depthWidth = w
                depthHeight = h
                if let c = frame.sceneDepth?.confidenceMap,
                   CVPixelBufferGetWidth(c) == w, CVPixelBufferGetHeight(c) == h {
                    let values = CaptureIO.packedBytes(of: c, bytesPerPixel: 1)
                    confidence = values.count == w * h ? values : nil
                } else {
                    confidence = nil
                }
            } else {
                depth = nil
                confidence = nil
                depthWidth = 0
                depthHeight = 0
            }
        }
    }

    /// The two JSONL formats share camera data. Optional fields absent in one stream stay omitted.
    private struct ImageLine: Encodable {
        let index: Int
        let timestamp: Double
        let trigger: String?
        let image: String
        let imageWidth: Int
        let imageHeight: Int
        let cameraImageWidth: Int?
        let cameraImageHeight: Int?
        let depth: String?
        let confidence: String?
        let depthWidth: Int?
        let depthHeight: Int?
        let intrinsics: [Float]
        let cameraTransform: [Float]
        let nearestKeyframe: Int?
        let trackingState: String?
        let reliableTracking: Bool?
    }

    private func queueSample(_ sample: Sample, writer: JSONLinesWriter, trigger: String?, reliableTracking: Bool) {
        let photo = trigger != nil
        let folder = self.folder
        let exportPose = recordingSpace.transform(sample.transform)
        ioQueue.async {
            let index = writer.count + 1
            let name = String(format: "%06d", index)
            let prefix = photo ? "photos" : "keyframes"
            let preceding = photo ? self.committedKeyframeTimes.lastIndex(where: { $0 <= sample.timestamp }) : nil
            let line = ImageLine(
                index: index, timestamp: sample.timestamp, trigger: trigger,
                image: photo ? "photos/photo_\(name).jpg" : "keyframes/image_\(name).jpg",
                imageWidth: CVPixelBufferGetWidth(sample.image), imageHeight: CVPixelBufferGetHeight(sample.image),
                cameraImageWidth: photo ? sample.cameraWidth : nil, cameraImageHeight: photo ? sample.cameraHeight : nil,
                depth: sample.depth == nil ? nil : "\(prefix)/depth_\(name).bin",
                confidence: sample.confidence == nil ? nil : "\(prefix)/confidence_\(name).bin",
                depthWidth: sample.depth == nil ? nil : sample.depthWidth,
                depthHeight: sample.depth == nil ? nil : sample.depthHeight,
                intrinsics: CaptureIO.rowMajor(sample.intrinsics), cameraTransform: CaptureIO.rowMajor(exportPose),
                nearestKeyframe: preceding.map { $0 + 1 }, trackingState: photo ? nil : "normal",
                reliableTracking: photo ? reliableTracking : nil
            )
            do {
                guard let jpeg = CaptureIO.jpegData(from: sample.image, quality: photo ? 0.92 : 0.9) else {
                    throw CocoaError(.fileWriteUnknown)
                }
                var files = [(folder.appendingPathComponent(line.image), jpeg)]
                if let path = line.depth, let data = sample.depth {
                    files.append((folder.appendingPathComponent(path), data))
                }
                if let path = line.confidence, let data = sample.confidence {
                    files.append((folder.appendingPathComponent(path), data))
                }
                try writer.appendOnQueue(line, files: files)
                if !photo { self.committedKeyframeTimes.append(sample.timestamp) }
            } catch {
                DispatchQueue.main.async {
                    guard self.state == .recording else { return }
                    if photo, self.photosWriter === writer {
                        self.photoInFlight = false
                        self.warn(String(localized: "Photo not saved. Check storage."))
                    } else if !photo, self.framesWriter === writer {
                        self.keyframeInFlight = false
                        self.warn(String(localized: "Keyframe not saved. Check storage."))
                    }
                }
                return
            }
            DispatchQueue.main.async {
                guard self.state == .recording else { return }
                if photo, self.photosWriter === writer {
                    self.photoInFlight = false
                    self.photoCount = index
                    self.lastPhotoTransform = sample.transform
                    if sample.depth == nil || sample.confidence == nil {
                        self.warn(String(localized: "Photo saved without usable depth. Try another view."))
                    } else if !reliableTracking {
                        self.warn(String(localized: "Photo saved. Hold still and retake for coverage."))
                    }
                    self.coverage.addPhoto(cameraTransform: sample.transform, intrinsics: sample.intrinsics,
                                           imageWidth: sample.cameraWidth, imageHeight: sample.cameraHeight,
                                           depth: sample.depth, confidence: sample.confidence,
                                           depthWidth: sample.depthWidth, depthHeight: sample.depthHeight,
                                           reliableTracking: reliableTracking)
                } else if !photo, self.framesWriter === writer {
                    self.keyframeInFlight = false
                    self.keyframeCount = index
                }
            }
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
}
