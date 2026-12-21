import SwiftUI

struct ScanDetailView: View {
    let record: ScanRecord
    @EnvironmentObject private var store: ScanStore
    @Environment(\.dismiss) private var dismiss

    @State private var name: String
    @State private var notes: String
    @State private var shareItem: ShareItem?
    @State private var isZipping = false
    @State private var errorText: String?
    @State private var confirmDelete = false
    @State private var deleted = false
    @State private var showPlayback = false

    private struct ExportSummary {
        let size: String
        let counts: [Int: Int]

        init(files: [ScanStore.ExportFile], lidar: Bool) {
            size = Int64(files.reduce(0) { $0 + $1.size }).formatted(.byteCount(style: .file))
            counts = Dictionary(uniqueKeysWithValues: [25, 50, 100, 250].map { mb in
                let bytes = ScanStore.partBudget(megabytes: mb)
                return (mb, ScanStore.exportParts(files, lidar: lidar, maxBytes: bytes).count)
            })
        }
    }

    @State private var complete: ExportSummary?
    @State private var light: ExportSummary?

    init(record: ScanRecord) {
        self.record = record
        _name = State(initialValue: record.metadata.name)
        _notes = State(initialValue: record.metadata.notes)
    }

    /// LiDAR with photos and TrueDepth scans can be played back.
    private var hasRecording: Bool {
        record.metadata.mode != .roomPlan
            && FileManager.default.fileExists(atPath: record.folder.appendingPathComponent("frames.jsonl").path)
    }

    private var canExportBase: Bool {
        record.metadata.mode == .lidarMesh && (hasRecording ||
            FileManager.default.fileExists(atPath: record.folder.appendingPathComponent("photos.jsonl").path))
    }

    var body: some View {
        Form {
            Section {
                if hasRecording {
                    // A button, not a NavigationLink: a link in a Form draws a chevron over the picture.
                    Button {
                        showPlayback = true
                    } label: {
                        ScanPreview(record: record)
                            .overlay {
                                Image(systemName: "play.fill")
                                    .font(.title2)
                                    .foregroundStyle(Theme.background)
                                    .frame(width: 56, height: 56)
                                    .background(Theme.accent, in: Circle())
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("Play recording"))
                } else {
                    ScanPreview(record: record)
                }
            }
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)

            Section("Name") {
                TextField("Name", text: $name)
            }

            Section {
                TextEditor(text: $notes)
                    .frame(minHeight: 100)
            } header: {
                Text("Notes")
            } footer: {
                Text("E.g. which room this is, and a few reference measurements from a tape measure (\"door width 0.82 m\"). Saved in scan.json.")
            }

            Section("Details") {
                LabeledContent("Mode", value: record.metadata.mode.title)
                LabeledContent("Captured") {
                    Text(record.metadata.createdAt, format: .dateTime)
                }
                LabeledContent("Duration") {
                    Text(Duration.seconds(record.metadata.durationSeconds),
                         format: .units(allowed: [.minutes, .seconds], width: .abbreviated))
                }
                ForEach(record.metadata.stats.sorted(by: { $0.key < $1.key }), id: \.key) { item in
                    LabeledContent(item.key) { Text(item.value, format: .number) }
                }
            }

            Section("Files") {
                ForEach(record.metadata.files, id: \.path) { file in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(file.path).font(.body.monospaced())
                        Text(file.description).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }

            Section {
                Menu {
                    if canExportBase {
                        Menu {
                            ForEach([25, 50, 100, 250], id: \.self) { megabytes in
                                Button("Base under \(megabytes) MB") {
                                    exportZip(light: false, partMegabytes: megabytes, baseOnly: true)
                                }
                            }
                        } label: {
                            Text("Base only")
                            Text("One ZIP · mesh, poses, depth and smaller images")
                        }
                    }
                    if let light {
                        Menu {
                            exportButtons(summary: complete, light: false)
                        } label: {
                            Text("Complete scan")
                            Text(complete?.size ?? "…")
                        }
                        Menu {
                            exportButtons(summary: light, light: true)
                        } label: {
                            Text("Light: mesh and photos")
                            Text("Without keyframes · \(light.size)")
                        }
                    } else {
                        exportButtons(summary: complete, light: false)
                    }
                } label: {
                    if isZipping {
                        ProgressView()
                    } else {
                        Label("Export as ZIP", systemImage: "square.and.arrow.up")
                    }
                }
                .disabled(isZipping)

                Button("Delete scan", role: .destructive) { confirmDelete = true }
                    .disabled(isZipping)
            } footer: {
                if canExportBase {
                    Text("Share the base ZIP first. It works on its own. In a split export, part 1 is the base and the other parts add the original images.")
                }
            }

            if let errorText {
                Section { Text(errorText).foregroundStyle(.red) }
            }
        }
        .navigationTitle(name)
        .scrollContentBackground(.hidden)
        .background(Theme.background.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented: $showPlayback) {
            PlaybackView(folder: record.folder)
        }
        .sheet(item: $shareItem) { item in
            ShareSheet(urls: item.urls)
        }
        .confirmationDialog("Delete this scan?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                deleted = true
                store.delete(record)
                dismiss()
            }
        }
        .onDisappear { _ = saveEdits() }
        .task { await loadExportSizes() }
    }

