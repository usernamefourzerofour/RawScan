import Foundation
import Combine
import AVFoundation
import CoreMedia
import CoreMotion

/// Front TrueDepth capture: unfiltered depth maps + colour frames + calibration + phone attitude.
/// No meshing on the phone.
final class TrueDepthRecorder: NSObject, ObservableObject, AVCaptureDataOutputSynchronizerDelegate {
    enum State: Equatable {
        case configuring, ready, recording, finishing, failed(String)
    }

    @Published private(set) var state: State = .configuring
    @Published private(set) var frameCount = 0

    let session = AVCaptureSession()
    /// Seconds between saved frames (5 per second by default).
    var frameInterval: TimeInterval = 0.2

    private let folder: URL
    private let videoOutput = AVCaptureVideoDataOutput()
    private let depthOutput = AVCaptureDepthDataOutput()
    private var synchronizer: AVCaptureDataOutputSynchronizer?
    private let captureQueue = DispatchQueue(label: "rawscan.truedepth.capture")
    private let motion = CMMotionManager()

    // Camera callbacks and frame commits share this serial background queue. Slow storage
    // drops late sensor callbacks instead of accumulating an unbounded queue of frame buffers.
    private var isRecording = false
    private var lastFrameTime: Double = 0
    private var skippedFramePairs = 0
    private var wroteCalibration = false
    private var framesWriter: JSONLinesWriter?
    private var startedAt = Date()

    init(folder: URL) {
        self.folder = folder
        super.init()
    }

    // MARK: - Setup

    func configure() {
        guard state == .configuring else { return }
        captureQueue.async {
            guard !self.session.isRunning else { return }
            do {
                try self.configureSession()
                self.session.startRunning()
                guard self.session.isRunning else {
                    throw SetupError(errorDescription: String(localized: "The camera could not start."))
                }
                if self.motion.isDeviceMotionAvailable {
                    self.motion.deviceMotionUpdateInterval = 1.0 / 30.0
                    self.motion.startDeviceMotionUpdates(using: .xArbitraryZVertical)
                }
                DispatchQueue.main.async { self.state = .ready }
            } catch {
                self.stopAfterFailure(error)
            }
        }
    }

    private struct SetupError: LocalizedError {
        var errorDescription: String?
    }

    private func configureSession() throws {
        guard let device = AVCaptureDevice.default(.builtInTrueDepthCamera, for: .video, position: .front) else {
            throw SetupError(errorDescription: String(localized: "This iPhone has no TrueDepth camera."))
        }
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.sessionPreset = .vga640x480

        let input = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(input) else { throw SetupError(errorDescription: String(localized: "Cannot add camera input.")) }
        session.addInput(input)

        videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        videoOutput.alwaysDiscardsLateVideoFrames = true
        guard session.canAddOutput(videoOutput) else { throw SetupError(errorDescription: String(localized: "Cannot add video output.")) }
        session.addOutput(videoOutput)

        depthOutput.isFilteringEnabled = false // Keep raw depth, holes included.
        depthOutput.alwaysDiscardsLateDepthData = true
        guard session.canAddOutput(depthOutput) else { throw SetupError(errorDescription: String(localized: "Cannot add depth output.")) }
        session.addOutput(depthOutput)
        depthOutput.connection(with: .depthData)?.isEnabled = true

        // Prefer the largest Float32 depth format the current video format offers.
        let depthFormats = device.activeFormat.supportedDepthDataFormats
        let float32 = depthFormats.filter {
            CMFormatDescriptionGetMediaSubType($0.formatDescription) == kCVPixelFormatType_DepthFloat32
        }
        let best = float32.max {
            CMVideoFormatDescriptionGetDimensions($0.formatDescription).width
                < CMVideoFormatDescriptionGetDimensions($1.formatDescription).width
        }
        if let best {
            try device.lockForConfiguration()
            device.activeDepthDataFormat = best
            device.unlockForConfiguration()
        }

        let synchronizer = AVCaptureDataOutputSynchronizer(dataOutputs: [videoOutput, depthOutput])
        synchronizer.setDelegate(self, queue: captureQueue)
        self.synchronizer = synchronizer
    }

    // MARK: - Recording

