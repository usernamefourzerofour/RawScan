import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var store: ScanStore
    @State private var activeMode: ScanMode?
    @State private var path: [ScanRecord] = []

    var body: some View {
        NavigationStack(path: $path) {
            // A list (not a scroll view) so scans can be swiped to delete.
            List {
                Section {
                    header
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 12, leading: 4, bottom: 0, trailing: 4))
                }
                Section {
                    ForEach(ScanMode.allCases) { mode in
                        ModeCard(mode: mode) { activeMode = mode }
                            .listRowBackground(Color.clear)
                            .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                            .listRowSeparator(.hidden)
                    }
                } header: {
                    SectionLabel("New scan")
                }
                Section {
                    if store.scans.isEmpty {
                        Text("No scans yet.")
                            .foregroundStyle(Theme.secondary)
                            .listRowBackground(Theme.surface)
                    } else {
                        ForEach(store.scans) { record in
                            Button { path.append(record) } label: {
                                ScanRow(record: record)
                            }
                            .buttonStyle(.plain)
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Theme.surface)
                            .listRowSeparatorTint(Theme.line)
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) { store.delete(record) } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                            }
                            .contextMenu {
                                Button(role: .destructive) { store.delete(record) } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                            }
                        }
                    }
                } header: {
                    SectionLabel("Scans", trailing: String(localized: "\(store.scans.count) scans"))
                } footer: {
                    Text("Stored on this iPhone, also in Files › RawScan. Swipe left to delete.")
                        .font(.footnote)
                        .foregroundStyle(Theme.secondary)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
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
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.secondary)
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 18))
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
            ScanThumbnail(record: record, size: 56)
            VStack(alignment: .leading, spacing: 3) {
                Text(record.metadata.name)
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
    }
}

/// Creates the scan folder, shows the right capture screen and saves or discards the result.
struct CaptureContainer: View {
    let mode: ScanMode
    @EnvironmentObject private var store: ScanStore
    @Environment(\.dismiss) private var dismiss
    @State private var folder: URL?
    @State private var errorText: String?
    @State private var pendingSave: CaptureResult?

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
                    if let folder {
                        Text("Any files already saved will stay in Files › On My iPhone › RawScan › Scans › \(folder.lastPathComponent). The scan may be incomplete.")
                            .font(.footnote)
                            .multilineTextAlignment(.center)
                            .foregroundStyle(Theme.secondary)
                    }
                    if let pendingSave {
                        Button("Retry saving") { finish(pendingSave) }
                            .buttonStyle(AccentButtonStyle())
                    }
                    // Closing an error must not discard the capture.
                    Button("Close") { dismiss() }
                        .foregroundStyle(Theme.accent)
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
            // Only the metadata and README need to be written again.
            pendingSave = result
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
