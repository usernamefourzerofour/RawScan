import Foundation

/// Keeps scans in `Documents/Scans/<folder>/`, one folder per scan with a `scan.json` and a `README.txt`.
final class ScanStore: ObservableObject {
    @Published private(set) var scans: [ScanRecord] = []

    let root: URL

    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    init() {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        root = documents.appendingPathComponent("Scans", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        reload()
    }

    // MARK: - Reading

    func reload() {
        let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        let records: [ScanRecord] = folders.compactMap { folder in
            let url = folder.appendingPathComponent("scan.json")
            guard let data = try? Data(contentsOf: url),
                  let metadata = try? decoder.decode(ScanMetadata.self, from: data) else { return nil }
            return ScanRecord(metadata: metadata, folder: folder)
        }
        scans = records.sorted { $0.metadata.createdAt > $1.metadata.createdAt }
    }

    // MARK: - Writing

    /// Creates an empty folder for a new capture.
    func makeFolder(for mode: ScanMode, at date: Date = Date()) throws -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let name = "\(formatter.string(from: date))-\(mode.rawValue)"
        let folder = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Writes `scan.json` and `README.txt` for a finished capture and reloads the list.
    @discardableResult
    func finish(_ result: CaptureResult) throws -> ScanRecord {
        // Short default name, e.g. "LiDAR mesh 16:58". The date is shown next to it in the list.
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        let name = "\(result.mode.shortTitle) \(formatter.string(from: result.startedAt))"

        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"

        var files = result.files
        files.insert(ScanFile(path: "README.txt", description: "Plain-text description of this scan's file format."), at: 0)
        files.insert(ScanFile(path: "scan.json", description: "This metadata file."), at: 0)

        let metadata = ScanMetadata(
            id: UUID(),
            name: name,
            mode: result.mode,
            createdAt: result.startedAt,
            durationSeconds: result.duration.rounded(),
            notes: "",
            coordinateSystem: result.coordinateSystem,
            lighting: result.lighting,
            device: .current,
            appVersion: "\(version) (\(build))",
            files: files,
            stats: result.stats
        )
        try write(metadata, to: result.folder)
        try ScanReadme.text(for: result.mode)
            .write(to: result.folder.appendingPathComponent("README.txt"), atomically: true, encoding: .utf8)
        reload()
        return ScanRecord(metadata: metadata, folder: result.folder)
    }

    func update(_ record: ScanRecord, name: String, notes: String) {
        var metadata = record.metadata
        metadata.name = name
        metadata.notes = notes
        try? write(metadata, to: record.folder)
        reload()
    }

    func delete(_ record: ScanRecord) {
        try? FileManager.default.removeItem(at: record.folder)
        reload()
    }

    /// Removes a folder from a capture that was cancelled.
    func discard(folder: URL) {
        try? FileManager.default.removeItem(at: folder)
    }

    private func write(_ metadata: ScanMetadata, to folder: URL) throws {
        let data = try encoder.encode(metadata)
        try data.write(to: folder.appendingPathComponent("scan.json"), options: .atomic)
    }

    // MARK: - Export

    /// Zips a scan folder with the system's built-in zipper (NSFileCoordinator `.forUploading`).
    func makeZip(for record: ScanRecord) throws -> URL {
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent(record.folder.lastPathComponent)
            .appendingPathExtension("zip")
        try? FileManager.default.removeItem(at: destination)

        var coordinatorError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(readingItemAt: record.folder, options: .forUploading,
                                       error: &coordinatorError) { zipURL in
            do {
                try FileManager.default.copyItem(at: zipURL, to: destination)
            } catch {
                copyError = error
            }
        }
        if let error = coordinatorError ?? copyError { throw error }
        return destination
    }
}
