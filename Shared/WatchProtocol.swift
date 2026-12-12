import Foundation

// Messages between the iPhone app and the Apple Watch live viewer (WatchConnectivity).
// Compiled into both targets. Nothing here is saved in a scan.

/// What the phone is doing, shown on the watch.
struct WatchState: Codable, Equatable {
    enum Phase: String, Codable {
        /// No capture screen that the watch can control is open.
        case idle
        case ready, countdown, recording, saving, failed
    }

    var title: String = ""
    var phase: Phase = .idle
    var detail: String = ""
    var torchAvailable = false
    var torchOn = false

    static let idle = WatchState()
}

/// Commands from the watch to the phone.
enum WatchCommand: String, Codable {
    case record, stop, toggleTorch, showColor, showDepth
}

/// Which preview the phone sends to the watch.
enum WatchPreviewKind: String, Codable {
    case color, depth
}

enum WatchKeys {
    /// Message and application-context key for a JSON-encoded `WatchState`.
    static let state = "state"
    /// Message key for a `WatchCommand` raw value.
    static let command = "command"
}
