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
    @AppStorage("lidarSaveKeyframes") private var saveKeyframes = true
    @AppStorage("lidarPhotoRate") private var photoRate: PhotoRate = .normal
    @AppStorage("lidarPhotoResolution") private var photoResolution: PhotoResolution = .full
    @State private var showSettings = false
    @State private var recordStart: Date?
    @State private var photoFlash = false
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
                .overlay {
                    if session.state == .recording && session.photoGuide != .hidden {
                        PhotoGuideView(guide: session.coverageGuide, manual: photoRate == .manual,
                                       tooFast: session.photoGuide == .tooFast)
                            .allowsHitTesting(false)
                    }
                }
                .ignoresSafeArea()

            VStack {
                CaptureTopBar(title: ScanMode.lidarMesh.title,
                              showCancel: session.state == .ready || session.state == .recording,
                              recordingSince: session.state == .recording ? recordStart : nil) {
                    torch.setOn(false)
                    session.cancel()
                    onCancel()
                } trailing: {
                    TorchButton(torch: torch)
                }
                if session.state == .recording && !session.saveWarning.isEmpty {
                    StatusPill(text: session.saveWarning)
                } else if !session.trackingText.isEmpty {
                    StatusPill(text: session.trackingText)
                }
                Spacer()

                VStack(spacing: 12) {
                    switch session.state {
                    case .ready:
                        Text("Move slowly along walls, floor and ceiling.")
                            .font(.footnote)
                            .multilineTextAlignment(.center)
                        ZStack {
                            RecordButton(isRecording: false) { startRecording() }
                            SettingsGearButton { showSettings = true }
                        }
                    case .recording:
                        HStack {
                            StatValue(label: "Mesh pieces", value: "\(session.meshAnchorCount)")
                            StatValue(label: "Keyframes", value: saveKeyframes ? "\(session.keyframeCount)" : "–")
                            StatValue(label: "Photos", value: saveKeyframes ? "\(session.photoCount)" : "–")
                        }
                        if saveKeyframes {
                            PhotoCoverageLegend()
                        }
                        ZStack {
                            RecordButton(isRecording: true) { stopRecording() }
                            if saveKeyframes {
                                HStack {
                                    Spacer()
                                    Button { session.takePhoto() } label: {
                                        Image(systemName: "camera.fill")
                                            .font(.system(size: 20, weight: .semibold))
                                    }
                                    .buttonStyle(RoundIconButtonStyle(isOn: false))
                                    .scaleEffect(1.2)
                                    .accessibilityLabel(Text("Take a photo"))
                                }
                                .padding(.trailing, 12)
                            }
                        }
                    case .exporting:
                        ProgressView("Saving mesh…").tint(Theme.accent)
                    case .failed(let message):
                        Text(message).multilineTextAlignment(.center)
                        Button("Close") { onError(message) }
                    }
                }
                .padding()
                .capturePanel()
            }
        }
        .onAppear {
            session.captureKeyframes = saveKeyframes
            session.photoResolution = photoResolution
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
        .sheet(isPresented: $showSettings) {
            LiDARSettingsSheet(saveKeyframes: $saveKeyframes, photoRate: $photoRate,
                               photoResolution: $photoResolution)
        }
        .onChange(of: session.photoCount) { _, count in
            guard count > 0 else { return }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            photoFlash = true
            withAnimation(.easeOut(duration: 0.35)) { photoFlash = false }
        }
        .overlay {
            // A short white flash when a photo is taken.
            Color.white.opacity(photoFlash ? 0.35 : 0)
                .ignoresSafeArea()
                .allowsHitTesting(false)
        }
        .onDisappear {
            torch.setOn(false)
            WatchLink.shared.onCommand = nil
            WatchLink.shared.send(state: .idle)
        }
    }

    private func startRecording() {
        session.captureKeyframes = saveKeyframes
        session.photoRate = photoRate
        session.photoResolution = photoResolution
        torch.markRecordingStart()
        recordStart = Date()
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
            state.detail = String(localized: "Mesh pieces: \(session.meshAnchorCount) · Photos: \(session.photoCount)")
        case .exporting:
            state.phase = .saving
        case .failed(let message):
            state.phase = .failed
            state.detail = message
        }
        return state
    }
}

/// The gear next to the record button that opens a capture mode's settings.
struct SettingsGearButton: View {
    let action: () -> Void

    var body: some View {
        HStack {
            Spacer()
            Button(action: action) {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 20, weight: .semibold))
            }
            .buttonStyle(RoundIconButtonStyle(isOn: false))
            .scaleEffect(1.2)
            .accessibilityLabel(Text("Scan settings"))
        }
        .padding(.trailing, 12)
    }
}

