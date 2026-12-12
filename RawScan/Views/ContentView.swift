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
            ForEach(ScanMode.allCases) { mode in
                ModeCard(mode: mode) { activeMode = mode }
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

/// A capture mode as a tappable card. All three modes look the same.
struct ModeCard: View {
    let mode: ScanMode
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 16) {
                Image(systemName: mode.systemImage)
                    .font(.system(size: 26))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 36)
                VStack(alignment: .leading, spacing: 4) {
                    Text(mode.shortTitle)
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(Theme.text)
                    Text(mode.isSupported ? mode.specs : String(localized: "Not supported on this device"))
                        .font(Theme.mono(12))
                        .foregroundStyle(Theme.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.headline)
                    .foregroundStyle(Theme.accent)
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18)
                .strokeBorder(mode.isSupported ? Theme.accent : Theme.line, lineWidth: 1))
            .opacity(mode.isSupported ? 1 : 0.45)
        }
        .buttonStyle(.plain)
        .disabled(!mode.isSupported)
    }
}

struct ScanRow: View {
    let record: ScanRecord

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: record.metadata.mode.systemImage)
                .font(.title3)
                .foregroundStyle(Theme.accent)
                .frame(width: 48, height: 48)
                .background(Theme.background, in: RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 3) {
                Text(displayName)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                Text(subtitle)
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

    /// Older scans got long default names such as "LiDAR mesh 12 Dec 2026 at 16:58". Those are shown in the
    /// short form; names the user typed are shown as they are.
    private var displayName: String {
        let metadata = record.metadata
        let year = String(Calendar.current.component(.year, from: metadata.createdAt))
        guard metadata.name.hasPrefix(metadata.mode.title + " "), metadata.name.contains(year) else {
            return metadata.name
        }
        let time = metadata.createdAt.formatted(date: .omitted, time: .shortened)
        return "\(metadata.mode.shortTitle) \(time)"
    }

    /// Duration and, for newer scans, the light used, e.g. "1:18 · torch". The mode is already in the name.
    private var subtitle: String {
        let duration = Self.duration(record.metadata.durationSeconds)
        guard let lighting = record.metadata.lighting else { return duration }
        return "\(duration) · \(lighting)"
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