    func record() {
        guard state == .ready else { return }
        state = .recording
        captureQueue.async {
            do {
                guard self.session.isRunning else {
                    throw SetupError(errorDescription: String(localized: "The camera is not running."))
                }
                try FileManager.default.createDirectory(at: self.folder.appendingPathComponent("frames"),
                                                        withIntermediateDirectories: false)
                self.framesWriter = try JSONLinesWriter(url: self.folder.appendingPathComponent("frames.jsonl"),
                                                        queue: self.captureQueue)
                self.startedAt = Date()
                self.isRecording = true
            } catch {
                self.stopAfterFailure(error)
            }
        }
    }

    private func stopAfterFailure(_ error: Error) {
        isRecording = false
        try? framesWriter?.closeOnQueue()
        framesWriter = nil
        // Let any active synchronizer callback return before stopping the session.
        captureQueue.async { self.stopHardware() }
        DispatchQueue.main.async { self.state = .failed(error.localizedDescription) }
    }

    func cancel() {
        captureQueue.async {
            self.isRecording = false
            try? self.framesWriter?.closeOnQueue()
            self.framesWriter = nil
            self.stopHardware()
        }
    }

    func finish(completion: @escaping (Result<CaptureResult, Error>) -> Void) {
        state = .finishing
        captureQueue.async {
            self.isRecording = false
            let duration = Date().timeIntervalSince(self.startedAt)
            self.stopHardware()
            do {
                guard let writer = self.framesWriter else { throw CocoaError(.fileWriteUnknown) }
                self.framesWriter = nil
                try writer.closeOnQueue()
                guard writer.count > 0 else {
                    throw SetupError(errorDescription: String(localized: "No synchronized colour and depth frames were saved."))
                }
                var files = [
                    ScanFile(path: "frames.jsonl", description: "One line per frame: file names, sizes, depth quality, phone attitude."),
                    ScanFile(path: "frames/", description: "Colour JPEGs and raw Float32 depth maps (meters)."),
                ]
                if self.wroteCalibration {
                    files.append(ScanFile(path: "calibration.json", description: "TrueDepth intrinsics, extrinsics and lens distortion."))
                }
                var stats = ["frames": writer.count]
                if self.skippedFramePairs > 0 { stats["skippedFramePairs"] = self.skippedFramePairs }
                let result = CaptureResult(
                    folder: self.folder,
                    mode: .trueDepth,
                    startedAt: self.startedAt,
                    duration: duration,
                    coordinateSystem: "Camera space of each frame (AVFoundation: +X right, +Y down, +Z forward in sensor orientation), meters. No world registration.",
                    files: files,
                    stats: stats
                )
                DispatchQueue.main.async { completion(.success(result)) }
            } catch {
                DispatchQueue.main.async { completion(.failure(error)) }
            }
        }
    }

    private func stopHardware() {
        if session.isRunning { session.stopRunning() }
        motion.stopDeviceMotionUpdates()
    }

    // MARK: - AVCaptureDataOutputSynchronizerDelegate (captureQueue)

    private struct FrameLine: Encodable {
        var index: Int
        var timestamp: Double
        var color: String
        var depth: String
        var colorWidth: Int
        var colorHeight: Int
        var depthWidth: Int
        var depthHeight: Int
        var depthDataQuality: String
        var depthDataAccuracy: String
        var attitude: [Double]?
        var gravity: [Double]?
    }

