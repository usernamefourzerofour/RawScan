import SwiftUI
import WatchConnectivity

@main
struct RawScanWatchApp: App {
    @StateObject private var link = PhoneLink()

    var body: some Scene {
        WindowGroup {
            WatchContentView()
                .environmentObject(link)
        }
    }
}

/// The watch side of the live viewer: shows what the phone sends and sends commands back.
final class PhoneLink: NSObject, ObservableObject, WCSessionDelegate {
    @Published private(set) var state = WatchState.idle
    @Published private(set) var preview: UIImage?
    @Published private(set) var reachable = false
    @Published var previewKind: WatchPreviewKind = .color {
        didSet { send(previewKind == .color ? .showColor : .showDepth) }
    }

    override init() {
        super.init()
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    func send(_ command: WatchCommand) {
        let session = WCSession.default
        guard session.activationState == .activated, session.isReachable else { return }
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
            if reachable {
                // Tell the phone which preview to send.
                self.send(self.previewKind == .color ? .showColor : .showDepth)
            } else {
                self.preview = nil
            }
        }
    }

    // MARK: - WCSessionDelegate

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState,
                 error: Error?) {
        apply(stateData: session.receivedApplicationContext[WatchKeys.state])
        updateReachability(session)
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
