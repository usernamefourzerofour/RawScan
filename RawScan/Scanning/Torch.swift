import AVFoundation
import Combine

/// The rear torch (flash LED) as a lamp while ARKit or RoomPlan uses the rear camera.
///
/// ARKit may turn the torch off when it reconfigures the camera (for example when a session is restarted),
/// so while the torch should be on it is checked and switched on again twice a second.
final class TorchController: ObservableObject {
    @Published private(set) var isOn = false
    /// True if the torch was on at any time since the last `markRecordingStart()`.
    private(set) var usedWhileRecording = false

    private var timer: Timer?
    private var device: AVCaptureDevice? {
        AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
    }

    var isAvailable: Bool { device?.hasTorch ?? false }

    func toggle() {
        setOn(!isOn)
    }

    func setOn(_ on: Bool) {
        isOn = on
        if on { usedWhileRecording = true }
        apply()
        timer?.invalidate()
        timer = nil
        if on {
            timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.apply() }
        }
    }

    func markRecordingStart() {
        usedWhileRecording = isOn
    }

    /// "torch" if the torch was on during the recording, otherwise "ambient". Written to `scan.json`.
    var lighting: String { usedWhileRecording ? "torch" : "ambient" }

    private func apply() {
        guard let device, device.hasTorch else { return }
        let wanted: AVCaptureDevice.TorchMode = isOn ? .on : .off
        guard device.torchMode != wanted else { return }
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            if isOn {
                try device.setTorchModeOn(level: AVCaptureDevice.maxAvailableTorchLevel)
            } else {
                device.torchMode = .off
            }
        } catch {
            // The camera can be busy for a moment; the timer tries again.
        }
    }

    deinit {
        timer?.invalidate()
    }
}