/// A half-height settings sheet in the dark look, with a Done button.
struct CaptureSettingsSheet<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form { content }
                .scrollContentBackground(.hidden)
                .background(Theme.background)
                .navigationTitle("Scan settings")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
        .presentationDetents([.medium])
        .preferredColorScheme(.dark)
    }
}

/// LiDAR scan settings, opened with the gear next to the record button. Remembered between scans.
struct LiDARSettingsSheet: View {
    @Binding var saveKeyframes: Bool
    @Binding var photoRate: PhotoRate
    @Binding var photoResolution: PhotoResolution

    var body: some View {
        CaptureSettingsSheet {
            Section {
                Toggle("Save photos along with mesh", isOn: $saveKeyframes)
            } footer: {
                saveKeyframes
                    ? Text("Photos with depth and pose. Needed for playback and textures.")
                    : Text("Only the 3D mesh. Smaller files, no playback.")
            }
            if saveKeyframes {
                Section {
                    Picker("How often", selection: $photoRate) {
                        ForEach(PhotoRate.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Picker("Resolution", selection: $photoResolution) {
                        ForEach(PhotoResolution.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                } header: {
                    Text("Photo settings")
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(photoFooter)
                        Text("Keep the centre dot on the same spot. Move the phone sideways by the distance shown. Lime needs two saved photos with matching depth at least 8° apart.")
                    }
                }
            }
        }
    }

    private var photoFooter: String {
        let megabytes = Int((photoRate.photosPerSecond * photoResolution.megabytesPerPhoto).rounded())
        guard megabytes > 0 else { return photoRate.caption }
        return photoRate.caption + " " + String(localized: "About \(megabytes) MB a second.")
    }
}

/// Visible only while recording photos. The symbols remain distinct without colour.
private struct PhotoCoverageLegend: View {
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) { entries }
                .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 5) { entries }
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(Theme.text)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Theme.background.opacity(0.9), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Mesh photo coverage"))
    }

    @ViewBuilder private var entries: some View {
        entry("No photo", symbol: "circle", color: Theme.uncovered)
            .accessibilityLabel(Text("Magenta. No photo yet."))
        entry("Revisit", symbol: "circle.lefthalf.filled", color: Theme.uncertain)
            .accessibilityLabel(Text("Amber. Move sideways and photograph the same spot again."))
        entry("2+ angles", symbol: "checkmark.circle.fill", color: Theme.accent)
            .accessibilityLabel(Text("Lime. Depth matches from at least two angles."))
    }

    private func entry(_ title: LocalizedStringKey, symbol: String, color: Color) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).foregroundStyle(color)
            Text(title)
        }
        .accessibilityElement(children: .ignore)
    }
}

/// Centre the dot on the AR view itself. The labels must never shift the point being tested.
private struct PhotoGuideView: View {
    let guide: CoverageGuide
    let manual: Bool
    let tooFast: Bool

    private var color: Color {
        if tooFast { return Theme.recording }
        switch guide {
        case .confirmed: return Theme.accent
        case .move, .unverified: return Theme.uncertain
        default: return Theme.text
        }
    }

    private var instruction: Text {
        switch guide {
        case .findingMesh: return Text("Finding mesh…")
        case .firstPhoto: return manual ? Text("Tap camera") : Text("Hold steady")
        case .unverified: return Text("Unverified · Tap camera")
        case .moveCloser: return Text("Move closer")
        case .faceSurface: return Text("Face the surface")
        case .move(.either, let cm): return Text("Move sideways ≈ \(cm) cm")
        case .move(.left, let cm): return Text("← Move left ≈ \(cm) cm")
        case .move(.right, let cm): return Text("Move right ≈ \(cm) cm →")
        case .ready: return manual ? Text("Tap camera now") : Text("Hold for photo")
        case .confirmed: return Text("✓ 2 angles")
        }
    }

