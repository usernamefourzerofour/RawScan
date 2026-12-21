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
                  var metadata = try? decoder.decode(ScanMetadata.self, from: data) else { return nil }
            if let short = Self.shortName(forOldDefault: metadata) {
                metadata.name = short
                try? write(metadata, to: folder)
            }
            return ScanRecord(metadata: metadata, folder: folder)
        }
        scans = records.sorted { $0.metadata.createdAt > $1.metadata.createdAt }
    }

    /// Short default name, e.g. "LiDAR mesh 16:58". The date is shown next to it in the list.
    static func defaultName(mode: ScanMode, date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return "\(mode.shortTitle) \(formatter.string(from: date))"
    }

    /// Builds before 7 named scans like "TrueDepth object 12 Dec 2026 at 10:57". Returns the short name for
    /// such an unchanged old default name, or nil for any other name (including names the user typed).
    static func shortName(forOldDefault metadata: ScanMetadata) -> String? {
        let year = String(Calendar.current.component(.year, from: metadata.createdAt))
        guard metadata.name.hasPrefix(metadata.mode.title + " "), metadata.name.contains(year) else { return nil }
        return defaultName(mode: metadata.mode, date: metadata.createdAt)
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
        let name = Self.defaultName(mode: result.mode, date: result.startedAt)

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

    /// A file of a scan folder, with its path inside the folder and its size in bytes.
    struct ExportFile {
        let path: String
        let size: Int
    }

    /// Whether a "light" export (mesh and photos, without keyframes/) differs from the complete scan.
    static func hasLightExport(_ record: ScanRecord) -> Bool {
        let fileManager = FileManager.default
        return record.metadata.mode == .lidarMesh
            && fileManager.fileExists(atPath: record.folder.appendingPathComponent("photos.jsonl").path)
            && fileManager.fileExists(atPath: record.folder.appendingPathComponent("keyframes").path)
    }

    /// The files an export contains. `light` leaves out keyframes/ (the dense video frames).
    static func exportFiles(for record: ScanRecord, light: Bool) throws -> [ExportFile] {
        let fileManager = FileManager.default
        let folder = record.folder.standardizedFileURL
        var files: [ExportFile] = []
        for path in try fileManager.subpathsOfDirectory(atPath: folder.path) {
            if light && (path == "keyframes" || path.hasPrefix("keyframes/")) { continue }
            let attributes = try fileManager.attributesOfItem(atPath: folder.appendingPathComponent(path).path)
            guard attributes[.type] as? FileAttributeType == .typeRegular else { continue }
            files.append(ExportFile(path: path, size: (attributes[.size] as? NSNumber)?.intValue ?? 0))
        }
        return files
    }

    /// The byte budget for parts offered as "up to N MB": 1 MB under the limit, so a part also stays under
    /// services that count 100 MB as exactly 100,000,000 bytes or as 100 MiB.
    static func partBudget(megabytes: Int) -> Int {
        megabytes * 1_000_000 - 1_000_000
    }

    /// Splits files into parts of at most `maxBytes` (uncompressed; the ZIP is not larger than its files
    /// by more than a few hundred bytes per file). Part 1 has every top-level file; files in subfolders
    /// follow in name order, and the files of one frame (same folder and number) stay together.
    static func planParts(_ files: [ExportFile], maxBytes: Int) -> [[ExportFile]] {
        let overhead = 200   // ZIP headers per file
        let topLevel = files.filter { !$0.path.contains("/") }
        let nested = files.filter { $0.path.contains("/") }.sorted { $0.path < $1.path }

        // Group nested files by folder and frame number (e.g. photos/photo_000012.jpg and depth_000012.bin).
        func groupKey(_ path: String) -> String {
            let folderPart = (path as NSString).deletingLastPathComponent
            let stem = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
            let digits = stem.reversed().prefix { $0.isNumber }
            return digits.isEmpty ? path : folderPart + "#" + String(digits.reversed())
        }
        var groups: [[ExportFile]] = []
        var groupIndex: [String: Int] = [:]
        for entry in nested {
            let key = groupKey(entry.path)
            if let index = groupIndex[key] {
                groups[index].append(entry)
            } else {
                groupIndex[key] = groups.count
                groups.append([entry])
            }
        }

        var parts: [[ExportFile]] = [topLevel]
        var partSize = 4_000 + topLevel.reduce(0) { $0 + $1.size + overhead }   // 4 kB for the note files
        for group in groups {
            let size = group.reduce(0) { $0 + $1.size + overhead }
            if partSize + size > maxBytes && !parts[parts.count - 1].isEmpty {
                parts.append([])
                partSize = 4_000
            }
            parts[parts.count - 1].append(contentsOf: group)
            partSize += size
        }
        return parts
    }

    /// Zips a scan with the system's built-in zipper (NSFileCoordinator `.forUploading`).
    /// `light` leaves out keyframes/ and adds LIGHT_EXPORT.txt. With `maxBytes`, the scan is split into
    /// several ZIP files (`<name>-part<N>of<M>.zip`, each with PARTS.txt) for apps that refuse large uploads;
    /// unzipping all parts into one place gives the scan folder. Files are not changed or split.
    func makeZips(for record: ScanRecord, light: Bool, maxBytes: Int?) throws -> [URL] {
        let fileManager = FileManager.default
        let folder = record.folder.standardizedFileURL
        let name = folder.lastPathComponent
        let baseName = light ? name + "-light" : name

        if !light && maxBytes == nil {
            let destination = fileManager.temporaryDirectory
                .appendingPathComponent(baseName).appendingPathExtension("zip")
            try Self.zip(folder: folder, to: destination)
            return [destination]
        }

        let files = try Self.exportFiles(for: record, light: light)
        let parts = maxBytes.map { Self.planParts(files, maxBytes: $0) } ?? [files]
        let lightNote = """
            RawScan light export of scan \(name).
            The folder keyframes/ (dense video frames with LiDAR depth, about one per second) was left out to
            keep the export small. frames.jsonl is still included: it has the camera pose of every keyframe,
            but the image, depth and confidence files it names are not in this export. Everything else
            (scan.json, README.txt, mesh.obj, photos.jsonl and photos/) is complete and unchanged.

            """

        var urls: [URL] = []
        for (index, partFiles) in parts.enumerated() {
            let number = index + 1
            let staging = fileManager.temporaryDirectory
                .appendingPathComponent("zip-part-\(UUID().uuidString)")
            let root = staging.appendingPathComponent(name)
            defer { try? fileManager.removeItem(at: staging) }
            try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
            for file in partFiles {
                let target = root.appendingPathComponent(file.path)
                try fileManager.createDirectory(at: target.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
                // A hard link costs no space; copy if the file system refuses.
                do {
                    try fileManager.linkItem(at: folder.appendingPathComponent(file.path), to: target)
                } catch {
                    try fileManager.copyItem(at: folder.appendingPathComponent(file.path), to: target)
                }
            }
            if light {
                try lightNote.write(to: root.appendingPathComponent("LIGHT_EXPORT.txt"),
                                    atomically: true, encoding: .utf8)
            }
            let destination: URL
            if parts.count > 1 {
                let note = """
                    RawScan export, part \(number) of \(parts.count) of scan \(name).
                    Unzip all \(parts.count) parts into the same folder. Together they make the complete scan \
                    folder \(name)/; no file is split across parts. Part 1 has scan.json, README.txt, the mesh \
                    and the .jsonl lists. The other parts hold more of the subfolders (keyframes/, photos/, ...), \
                    in order; the files of one frame (same number) are always in the same part.
                    This part has \(partFiles.count) files.

                    """
                try note.write(to: root.appendingPathComponent("PARTS.txt"), atomically: true, encoding: .utf8)
                destination = fileManager.temporaryDirectory
                    .appendingPathComponent("\(baseName)-part\(number)of\(parts.count)")
                    .appendingPathExtension("zip")
            } else {
                destination = fileManager.temporaryDirectory
                    .appendingPathComponent(baseName).appendingPathExtension("zip")
            }
            try Self.zip(folder: root, to: destination)
            urls.append(destination)
        }
        return urls
    }

    private static func zip(folder: URL, to destination: URL) throws {
        try? FileManager.default.removeItem(at: destination)
        var coordinatorError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(readingItemAt: folder, options: .forUploading,
                                       error: &coordinatorError) { zipURL in
            do {
                try FileManager.default.copyItem(at: zipURL, to: destination)
            } catch {
                copyError = error
            }
        }
        if let error = coordinatorError ?? copyError { throw error }
    }
}