    func dataOutputSynchronizer(_ synchronizer: AVCaptureDataOutputSynchronizer,
                                didOutput synchronizedDataCollection: AVCaptureSynchronizedDataCollection) {
        guard let syncedDepth = synchronizedDataCollection.synchronizedData(for: depthOutput) as? AVCaptureSynchronizedDepthData,
              let syncedVideo = synchronizedDataCollection.synchronizedData(for: videoOutput) as? AVCaptureSynchronizedSampleBufferData,
              !syncedDepth.depthDataWasDropped, !syncedVideo.sampleBufferWasDropped,
              let colorBuffer = CMSampleBufferGetImageBuffer(syncedVideo.sampleBuffer) else { return }
        sendWatchPreview(color: colorBuffer, depth: syncedDepth.depthData)
        guard isRecording, let writer = framesWriter else { return }

        let timestamp = syncedDepth.timestamp.seconds
        guard timestamp.isFinite, timestamp - lastFrameTime >= frameInterval else { return }
        lastFrameTime = timestamp

        var depthData = syncedDepth.depthData
        if depthData.depthDataType != kCVPixelFormatType_DepthFloat32 {
            depthData = depthData.converting(toDepthDataType: kCVPixelFormatType_DepthFloat32)
        }
        let index = writer.count + 1
        let name = String(format: "%06d", index)
        let depthMap = depthData.depthDataMap
        let depthBytes = CaptureIO.packedBytes(of: depthMap, bytesPerPixel: 4)
        guard depthBytes.count == CVPixelBufferGetWidth(depthMap) * CVPixelBufferGetHeight(depthMap) * 4,
              !depthBytes.isEmpty, let jpeg = CaptureIO.jpegData(from: colorBuffer), !jpeg.isEmpty else {
            skippedFramePairs += 1
            return
        }

        var attitude: [Double]?
        var gravity: [Double]?
        if let deviceMotion = motion.deviceMotion {
            let q = deviceMotion.attitude.quaternion
            attitude = [q.x, q.y, q.z, q.w]
            gravity = [deviceMotion.gravity.x, deviceMotion.gravity.y, deviceMotion.gravity.z]
        }

        let line = FrameLine(
            index: index,
            timestamp: timestamp,
            color: "frames/color_\(name).jpg",
            depth: "frames/depth_\(name).bin",
            colorWidth: CVPixelBufferGetWidth(colorBuffer),
            colorHeight: CVPixelBufferGetHeight(colorBuffer),
            depthWidth: CVPixelBufferGetWidth(depthMap),
            depthHeight: CVPixelBufferGetHeight(depthMap),
            depthDataQuality: depthData.depthDataQuality == .high ? "high" : "low",
            depthDataAccuracy: depthData.depthDataAccuracy == .absolute ? "absolute" : "relative",
            attitude: attitude,
            gravity: gravity
        )

        do {
            if !wroteCalibration, let calibration = depthData.cameraCalibrationData {
                try writeCalibration(calibration)
                wroteCalibration = true
            }
            try writer.appendOnQueue(line, files: [
                (folder.appendingPathComponent(line.color), jpeg),
                (folder.appendingPathComponent(line.depth), depthBytes)
            ])
            DispatchQueue.main.async { self.frameCount = index }
        } catch {
            stopAfterFailure(error)
        }
    }

    /// A small preview for the Apple Watch live viewer; never saved. The front camera's images are shown
    /// mirrored and upright for a phone in portrait.
    private func sendWatchPreview(color: CVPixelBuffer, depth: AVDepthData) {
        let link = WatchLink.shared
        guard link.wantsPreview else { return }
        let data: Data?
        switch link.previewKind {
        case .color:
            data = WatchPreview.color(from: color, orientation: .leftMirrored)
        case .depth:
            let float32 = depth.depthDataType == kCVPixelFormatType_DepthFloat32
                ? depth : depth.converting(toDepthDataType: kCVPixelFormatType_DepthFloat32)
            data = WatchPreview.depth(from: float32.depthDataMap, orientation: .leftMirrored)
        }
        if let data { link.sendPreview(data) }
    }

    private struct CalibrationFile: Encodable {
        var intrinsicMatrix: [Float]
        var intrinsicMatrixReferenceDimensions: [Double]
        var extrinsicMatrix: [Float]
        var pixelSize: Float
        var lensDistortionCenter: [Double]
        var lensDistortionLookupTable: [Float]
        var inverseLensDistortionLookupTable: [Float]
    }

    private func writeCalibration(_ calibration: AVCameraCalibrationData) throws {
        func floats(_ data: Data?) -> [Float] {
            guard let data else { return [] }
            return data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        }
        let file = CalibrationFile(
            intrinsicMatrix: CaptureIO.rowMajor(calibration.intrinsicMatrix),
            intrinsicMatrixReferenceDimensions: [Double(calibration.intrinsicMatrixReferenceDimensions.width),
                                                 Double(calibration.intrinsicMatrixReferenceDimensions.height)],
            extrinsicMatrix: CaptureIO.rowMajor(calibration.extrinsicMatrix),
            pixelSize: calibration.pixelSize,
            lensDistortionCenter: [Double(calibration.lensDistortionCenter.x), Double(calibration.lensDistortionCenter.y)],
            lensDistortionLookupTable: floats(calibration.lensDistortionLookupTable),
            inverseLensDistortionLookupTable: floats(calibration.inverseLensDistortionLookupTable)
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let url = folder.appendingPathComponent("calibration.json")
        try encoder.encode(file).write(to: url, options: .atomic)
    }
}
