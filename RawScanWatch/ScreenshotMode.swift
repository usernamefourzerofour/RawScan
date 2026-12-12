import SwiftUI

/// Screenshot mode: App Store screenshots only.
///
/// The watch simulator cannot connect to the phone, so this feeds the real live-viewer UI with a
/// bundled sample and never opens WatchConnectivity. Nothing in the UI can turn it on. It is enabled
/// only by a launch argument, read from the process arguments (a saved default does not count):
///
/// ```
/// xcrun simctl launch booted dk.erik.rawscan.watchkitapp -screenshotMode YES
/// ```
///
/// That shows LiDAR mesh, recording, the colour preview and the torch button. For the TrueDepth
/// depth preview (no torch), add `-screenshotPreview depth`.
enum ScreenshotMode {
    /// True only for `-screenshotMode YES` (also `true` or `1`).
    static let isEnabled: Bool = {
        guard let value = argument("screenshotMode") else { return false }
        switch value.lowercased() {
        case "yes", "true", "1": return true
        default: return false
        }
    }()

    /// Colour camera, unless launched with `-screenshotPreview depth`.
    static var initialKind: WatchPreviewKind {
        argument("screenshotPreview")?.lowercased() == "depth" ? .depth : .color
    }

    /// The capture state the phone would have sent. LiDAR while recording, or TrueDepth for the depth shot.
    static var sampleState: WatchState {
        if initialKind == .depth {
            return WatchState(title: "TrueDepth object", phase: .recording,
                              detail: "Frames: 36 · 00:07", torchAvailable: false, torchOn: false)
        }
        return WatchState(title: "LiDAR mesh", phase: .recording,
                          detail: "Mesh pieces: 12 · Keyframes: 8", torchAvailable: true, torchOn: false)
    }

    // Sample image: one frame of freiburg1_desk (rgb/1305031460.791660.png) from the TUM RGB-D
    // dataset, CC BY 4.0 (https://cvg.cit.tum.de/data/datasets/rgbd-dataset).
    // ScreenshotDepth.jpg is the matching depth frame (depth/1305031460.779201.png), coloured with
    // DepthColormap: near is yellow, far is purple, no measurement is near-black.
    static func image(for kind: WatchPreviewKind) -> UIImage? {
        let name = kind == .depth ? "ScreenshotDepth" : "ScreenshotColor"
        let url = Bundle.main.url(forResource: name, withExtension: "jpg")
            ?? Bundle.main.url(forResource: name, withExtension: "jpg", subdirectory: "Resources")
        guard let url else { return nil }
        return UIImage(contentsOfFile: url.path)
    }

    private static func argument(_ name: String) -> String? {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: "-" + name), index + 1 < args.count else { return nil }
        return args[index + 1]
    }
}
