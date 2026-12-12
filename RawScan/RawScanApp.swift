import SwiftUI

@main
struct RawScanApp: App {
    @StateObject private var store = ScanStore()

    init() {
        WatchLink.shared.activate()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
        }
    }
}
