import SwiftUI
import ARKit
import RealityKit
import AVFoundation
import AudioToolbox

// MARK: - LiDAR mesh

struct LiDARCaptureScreen: View {
    @StateObject private var session: LiDARMeshSession
    let onFinish: (CaptureResult) -> Void
    let onCancel: () -> Void
    let onError: (String) -> Void
    @State private var saveKeyframes = true

    init(folder: URL, onFinish: @escaping (CaptureResult) -> Void, onCancel: @escaping () -> Void,
         onError: @escaping (String) -> Void) {
        _session = StateObject(wrappedValue: LiDARMeshSession(folder: folder))
        self.onFinish = onFinish
        self.onCancel = onCancel
        self.onError = onError
    }

    var body: some View {
        ZStack {
            ARViewContainer(arView: session.arView)
                .ignoresSafeArea()

            VStack {
                CaptureTopBar(title: ScanMode.lidarMesh.title, showCancel: session.state != .exporting) {
                    session.cancel()
                    onCancel()
                }
                if !session.trackingText.isEmpty {
                    StatusPill(text: session.trackingText)
                }
                Spacer()

                VStack(spacing: 12) {
                    switch session.state {
                    case .ready:
                        Toggle("Save keyframes (images + depth)", isOn: $saveKeyframes)
                            .padding(.horizontal)
                        Text("Move slowly. Walk along walls and look at the floor and ceiling now and then.")
                            .font(.footnote)
                            .multilineTextAlignment(.center)
                        RecordButton(isRecording: false) {
                            session.captureKeyframes = saveKeyframes
                            session.record()
                        }
                    case .recording:
                        Text("Mesh pieces: \(session.meshAnchorCount) · Keyframes: \(session.keyframeCount)")
                            .font(.footnote.monospacedDigit())
                        RecordButton(isRecording: true) {
                            session.finish { result in
                                switch result {
                                case .success(let capture): onFinish(capture)
                                case .failure(let error): onError(error.localizedDescription)
                                }
                            }
                        }
                    case .exporting:
                        ProgressView("Saving mesh…")
                    case .failed(let message):
                        Text(message).multilineTextAlignment(.center)
                        Button("Close") { onError(message) }
                    }
                }
                .padding()
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
                .padding()
            }
        }
        .onAppear { session.startPreview() }
    }
}

struct ARViewContainer: UIViewRepresentable {
    let arView: ARView
    func makeUIView(context: Context) -> ARView { arView }
    func updateUIView(_ uiView: ARView, context: Context) {}
}

// MARK: - RoomPlan

struct RoomPlanCaptureScreen: View {
    @StateObject private var controller: RoomPlanController
    let onFinish: (CaptureResult) -> Void
    let onCancel: () -> Void
    let onError: (String) -> Void

    init(folder: URL, onFinish: @escaping (CaptureResult) -> Void, onCancel: @escaping () -> Void,
         onError: @escaping (String) -> Void) {
        _controller = StateObject(wrappedValue: RoomPlanController(folder: folder))
        self.onFinish = onFinish
        self.onCancel = onCancel
        self.onError = onError
    }

    var body: some View {
        ZStack {
            RoomCaptureViewRepresentable(controller: controller)
                .ignoresSafeArea()

            VStack {
                CaptureTopBar(title: ScanMode.roomPlan.title, showCancel: true) {
                    controller.cancel()
                    onCancel()
                }
                Spacer()
                Group {
                    switch controller.state {
                    case .ready:
                        ProgressView()
                    case .scanning:
                        Button("Done") { controller.stop() }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.large)
                    case .processing:
                        ProgressView("Processing room…")
                    case .done:
                        Button("Save scan") {
                            do {
                                onFinish(try controller.save())
                            } catch {
                                onError(error.localizedDescription)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                    case .failed(let message):
                        Button("Close") { onError(message) }
                    }
                }
                .padding()
            }
        }
        .onAppear {
            if controller.state == .ready { controller.start() }
        }
    }
}

// MARK: - TrueDepth

struct TrueDepthCaptureScreen: View {
    @StateObject private var recorder: TrueDepthRecorder
    let onFinish: (CaptureResult) -> Void
    let onCancel: () -> Void
    let onError: (String) -> Void

