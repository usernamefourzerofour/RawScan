import Foundation
import WatchConnectivity
import CoreImage
import CoreVideo
import ImageIO
import QuartzCore

/// The phone side of the Apple Watch live viewer: sends the capture state and small preview images to the
/// watch, and passes the watch's commands to the open capture screen. Previews are never saved.
final class WatchLink: NSObject, WCSessionDelegate {
    static let shared = WatchLink()

    /// Called on the main queue with commands from the watch. Set by the open capture screen.
    var onCommand: ((WatchCommand) -> Void)?

    /// Longest side of a preview image in pixels.
    static let previewSide: CGFloat = 220
    /// Seconds between previews at most (about 4 per second).
    static let previewInterval: CFTimeInterval = 0.25

    private let lock = NSLock()
    private var _previewKind: WatchPreviewKind = .color
    private var previewInFlight = false
    private var lastPreviewTime: CFTimeInterval = 0
    private var lastState = WatchState.idle
    /// When the watch last said hello. The watch is treated as reachable for a few seconds after that.
    private var lastHelloTime: CFTimeInterval = -100

    private var session: WCSession? { WCSession.isSupported() ? WCSession.default : nil }

    func activate() {
        guard let session else { return }
        session.delegate = self
        session.activate()
    }

    var previewKind: WatchPreviewKind {
        lock.lock(); defer { lock.unlock() }
        return _previewKind
    }

    private var currentState: WatchState {
        lock.lock(); defer { lock.unlock() }
        return lastState
    }

    private var watchIsListening: Bool {
        guard let session, session.activationState == .activated else { return false }
        lock.lock(); defer { lock.unlock() }
        return session.isReachable || CACurrentMediaTime() - lastHelloTime < 5
    }

    /// True when the watch app is open and ready for the next preview. Cheap; safe on any queue.
    var wantsPreview: Bool {
        guard watchIsListening else { return false }
        lock.lock(); defer { lock.unlock() }
        return !previewInFlight && CACurrentMediaTime() - lastPreviewTime >= Self.previewInterval
    }

    func sendPreview(_ jpeg: Data) {
        guard let session, watchIsListening else { return }
        lock.lock()
        previewInFlight = true
        lastPreviewTime = CACurrentMediaTime()
        lock.unlock()
        // The watch replies when it has shown the image, so previews never pile up.
        session.sendMessageData(jpeg, replyHandler: { [weak self] _ in self?.previewDone() },
                                errorHandler: { [weak self] _ in self?.previewDone() })
    }

    private func previewDone() {
        lock.lock(); previewInFlight = false; lock.unlock()
    }

    /// Sends the capture state. Call on the main queue whenever it changes.
    func send(state: WatchState) {
        lock.lock(); lastState = state; lock.unlock()
        guard let session, session.activationState == .activated,
              let data = try? JSONEncoder().encode(state) else { return }
        try? session.updateApplicationContext([WatchKeys.state: data])
        if watchIsListening {
            session.sendMessage([WatchKeys.state: data], replyHandler: nil, errorHandler: nil)
        }
    }

    // MARK: - WCSessionDelegate

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState,
                 error: Error?) {
        DispatchQueue.main.async { self.send(state: self.currentState) }
    }

    func sessionDidBecomeInactive(_ session: WCSession) {}

    func sessionDidDeactivate(_ session: WCSession) {
        session.activate() // The user switched to another watch.
    }

    func sessionReachabilityDidChange(_ session: WCSession) {
        DispatchQueue.main.async { self.send(state: self.currentState) }
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any],
                 replyHandler: @escaping ([String: Any]) -> Void) {
        handle(message)
        lock.lock(); let state = lastState; lock.unlock()
        let data = (try? JSONEncoder().encode(state)) ?? Data()
        replyHandler([WatchKeys.state: data])
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        handle(message)
    }

    private func handle(_ message: [String: Any]) {
        guard let raw = message[WatchKeys.command] as? String, let command = WatchCommand(rawValue: raw) else { return }
        switch command {
        case .hello:
            lock.lock()
            lastHelloTime = CACurrentMediaTime()
            if let kind = (message[WatchKeys.preview] as? String).flatMap(WatchPreviewKind.init(rawValue:)) {
                _previewKind = kind
            }
            lock.unlock()
        case .showColor:
            lock.lock(); _previewKind = .color; lock.unlock()
        case .showDepth:
            lock.lock(); _previewKind = .depth; lock.unlock()
        default:
            DispatchQueue.main.async { self.onCommand?(command) }
        }
    }
}

/// Makes the small JPEG previews for the watch.
enum WatchPreview {
    private static let context = CIContext(options: [.useSoftwareRenderer: false])

    /// A downscaled colour image, rotated upright for a phone held in portrait.
    static func color(from pixelBuffer: CVPixelBuffer, orientation: CGImagePropertyOrientation) -> Data? {
        jpeg(CIImage(cvPixelBuffer: pixelBuffer), orientation: orientation)
    }

    /// A downscaled depth map in colour (near yellow, far purple), scaled to this frame's own range.
    static func depth(from depthMap: CVPixelBuffer, orientation: CGImagePropertyOrientation) -> Data? {
        guard CVPixelBufferGetPixelFormatType(depthMap) == kCVPixelFormatType_DepthFloat32 else { return nil }
        CVPixelBufferLockBaseAddress(depthMap, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(depthMap, .readOnly) }
        let width = CVPixelBufferGetWidth(depthMap)
        let height = CVPixelBufferGetHeight(depthMap)
        let rowFloats = CVPixelBufferGetBytesPerRow(depthMap) / 4
        guard let base = CVPixelBufferGetBaseAddress(depthMap) else { return nil }
        let floats = base.assumingMemoryBound(to: Float.self)
        let step = max(Int((CGFloat(max(width, height)) / WatchLink.previewSide).rounded(.up)), 1)

        // Copy a downsampled, tightly packed grid first (rows can be padded).
        let outWidth = width / step
        let outHeight = height / step
        var grid = [Float](repeating: 0, count: outWidth * outHeight)
        for y in 0..<outHeight {
            for x in 0..<outWidth {
                grid[y * outWidth + x] = floats[(y * step) * rowFloats + x * step]
            }
        }
        guard let range = DepthColormap.range(of: grid),
              let image = grid.withUnsafeBufferPointer({
                  DepthColormap.image(depth: $0, width: outWidth, height: outHeight, near: range.near, far: range.far)
              }) else { return nil }
        return jpeg(CIImage(cgImage: image), orientation: orientation)
    }

    private static func jpeg(_ image: CIImage, orientation: CGImagePropertyOrientation) -> Data? {
        let rotated = image.oriented(orientation)
        let scale = WatchLink.previewSide / max(rotated.extent.width, rotated.extent.height)
        let scaled = scale < 1 ? rotated.transformed(by: CGAffineTransform(scaleX: scale, y: scale)) : rotated
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let key = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
        return context.jpegRepresentation(of: scaled, colorSpace: colorSpace, options: [key: 0.6])
    }
}