    var body: some View {
        ZStack {
            ViewfinderBrackets()
                .stroke(color, style: StrokeStyle(lineWidth: 3, lineCap: .round))
            Circle().fill(color).frame(width: 6, height: 6)
        }
        .frame(width: 148, height: 148)
        .shadow(color: .black.opacity(0.7), radius: 2, y: 1)
        .overlay(alignment: .bottom) {
            (tooFast ? Text("Slow down") : instruction)
                .font(Theme.mono(13, weight: .semibold))
                .foregroundStyle(color)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Theme.background.opacity(0.9), in: Capsule())
                .fixedSize()
                .offset(y: 42)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Four corner brackets of a square, like a camera viewfinder.
struct ViewfinderBrackets: Shape {
    func path(in rect: CGRect) -> Path {
        let arm = min(rect.width, rect.height) * 0.22
        var path = Path()
        for (corner, dx, dy) in [(CGPoint(x: rect.minX, y: rect.minY), 1.0, 1.0),
                                 (CGPoint(x: rect.maxX, y: rect.minY), -1.0, 1.0),
                                 (CGPoint(x: rect.minX, y: rect.maxY), 1.0, -1.0),
                                 (CGPoint(x: rect.maxX, y: rect.maxY), -1.0, -1.0)] {
            path.move(to: CGPoint(x: corner.x + dx * arm, y: corner.y))
            path.addLine(to: corner)
            path.addLine(to: CGPoint(x: corner.x, y: corner.y + dy * arm))
        }
        return path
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
                CaptureTopBar(title: ScanMode.roomPlan.title,
                              showCancel: [RoomPlanController.State.ready, .scanning, .done].contains(controller.state)) {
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
                        .buttonStyle(AccentButtonStyle())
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
                        .buttonStyle(AccentButtonStyle())
                    case .failed(let message):
                        Button("Close") { onError(message) }
                            .buttonStyle(AccentButtonStyle())
                    }
                }
                .padding(.bottom, 24)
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

    @State private var countdown: Int?
    @State private var elapsed = 0
    @State private var timer: Timer?
    @AppStorage("trueDepthScreenLamp") private var screenLamp = true
    @State private var lampIsOn = false
    @State private var lampWasUsed = false
    @State private var savedBrightness: CGFloat?
    @State private var savedIdleTimerDisabled = false
    @State private var recordStart: Date?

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
                CaptureTopBar(title: ScanMode.trueDepth.title,
                              showCancel: [TrueDepthRecorder.State.configuring, .ready, .recording].contains(recorder.state),
                              recordingSince: recorder.state == .recording ? recordStart : nil) {
                    stopTimer()
                    setLamp(false)
                    recorder.cancel()
                    onCancel()
                } trailing: {
                    // The screen lamp, in the same place and style as the torch in LiDAR mode.
                    Button {
                        screenLamp.toggle()
                        if recorder.state == .recording { setLamp(screenLamp) }
                    } label: {
                        Image(systemName: screenLamp ? "flashlight.on.fill" : "flashlight.off.fill")
                            .font(.system(size: 16, weight: .semibold))
                    }
                    .buttonStyle(RoundIconButtonStyle(isOn: screenLamp))
                    .disabled(countdown != nil)
                    .accessibilityLabel(screenLamp ? Text("Turn screen lamp off") : Text("Turn screen lamp on"))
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
                    case .configuring:
                        ProgressView("Starting camera…").tint(Theme.accent)
                    case .ready:
                        Text("Screen toward the object, 20–50 cm away. Turn it slowly.")
                            .font(.footnote)
                            .multilineTextAlignment(.center)
                        RecordButton(isRecording: false) { startCountdown() }
                            .disabled(countdown != nil)
                    case .recording:
                        HStack {
                            StatValue(label: "Frames", value: "\(recorder.frameCount)")
                            StatValue(label: "Time", value: CaptureTopBar<EmptyView>.clock(TimeInterval(elapsed)))
                            StatValue(label: "Light", value: lampWasUsed ? String(localized: "screen") : String(localized: "ambient"))
                        }
                        RecordButton(isRecording: true) { finish() }
                    case .finishing:
                        ProgressView("Saving…")
                    case .failed(let message):
                        Text(message).multilineTextAlignment(.center)
                        Button("Close") { onError(message) }
                    }
                }
                .padding()
                .capturePanel()
            }
        }
        .onAppear {
            if recorder.state == .configuring { recorder.configure() }
            WatchLink.shared.onCommand = { command in
                switch command {
                case .record: startCountdown()
                case .stop: finish()
                default: break
                }
            }
            WatchLink.shared.send(state: watchState)
        }
        .onChange(of: watchState) { WatchLink.shared.send(state: watchState) }
        .onChange(of: recorder.state) { _, state in
            if case .failed = state {
                stopTimer()
                setLamp(false)
            }
        }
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
        case .configuring:
            // Existing watch clients use this phase for a progress indicator without controls.
            state.phase = .saving
            state.detail = String(localized: "Starting camera…")
        case .ready:
            if let countdown {
                state.phase = .countdown
                state.detail = "\(countdown)"
            } else {
                state.phase = .ready
                state.detail = String(localized: "Records until you stop it")
            }
        case .recording:
            state.phase = .recording
            state.detail = String(localized: "Frames: \(recorder.frameCount) · \(CaptureTopBar<EmptyView>.clock(TimeInterval(elapsed)))")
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
        let screen = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen }.first
        if on {
            lampWasUsed = true
            savedIdleTimerDisabled = UIApplication.shared.isIdleTimerDisabled
            UIApplication.shared.isIdleTimerDisabled = true
            savedBrightness = screen?.brightness
            screen?.brightness = 1
        } else {
            UIApplication.shared.isIdleTimerDisabled = savedIdleTimerDisabled
            if let savedBrightness { screen?.brightness = savedBrightness }
            savedBrightness = nil
        }
    }

    private func startCountdown() {
        guard recorder.state == .ready, countdown == nil else { return }
        countdown = 3
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            guard recorder.state == .ready, let value = countdown else {
                stopTimer()
                return
            }
            if value > 1 {
                countdown = value - 1
                AudioServicesPlaySystemSound(1103) // tick
            } else {
                stopTimer()
                startRecording()
            }
        }
    }

    private func startRecording() {
        AudioServicesPlaySystemSound(1113) // begin
        // No time limit: the recording runs until it is stopped on the phone or the watch.
        elapsed = 0
        recordStart = Date()
        lampWasUsed = false
        if screenLamp { setLamp(true) }
        recorder.record()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            elapsed += 1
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
        countdown = nil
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
    /// When set, the bar shows a running recording timer instead of the title.
    var recordingSince: Date?
    let onCancel: () -> Void
    let trailing: Trailing

    init(title: String, showCancel: Bool, recordingSince: Date? = nil, onCancel: @escaping () -> Void,
         @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.showCancel = showCancel
        self.recordingSince = recordingSince
        self.onCancel = onCancel
        self.trailing = trailing()
    }

    var body: some View {
        HStack {
            if showCancel {
                Button(action: onCancel) {
                    Image(systemName: "xmark")
                        .font(.system(size: 16, weight: .bold))
                }
                .buttonStyle(RoundIconButtonStyle(isOn: false))
                .accessibilityLabel(Text("Cancel"))
            } else {
                Color.clear.frame(width: 44, height: 44)
            }
            Spacer()
            Group {
                if let recordingSince {
                    TimelineView(.periodic(from: recordingSince, by: 1)) { context in
                        HStack(spacing: 8) {
                            Circle().fill(Theme.recording).frame(width: 8, height: 8)
                            Text("REC \(Self.clock(context.date.timeIntervalSince(recordingSince)))")
                        }
                    }
                } else {
                    Text(title)
                }
            }
            .font(Theme.mono(14))
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Theme.background.opacity(0.78), in: Capsule())
            Spacer()
            trailing
                .frame(minWidth: 44)
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    static func clock(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}

extension CaptureTopBar where Trailing == EmptyView {
    init(title: String, showCancel: Bool, recordingSince: Date? = nil, onCancel: @escaping () -> Void) {
        self.init(title: title, showCancel: showCancel, recordingSince: recordingSince, onCancel: onCancel) {
            EmptyView()
        }
    }
}

/// A 44 pt round button for the capture screens. Lime when switched on.
struct RoundIconButtonStyle: ButtonStyle {
    let isOn: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isOn ? Theme.background : Theme.text)
            .frame(width: 44, height: 44)
            .background(isOn ? Theme.accent : Theme.background.opacity(0.78), in: Circle())
            .opacity(configuration.isPressed ? 0.7 : 1)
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
                    .font(.system(size: 16, weight: .semibold))
            }
            .buttonStyle(RoundIconButtonStyle(isOn: torch.isOn))
            .accessibilityLabel(torch.isOn ? Text("Turn torch off") : Text("Turn torch on"))
        }
    }
}

