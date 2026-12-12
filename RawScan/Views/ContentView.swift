import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var store: ScanStore
    @State private var activeMode: ScanMode?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(ScanMode.allCases) { mode in
                        Button {
                            activeMode = mode
                        } label: {
                            HStack(spacing: 14) {
                                Image(systemName: mode.systemImage)
                                    .font(.title2)
                                    .frame(width: 36)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(mode.title).font(.headline)
                                    Text(mode.isSupported ? mode.subtitle : String(localized: "Not supported on this device"))
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                        .disabled(!mode.isSupported)
                    }
                } header: {
                    Text("New scan")
                }

                Section {
                    if store.scans.isEmpty {
                        Text("No scans yet.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(store.scans) { record in
                        NavigationLink(value: record) {
                            ScanRow(record: record)
                        }
                    }
                    .onDelete { offsets in
                        offsets.map { store.scans[$0] }.forEach(store.delete)
                    }
                } header: {
                    Text("Scans")
                } footer: {
                    Text("Scans stay on this iPhone. Export a scan as a ZIP to open it on a computer or share it. They are also in the Files app under On My iPhone › RawScan.")
                }
            }
            .navigationTitle("RawScan")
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
}

struct ScanRow: View {
    let record: ScanRecord

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: record.metadata.mode.systemImage)
                .foregroundStyle(.tint)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(record.metadata.name)
                    .lineLimit(1)
                Text(record.metadata.createdAt, format: .dateTime.day().month().hour().minute())
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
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
                    Image(systemName: "exclamationmark.triangle").font(.largeTitle)
                    Text(errorText).multilineTextAlignment(.center)
                    Button("Close") { cancel() }
                        .buttonStyle(.borderedProminent)
                }
                .padding()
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