    @State private var seconds = 20
    @State private var countdown: Int?
    @State private var remaining = 0
    @State private var timer: Timer?

    init(folder: URL, onFinish: @escaping (CaptureResult) -> Void, onCancel: @escaping () -> Void,
         onError: @escaping (String) -> Void) {
        _recorder = StateObject(wrappedValue: TrueDepthRecorder(folder: folder))
        self.onFinish = onFinish
        self.onCancel = onCancel
        self.onError = onError
    }

    var body: some View {
        ZStack {
            CameraPreview(session: recorder.session)
                .ignoresSafeArea()

            VStack {
                CaptureTopBar(title: ScanMode.trueDepth.title, showCancel: recorder.state != .finishing) {
                    stopTimer()
                    recorder.cancel()
                    onCancel()
                }
                Spacer()
                if let countdown {
                    Text("\(countdown)")
                        .font(.system(size: 96, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .shadow(radius: 8)
                }
                Spacer()

                VStack(spacing: 12) {
                    switch recorder.state {
                    case .ready:
                        Text("Put the phone down with the screen facing the object, 20–50 cm away, and turn the object slowly. A sound marks start and stop.")
                            .font(.footnote)
                            .multilineTextAlignment(.center)
                        Stepper("Record for \(seconds) s", value: $seconds, in: 5...120, step: 5)
                        RecordButton(isRecording: false) { startCountdown() }
                            .disabled(countdown != nil)
                    case .recording:
                        Text("Frames: \(recorder.frameCount) · \(remaining) s left")
                            .font(.footnote.monospacedDigit())
                        RecordButton(isRecording: true) { finish() }
                    case .finishing:
                        ProgressView("Saving…")
                    case .failed(let message):
                        Text(message).multilineTextAlignment(.center)
                        Button("Close") { onError(message) }
                    }
                }
                .padding()
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
                .padding()
            }
        }
        .onAppear { recorder.configure() }
        .onDisappear { stopTimer() }
    }

    private func startCountdown() {
        countdown = 3
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            guard let value = countdown else { return }
            if value > 1 {
                countdown = value - 1
                AudioServicesPlaySystemSound(1103) // tick
            } else {
                countdown = nil
                stopTimer()
                startRecording()
            }
        }
    }

    private func startRecording() {
        AudioServicesPlaySystemSound(1113) // begin
        remaining = seconds
        recorder.record()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            remaining -= 1
            if remaining <= 0 { finish() }
        }
    }

    private func finish() {
        stopTimer()
        guard recorder.state == .recording else { return }
        AudioServicesPlaySystemSound(1114) // end
        recorder.finish { result in
            switch result {
            case .success(let capture): onFinish(capture)
            case .failure(let error): onError(error.localizedDescription)
            }
        }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }
}

final class PreviewView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
}

struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        return view
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {}
}

// MARK: - Shared controls

struct CaptureTopBar: View {
    let title: String
    let showCancel: Bool
    let onCancel: () -> Void

    var body: some View {
        HStack {
            if showCancel {
                Button("Cancel", role: .cancel, action: onCancel)
                    .buttonStyle(.bordered)
            }
            Spacer()
            Text(title).font(.headline)
            Spacer()
        }
        .padding()
        .background(.ultraThinMaterial)
    }
}

struct StatusPill: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.callout)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.ultraThinMaterial, in: Capsule())
    }
}

struct RecordButton: View {
    let isRecording: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle().strokeBorder(.white, lineWidth: 4).frame(width: 76, height: 76)
                if isRecording {
                    RoundedRectangle(cornerRadius: 6).fill(.red).frame(width: 30, height: 30)
                } else {
                    Circle().fill(.red).frame(width: 60, height: 60)
                }
            }
        }
        .accessibilityLabel(isRecording ? Text("Stop and save") : Text("Start recording"))
    }
}
