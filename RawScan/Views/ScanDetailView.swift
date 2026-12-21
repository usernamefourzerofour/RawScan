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
    @State private var completeFiles: [ScanStore.ExportFile]?
    @State private var lightFiles: [ScanStore.ExportFile]?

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
                    if let lightFiles {
                        Menu {
                            exportButtons(files: completeFiles, light: false)
                        } label: {
                            Text("Complete scan")
                            Text(sizeText(completeFiles))
                        }
                        Menu {
                            exportButtons(files: lightFiles, light: true)
                        } label: {
                            Text("Light: mesh and photos")
                            Text("Without keyframes · \(sizeText(lightFiles))")
                        }
                    } else {
                        exportButtons(files: completeFiles, light: false)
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
            ShareSheet(items: item.urls)
        }
        .confirmationDialog("Delete this scan?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                deleted = true
                store.delete(record)
                dismiss()
            }
        }
        .onDisappear(perform: saveEdits)
        .task { await loadExportSizes() }
    }

    private func saveEdits() {
        guard !deleted, name != record.metadata.name || notes != record.metadata.notes else { return }
        store.update(record, name: name.isEmpty ? record.metadata.name : name, notes: notes)
    }

    /// "One ZIP file" and the part sizes, each with how many ZIP files it gives.
    @ViewBuilder
    private func exportButtons(files: [ScanStore.ExportFile]?, light: Bool) -> some View {
        Button {
            exportZip(light: light, partMegabytes: nil)
        } label: {
            Text("One ZIP file")
            if let files { Text(sizeText(files)) }
        }
        Section("In parts, for apps with an upload limit") {
            ForEach([25, 50, 100, 250], id: \.self) { megabytes in
                Button {
                    exportZip(light: light, partMegabytes: megabytes)
                } label: {
                    Text("Parts under \(megabytes) MB")
                    if let files {
                        let count = ScanStore.planParts(files, maxBytes: ScanStore.partBudget(megabytes: megabytes)).count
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

    private func sizeText(_ files: [ScanStore.ExportFile]?) -> String {
        guard let files else { return "…" }
        return Int64(files.reduce(0) { $0 + $1.size }).formatted(.byteCount(style: .file))
    }

    /// Lists the files once, off the main thread, for the sizes and part counts in the export menu.
    private func loadExportSizes() async {
        let record = record
        let result = await Task.detached(priority: .utility) { () -> ([ScanStore.ExportFile]?, [ScanStore.ExportFile]?) in
            let complete = try? ScanStore.exportFiles(for: record, light: false)
            let light = ScanStore.hasLightExport(record) ? try? ScanStore.exportFiles(for: record, light: true) : nil
            return (complete, light)
        }.value
        completeFiles = result.0
        lightFiles = result.1
    }

    /// One ZIP, or with `partMegabytes` several ZIP parts of at most that size. `light` leaves out keyframes/.
    private func exportZip(light: Bool, partMegabytes: Int?) {
        saveEdits()
        isZipping = true
        errorText = nil
        var current = record
        current.metadata.name = name
        current.metadata.notes = notes
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result {
                try store.makeZips(for: current, light: light,
                                   maxBytes: partMegabytes.map { ScanStore.partBudget(megabytes: $0) })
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
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
