import SwiftUI

/// Live viewer: the phone's camera or depth preview, the capture state and a record/stop button.
struct WatchContentView: View {
    @EnvironmentObject private var link: PhoneLink

    var body: some View {
        if !link.isConnected {
            VStack(spacing: 6) {
                message(systemImage: "iphone", text: "Open RawScan on your iPhone.")
                if let error = link.lastError {
                    Text(error)
                        .font(.system(size: 11))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                }
                Button("Try again") { link.ping() }
            }
        } else if link.state.phase == .idle {
            message(systemImage: "viewfinder",
                    text: "Open LiDAR mesh or TrueDepth object on the iPhone to see the camera here.")
        } else {
            viewer
        }
    }

    private func message(systemImage: String, text: LocalizedStringKey) -> some View {
        VStack(spacing: 8) {
            Image(systemName: systemImage).font(.title2)
            Text(text)
                .font(.footnote)
                .multilineTextAlignment(.center)
        }
        .padding()
    }

    private var viewer: some View {
        ScrollView {
            VStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8).fill(.black)
                    if let preview = link.preview {
                        Image(uiImage: preview)
                            .resizable()
                            .scaledToFit()
                    } else {
                        ProgressView()
                    }
                    if link.state.phase == .countdown {
                        Text(link.state.detail)
                            .font(.system(size: 48, weight: .bold, design: .rounded))
                            .shadow(radius: 4)
                    }
                }
                .aspectRatio(3 / 4, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 8))

                Picker("Preview", selection: $link.previewKind) {
                    Text("Camera").tag(WatchPreviewKind.color)
                    Text("Depth").tag(WatchPreviewKind.depth)
                }
                .pickerStyle(.navigationLink)

                Text(link.state.title).font(Theme.mono(14, weight: .semibold))
                if !link.state.detail.isEmpty && link.state.phase != .countdown {
                    Text(link.state.detail)
                        .font(Theme.mono(12))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                }

                HStack {
                    recordButton
                    if link.state.torchAvailable {
                        Button { link.send(.toggleTorch) } label: {
                            Image(systemName: link.state.torchOn ? "flashlight.on.fill" : "flashlight.off.fill")
                        }
                        .tint(link.state.torchOn ? Theme.accent : nil)
                        .accessibilityLabel(link.state.torchOn ? Text("Turn torch off") : Text("Turn torch on"))
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var recordButton: some View {
        switch link.state.phase {
        case .ready:
            Button { link.send(.record) } label: {
                Image(systemName: "record.circle.fill").foregroundStyle(Theme.recording)
            }
            .accessibilityLabel(Text("Start recording"))
        case .recording:
            Button { link.send(.stop) } label: {
                Image(systemName: "stop.circle.fill").foregroundStyle(Theme.accent)
            }
            .accessibilityLabel(Text("Stop and save"))
        case .countdown, .saving:
            ProgressView()
        case .failed, .idle:
            EmptyView()
        }
    }
}