    private func saveEdits() -> Bool {
        guard !deleted else { return false }
        let current = store.scans.first { $0.id == record.id } ?? record
        let resolved = name.isEmpty ? record.metadata.name : name
        guard resolved != current.metadata.name || notes != current.metadata.notes else { return true }
        do {
            try store.update(current, name: resolved, notes: notes)
            return true
        } catch {
            errorText = String(localized: "Could not save your notes. \(error.localizedDescription)")
            return false
        }
    }

    /// "One ZIP file" and the part sizes, each with how many ZIP files it gives.
    @ViewBuilder
    private func exportButtons(summary: ExportSummary?, light: Bool) -> some View {
        Button {
            exportZip(light: light, partMegabytes: nil)
        } label: {
            Text("One ZIP file")
            if let summary { Text(summary.size) }
        }
        Section("In parts, for apps with an upload limit") {
            ForEach([25, 50, 100, 250], id: \.self) { megabytes in
                Button {
                    exportZip(light: light, partMegabytes: megabytes)
                } label: {
                    Text("Parts under \(megabytes) MB")
                    if let count = summary?.counts[megabytes] {
                        if count == 1 {
                            Text("1 ZIP file")
                        } else {
                            Text("\(count) ZIP files")
                        }
                    }
                }
            }
        }
    }

    /// Directory traversal, grouping and sorting can be expensive on longer recordings.
    private func loadExportSizes() async {
        let record = record
        let result = await Task.detached(priority: .utility) { () -> (ExportSummary?, ExportSummary?) in
            guard let files = try? ScanStore.exportFiles(for: record, light: false) else { return (nil, nil) }
            let full = ExportSummary(files: files, lidar: record.metadata.mode == .lidarMesh)
            guard ScanStore.hasLightExport(record) else { return (full, nil) }
            return (full, ExportSummary(files: files.filter { !$0.path.hasPrefix("keyframes/") }, lidar: true))
        }.value
        complete = result.0
        light = result.1
    }

    /// One ZIP, or with `partMegabytes` several ZIP parts of at most that size. `light` leaves out keyframes/.
    private func exportZip(light: Bool, partMegabytes: Int?, baseOnly: Bool = false) {
        guard saveEdits() else { return }
        isZipping = true
        errorText = nil
        var current = record
        current.metadata.name = name.isEmpty ? record.metadata.name : name
        current.metadata.notes = notes
        let snapshot = current
        let store = store
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result {
                try store.makeZips(for: snapshot, light: light,
                                   maxBytes: partMegabytes.map { ScanStore.partBudget(megabytes: $0) },
                                   baseOnly: baseOnly)
            }
            DispatchQueue.main.async {
                isZipping = false
                switch result {
                case .success(let urls): shareItem = ShareItem(urls: urls)
                case .failure(let error): errorText = error.localizedDescription
                }
            }
        }
    }
}

struct ShareItem: Identifiable {
    let id = UUID()
    let urls: [URL]
}

struct ShareSheet: UIViewControllerRepresentable {
    let urls: [URL]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: urls, applicationActivities: nil)
        controller.completionWithItemsHandler = { [urls] _, _, _, _ in
            DispatchQueue.global(qos: .utility).async { ScanStore.removeExport(urls) }
        }
        return controller
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