struct StatusPill: View {
    let text: String
    var body: some View {
        Text(text)
            .font(Theme.mono(13))
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Theme.background.opacity(0.78), in: RoundedRectangle(cornerRadius: 8))
    }
}

/// A small label over a monospaced value, for live numbers while recording.
struct StatValue: View {
    let label: LocalizedStringKey
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .textCase(.uppercase)
                .font(Theme.mono(11))
                .foregroundStyle(.white.opacity(0.7))
            Text(value)
                .font(Theme.mono(18))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct RecordButton: View {
    let isRecording: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle().strokeBorder(Theme.accent, lineWidth: 4).frame(width: 78, height: 78)
                if isRecording {
                    RoundedRectangle(cornerRadius: 6).fill(Theme.accent).frame(width: 30, height: 30)
                } else {
                    Circle().fill(Theme.recording).frame(width: 60, height: 60)
                }
            }
        }
        .accessibilityLabel(isRecording ? Text("Stop and save") : Text("Start recording"))
    }
}

extension View {
    /// The bottom controls on the capture screens: no box, just a soft shade over the camera image so white
    /// text stays readable.
    func capturePanel() -> some View {
        foregroundStyle(.white)
            .shadow(color: .black.opacity(0.35), radius: 6, y: 1)
            .padding(.horizontal, 20)
            .padding(.top, 28)
            .padding(.bottom, 8)
            .frame(maxWidth: .infinity)
            .background(
                LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea(edges: .bottom)
                    .allowsHitTesting(false)
            )
    }
}
