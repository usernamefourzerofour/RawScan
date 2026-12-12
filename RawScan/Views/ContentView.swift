import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var store: ScanStore
    @State private var activeMode: ScanMode?
    @State private var path: [ScanRecord] = []

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    header
                    newScan
                    recent
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 32)
            }
            .background(Theme.background.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: ScanRecord.self) { record in
                ScanDetailView(record: record)
            }
            .fullScreenCover(item: $activeMode) { mode in
                CaptureContainer(mode: mode)
                    .environmentObject(store)
            }
            .refreshable { store.reload() }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            MeshGlyph()
                .stroke(Theme.accent, style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
                .frame(width: 34, height: 30)
                .accessibilityHidden(true)
            Text("RawScan")
                .font(.system(size: 34, weight: .bold))
                .foregroundStyle(Theme.text)
            Spacer()
        }
        .padding(.top, 12)
    }

    private var newScan: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionLabel("New scan")
            ModeCard(mode: .lidarMesh, large: true) { activeMode = .lidarMesh }
            HStack(spacing: 12) {
                ModeCard(mode: .roomPlan, large: false) { activeMode = .roomPlan }
                ModeCard(mode: .trueDepth, large: false) { activeMode = .trueDepth }
            }
        }
    }

    private var recent: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionLabel("Scans", trailing: String(localized: "\(store.scans.count) scans"))
            if store.scans.isEmpty {
                Text("No scans yet.")
                    .foregroundStyle(Theme.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .card()
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(store.scans.enumerated()), id: \.element.id) { index, record in
                        if index > 0 { Theme.line.frame(height: 1) }
                        Button { path.append(record) } label: {
                            ScanRow(record: record)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button(role: .destructive) { store.delete(record) } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                    }
                }
                .card()
            }
            Text("Scans stay on this iPhone. Export a scan as a ZIP to open it on a computer or share it. They are also in the Files app under On My iPhone › RawScan. Touch and hold a scan to delete it.")
                .font(.footnote)
                .foregroundStyle(Theme.secondary)
        }
    }
}

/// A capture mode as a tappable card. The first mode is shown large.
struct ModeCard: View {
    let mode: ScanMode
    let large: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Group {
                if large {
                    HStack(spacing: 16) {
                        icon(size: 30)
                        text
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(.headline)
                            .foregroundStyle(Theme.accent)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        icon(size: 24)
                        text
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(large ? 18 : 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18)
                .strokeBorder(large && mode.isSupported ? Theme.accent : Theme.line, lineWidth: 1))
            .opacity(mode.isSupported ? 1 : 0.45)
        }
        .buttonStyle(.plain)
        .disabled(!mode.isSupported)
    }

    private func icon(size: CGFloat) -> some View {
        Image(systemName: mode.systemImage)
            .font(.system(size: size))
            .foregroundStyle(large ? Theme.accent : Theme.text)
    }

    private var text: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(mode.shortTitle)
                .font(.system(size: large ? 20 : 17, weight: .bold))
                .foregroundStyle(Theme.text)
            Text(mode.isSupported ? mode.specs : String(localized: "Not supported on this device"))
                .font(Theme.mono(large ? 12 : 11))
                .foregroundStyle(Theme.secondary)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct ScanRow: View {
    let record: ScanRecord

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: record.metadata.mode.systemImage)
                .font(.title3)
                .foregroundStyle(record.metadata.mode == .lidarMesh ? Theme.accent : Theme.text)
                .frame(width: 48, height: 48)
                .background(Theme.background, in: RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 3) {
                Text(record.metadata.name)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                Text("\(record.metadata.mode.shortTitle) · \(Self.duration(record.metadata.durationSeconds))")
                    .font(Theme.mono(12))
                    .foregroundStyle(Theme.secondary)
            }
            Spacer(minLength: 8)
            Text(record.metadata.createdAt, format: .dateTime.day().month(.abbreviated))
                .font(Theme.mono(12))
                .foregroundStyle(Theme.secondary)
        }
        .padding(14)
        .contentShape(Rectangle())
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

extension View {
    /// A dark card with a thin border.
    func card() -> some View {
        background(Theme.surface, in: RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Theme.line, lineWidth: 1))
    }
}

/// Creates the scan folder, shows the right capture screen and saves or discards the result.
struct CaptureContainer: View {
    let mode: ScanMode
    @EnvironmentObject private var store: ScanStore
    @Environment(\.dismiss) private var dismiss
    @State private var folder: URL?
    @State private var errorText: String?

    var body: some View {
        Group {
            if let errorText {
                VStack(spacing: 16) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.largeTitle)
                        .foregroundStyle(Theme.accent)
                    Text(errorText)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(Theme.text)
                    Button("Close") { cancel() }
                        .buttonStyle(AccentButtonStyle())
                }
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.background.ignoresSafeArea())
            } else if let folder {
                switch mode {
                case .lidarMesh:
                    LiDARCaptureScreen(folder: folder, onFinish: finish, onCancel: cancel, onError: fail)
                case .roomPlan:
                    RoomPlanCaptureScreen(folder: folder, onFinish: finish, onCancel: cancel, onError: fail)
                case .trueDepth:
                    TrueDepthCaptureScreen(folder: folder, onFinish: finish, onCancel: cancel, onError: fail)
                }
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.background.ignoresSafeArea())
            }
        }
        .onAppear {
            guard folder == nil, errorText == nil else { return }
            do {
                folder = try store.makeFolder(for: mode)
            } catch {
                errorText = error.localizedDescription
            }
        }
    }

    private func finish(_ result: CaptureResult) {
        do {
            try store.finish(result)
            dismiss()
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func fail(_ message: String) {
        errorText = message
    }

    private func cancel() {
        if let folder { store.discard(folder: folder) }
        dismiss()
    }
}
