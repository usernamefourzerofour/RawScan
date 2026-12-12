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
    @StateObject private var torch = TorchController()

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
                    torch.setOn(false)
                    session.cancel()
                    onCancel()
                } trailing: {
                    TorchButton(torch: torch)
                }
                if !session.trackingText.isEmpty {
                    StatusPill(text: session.trackingText)
                }
                Spacer()

                VStack(spacing: 12) {
                    switch session.state {
                    case .ready:
                        Toggle(isOn: $saveKeyframes) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Also save photos and depth")
                                (saveKeyframes
                                    ? Text("A photo and a depth map about once a second, next to the 3D mesh. Needed for playback.")
                                    : Text("Only the 3D mesh is saved. Smaller files, but no photos and no playback."))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.horizontal)
                        Text("Move slowly. Walk along walls and look at the floor and ceiling now and then.")
                            .font(.footnote)
                            .multilineTextAlignment(.center)
                        RecordButton(isRecording: false) { startRecording() }
                    case .recording:
                        Text("Mesh pieces: \(session.meshAnchorCount) · Keyframes: \(session.keyframeCount)")
                            .font(.footnote.monospacedDigit())
                        RecordButton(isRecording: true) { stopRecording() }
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
        .onAppear {
            session.startPreview()
            WatchLink.shared.onCommand = { command in
                switch command {
                case .record: if session.state == .ready { startRecording() }
                case .stop: if session.state == .recording { stopRecording() }
                case .toggleTorch: torch.toggle()
                default: break
                }
            }
            WatchLink.shared.send(state: watchState)
        }
        .onChange(of: watchState) { WatchLink.shared.send(state: watchState) }
        .onDisappear {
            torch.setOn(false)
            WatchLink.shared.onCommand = nil
            WatchLink.shared.send(state: .idle)
        }
    }

    private func startRecording() {
        session.captureKeyframes = saveKeyframes
        torch.markRecordingStart()
        session.record()
    }

    private func stopRecording() {
        let lighting = torch.lighting
        torch.setOn(false)
        session.finish { result in
            switch result {
            case .success(var capture):
                capture.lighting = lighting
                onFinish(capture)
            case .failure(let error): onError(error.localizedDescription)
            }
        }
    }

    private var watchState: WatchState {
        var state = WatchState(title: ScanMode.lidarMesh.title, torchAvailable: torch.isAvailable, torchOn: torch.isOn)
        switch session.state {
        case .ready:
            state.phase = .ready
            state.detail = session.trackingText
        case .recording:
            state.phase = .recording
            state.detail = String(localized: "Mesh pieces: \(session.meshAnchorCount) · Keyframes: \(session.keyframeCount)")
        case .exporting:
            state.phase = .saving
        case .failed(let message):
            state.phase = .failed
            state.detail = message
        }
        return state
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
    @StateObject private var torch = TorchController()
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
                    torch.setOn(false)
                    controller.cancel()
                    onCancel()
                } trailing: {
                    if controller.state == .scanning {
                        TorchButton(torch: torch)
                    }
                }
                Spacer()
                Group {
                    switch controller.state {
                    case .ready:
                        ProgressView()
                    case .scanning:
                        Button("Done") {
                            torch.setOn(false)
                            controller.stop()
                        }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.large)
                    case .processing:
                        ProgressView("Processing room…")
                    case .done:
                        Button("Save scan") {
                            do {
                                var capture = try controller.save()
                                capture.lighting = torch.lighting
                                onFinish(capture)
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
        .onDisappear { torch.setOn(false) }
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
    @State private var screenLamp = true
    @State private var lampIsOn = false
    @State private var lampWasUsed = false
    @State private var savedBrightness: CGFloat?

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
            if lampIsOn {
                // The screen faces the object: a white screen at full brightness lights it from the front.
                Color.white.ignoresSafeArea()
            }

            VStack {
                CaptureTopBar(title: ScanMode.trueDepth.title, showCancel: recorder.state != .finishing) {
                    stopTimer()
                    setLamp(false)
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
                        Toggle("Screen as lamp (white, full brightness)", isOn: $screenLamp)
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
        .onAppear {
            recorder.configure()
            WatchLink.shared.onCommand = { command in
                switch command {
                case .record: if recorder.state == .ready && countdown == nil { startCountdown() }
                case .stop: finish()
                default: break
                }
            }
            WatchLink.shared.send(state: watchState)
        }
        .onChange(of: watchState) { WatchLink.shared.send(state: watchState) }
        .onDisappear {
            stopTimer()
            setLamp(false)
            WatchLink.shared.onCommand = nil
            WatchLink.shared.send(state: .idle)
        }
    }

    private var watchState: WatchState {
        var state = WatchState(title: ScanMode.trueDepth.title)
        switch recorder.state {
        case .ready:
            if let countdown {
                state.phase = .countdown
                state.detail = "\(countdown)"
            } else {
                state.phase = .ready
                state.detail = String(localized: "Record for \(seconds) s")
            }
        case .recording:
            state.phase = .recording
            state.detail = String(localized: "Frames: \(recorder.frameCount) · \(remaining) s left")
        case .finishing:
            state.phase = .saving
        case .failed(let message):
            state.phase = .failed
            state.detail = message
        }
        return state
    }

    /// Turns the screen into a white lamp at full brightness, and back. Also keeps the screen from locking.
    private func setLamp(_ on: Bool) {
        guard on != lampIsOn else { return }
        lampIsOn = on
        UIApplication.shared.isIdleTimerDisabled = on
        let screen = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen }.first
        if on {
            lampWasUsed = true
            savedBrightness = screen?.brightness
            screen?.brightness = 1
        } else if let savedBrightness {
            screen?.brightness = savedBrightness
            self.savedBrightness = nil
        }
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
        lampWasUsed = false
        if screenLamp { setLamp(true) }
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
        let lighting = lampWasUsed ? "screen" : "ambient"
        setLamp(false)
        recorder.finish { result in
            switch result {
            case .success(var capture):
                capture.lighting = lighting
                onFinish(capture)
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

struct CaptureTopBar<Trailing: View>: View {
    let title: String
    let showCancel: Bool
    let onCancel: () -> Void
    let trailing: Trailing

    init(title: String, showCancel: Bool, onCancel: @escaping () -> Void,
         @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.showCancel = showCancel
        self.onCancel = onCancel
        self.trailing = trailing()
    }

    var body: some View {
        HStack {
            if showCancel {
                Button("Cancel", role: .cancel, action: onCancel)
                    .buttonStyle(.bordered)
            }
            Spacer()
            Text(title).font(.headline)
            Spacer()
            trailing
        }
        .padding()
        .background(.ultraThinMaterial)
    }
}

extension CaptureTopBar where Trailing == EmptyView {
    init(title: String, showCancel: Bool, onCancel: @escaping () -> Void) {
        self.init(title: title, showCancel: showCancel, onCancel: onCancel) { EmptyView() }
    }
}

/// Switches the rear torch on and off. Hidden on devices without a torch.
struct TorchButton: View {
    @ObservedObject var torch: TorchController

    var body: some View {
        if torch.isAvailable {
            Button {
                torch.toggle()
            } label: {
                Image(systemName: torch.isOn ? "flashlight.on.fill" : "flashlight.off.fill")
            }
            .buttonStyle(.bordered)
            .tint(torch.isOn ? .yellow : nil)
            .accessibilityLabel(torch.isOn ? Text("Turn torch off") : Text("Turn torch on"))
        }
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
