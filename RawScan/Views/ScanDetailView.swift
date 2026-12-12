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

    init(record: ScanRecord) {
        self.record = record
        _name = State(initialValue: record.metadata.name)
        _notes = State(initialValue: record.metadata.notes)
    }

    var body: some View {
        Form {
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

            if record.metadata.mode != .roomPlan,
               FileManager.default.fileExists(atPath: record.folder.appendingPathComponent("frames.jsonl").path) {
                Section {
                    NavigationLink {
                        PlaybackView(folder: record.folder)
                    } label: {
                        Label("Play recording", systemImage: "play.rectangle")
                    }
                }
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
                Button {
                    exportZip()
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
        .sheet(item: $shareItem) { item in
            ShareSheet(items: [item.url])
        }
        .confirmationDialog("Delete this scan?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                deleted = true
                store.delete(record)
                dismiss()
            }
        }
        .onDisappear(perform: saveEdits)
    }

    private func saveEdits() {
        guard !deleted, name != record.metadata.name || notes != record.metadata.notes else { return }
        store.update(record, name: name.isEmpty ? record.metadata.name : name, notes: notes)
    }

    private func exportZip() {
        saveEdits()
        isZipping = true
        errorText = nil
        var current = record
        current.metadata.name = name
        current.metadata.notes = notes
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try store.makeZip(for: current) }
            DispatchQueue.main.async {
                isZipping = false
                switch result {
                case .success(let url): shareItem = ShareItem(url: url)
                case .failure(let error): errorText = error.localizedDescription
                }
            }
        }
    }
}

struct ShareItem: Identifiable {
    let id = UUID()
    let url: URL
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
