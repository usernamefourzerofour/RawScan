import Combine
import SwiftUI
import WatchConnectivity

@main
struct RawScanWatchApp: App {
    @StateObject private var link = PhoneLink()

    var body: some Scene {
        WindowGroup {
            WatchContentView()
                .environmentObject(link)
                .tint(Theme.accent)
        }
    }
}

/// The watch side of the live viewer: shows what the phone sends and sends commands back.
final class PhoneLink: NSObject, ObservableObject, WCSessionDelegate {
    @Published private(set) var state = WatchState.idle
    @Published private(set) var preview: UIImage?
    @Published private(set) var reachable = false
    /// True while the phone answers the watch's hello. More reliable than `isReachable`.
    @Published private(set) var connected = false
    /// The last connection error, shown small on the watch to help find problems.
    @Published private(set) var lastError: String?

    var isConnected: Bool { connected || reachable }
    @Published var previewKind: WatchPreviewKind = .color {
        didSet { send(previewKind == .color ? .showColor : .showDepth) }
    }

    private var pingTimer: Timer?
    /// Screenshot mode: App Store screenshots only. Nil unless `-screenshotMode YES` was passed at launch.
    private var screenshotCancellable: AnyCancellable?

    override init() {
        super.init()
        // Screenshot mode: App Store screenshots only. Skip WatchConnectivity and show a bundled sample.
        if ScreenshotMode.isEnabled {
            applyScreenshotSample()
            return
        }
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
        pingTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.ping() }
    }

    /// Screenshot mode: App Store screenshots only. Shows the live viewer as if a capture were open.
    private func applyScreenshotSample() {
        connected = true
        state = ScreenshotMode.sampleState
        previewKind = ScreenshotMode.initialKind
        preview = ScreenshotMode.image(for: previewKind)
        // The Camera/Depth picker swaps the bundled sample.
        screenshotCancellable = $previewKind.dropFirst().sink { [weak self] kind in
            self?.preview = ScreenshotMode.image(for: kind)
        }
    }

    /// Says hello to the phone (waking the phone app if needed) and takes its reply as its state.
    func ping() {
        let session = WCSession.default
        guard session.activationState == .activated else {
            lastError = "Watch connection not active yet"
            return
        }
        guard session.isCompanionAppInstalled else {
            lastError = "RawScan is not installed on the paired iPhone"
            return
        }
        session.sendMessage([WatchKeys.command: WatchCommand.hello.rawValue,
                             WatchKeys.preview: previewKind.rawValue],
                            replyHandler: { [weak self] reply in
                                self?.apply(stateData: reply[WatchKeys.state])
                                DispatchQueue.main.async {
                                    self?.connected = true
                                    self?.lastError = nil
                                }
                            },
                            errorHandler: { [weak self] error in
                                DispatchQueue.main.async {
                                    self?.connected = false
                                    self?.preview = nil
                                    self?.lastError = error.localizedDescription
                                }
                            })
    }

    func send(_ command: WatchCommand) {
        let session = WCSession.default
        guard session.activationState == .activated else { return }
        session.sendMessage([WatchKeys.command: command.rawValue], replyHandler: nil, errorHandler: nil)
    }

    private func apply(stateData: Any?) {
        guard let data = stateData as? Data, let state = try? JSONDecoder().decode(WatchState.self, from: data) else {
            return
        }
        DispatchQueue.main.async {
            self.state = state
            if state.phase == .idle { self.preview = nil }
        }
    }

    private func updateReachability(_ session: WCSession) {
        let reachable = session.isReachable
        DispatchQueue.main.async {
            self.reachable = reachable
            if reachable { self.ping() }
        }
    }

    // MARK: - WCSessionDelegate

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState,
                 error: Error?) {
        apply(stateData: session.receivedApplicationContext[WatchKeys.state])
        updateReachability(session)
        DispatchQueue.main.async {
            if let error { self.lastError = error.localizedDescription }
            self.ping()
        }
    }

    func sessionReachabilityDidChange(_ session: WCSession) {
        updateReachability(session)
    }

    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        apply(stateData: applicationContext[WatchKeys.state])
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        apply(stateData: message[WatchKeys.state])
    }

    func session(_ session: WCSession, didReceiveMessageData messageData: Data,
                 replyHandler: @escaping (Data) -> Void) {
        let image = UIImage(data: messageData)
        DispatchQueue.main.async {
            if self.state.phase != .idle { self.preview = image }
            replyHandler(Data()) // Ready for the next preview.
        }
    }
}
