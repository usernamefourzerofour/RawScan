import Foundation
import Combine

/// Keeps scans in `Documents/Scans/<folder>/`, one folder per scan with a `scan.json` and a `README.txt`.
final class ScanStore: ObservableObject {
    @Published private(set) var scans: [ScanRecord] = []

    let root: URL

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    init(root directory: URL? = nil) {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        root = directory ?? documents.appendingPathComponent("Scans", isDirectory: true)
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

    /// Short default name, e.g. "LiDAR mesh 16:58". The date is shown next to it in the list.
    static func defaultName(mode: ScanMode, date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return "\(mode.shortTitle) \(formatter.string(from: date))"
    }

    // MARK: - Writing

    /// Creates an empty folder for a new capture.
    func makeFolder(for mode: ScanMode, at date: Date = Date()) throws -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let name = "\(formatter.string(from: date))-\(mode.rawValue)"
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        var folder = root.appendingPathComponent(name, isDirectory: true)
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        } catch let error as CocoaError where error.code == .fileWriteFileExists {
            // A second capture in this second must never reuse or discard the first one.
            folder = root.appendingPathComponent(name + "-" + UUID().uuidString, isDirectory: true)
            try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        }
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
        try ScanReadme.text(for: result.mode)
            .write(to: result.folder.appendingPathComponent("README.txt"), atomically: true, encoding: .utf8)
        try write(metadata, to: result.folder)
        reload()
        return ScanRecord(metadata: metadata, folder: result.folder)
    }

    func update(_ record: ScanRecord, name: String, notes: String) throws {
        var metadata = record.metadata
        metadata.name = name
        metadata.notes = notes
        try write(metadata, to: record.folder)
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
        let data = try Self.makeEncoder().encode(metadata)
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
            // Ignore Finder metadata and any old export-only files copied back through Files.
            if path.split(separator: "/").contains(where: { $0.hasPrefix(".") }) ||
                path.hasPrefix("export/") || path.hasPrefix("base/") ||
                ["base.jsonl", "LIGHT_EXPORT.txt", "PARTS.txt"].contains(path) { continue }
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

    /// A multi-part LiDAR export starts with the mesh and a compact recording. The same pose
    /// lists travel with each group of originals, so they can be located if part 1 is lost.
    static func exportParts(_ files: [ExportFile], lidar: Bool, maxBytes: Int) -> [[ExportFile]] {
        let estimatedBytes = files.reduce(4_000) { $0 + $1.size + 200 }
        guard estimatedBytes > maxBytes, files.contains(where: { $0.path.contains("/") })
        else { return planParts(files, maxBytes: maxBytes) }
        let top = files.filter { !$0.path.contains("/") }
        // TrueDepth has no mesh. Repeat calibration and the entire trajectory in every frame part.
        let common = top.filter { $0.path == "scan.json" || $0.path == "README.txt" ||
                                  $0.path == "calibration.json" || $0.path.hasSuffix(".jsonl") }
        let budget = maxBytes - common.reduce(0) { $0 + $1.size + 200 }
        let groups = planParts(files.filter { $0.path.contains("/") }, maxBytes: budget)
        if lidar { return [top] + groups.map { common + $0 } }
        return groups.enumerated().map { index, group in (index == 0 ? top : common) + group }
    }

    /// Hard link immutable data only. Metadata in a staging folder must be a new file.
    static func stage(_ path: String, from folder: URL, to root: URL) throws {
        let fm = FileManager.default
        let source = folder.appendingPathComponent(path)
        let target = root.appendingPathComponent(path)
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        do {
            try fm.linkItem(at: source, to: target)
        } catch {
            try fm.copyItem(at: source, to: target)
        }
    }

    private enum ExportError: LocalizedError {
        case tooLarge, noSamples, missingMesh
        var errorDescription: String? {
            switch self {
            case .tooLarge:
                return String(localized: "The mesh, metadata or a single frame exceeds this limit. Choose a larger part size or one full ZIP.")
            case .missingMesh:
                return String(localized: "The scan has no mesh. Export one complete ZIP to share the available data.")
            case .noSamples:
                return String(localized: "No readable camera images were found. Use the complete scan to export the available files.")
            }
        }
    }

    /// One complete ZIP, a light export, a standalone base or a set of independently readable ZIPs.
    func makeZips(for record: ScanRecord, light: Bool, maxBytes: Int?, baseOnly: Bool = false) throws -> [URL] {
        let fm = FileManager.default
        let folder = record.folder.standardizedFileURL
        let name = folder.lastPathComponent
        let baseName = light ? name + "-light" : name
        let output = fm.temporaryDirectory.appendingPathComponent("RawScan-export-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: output, withIntermediateDirectories: true)
        var finished = false
        defer { if !finished { try? fm.removeItem(at: output) } }

        let exportID = UUID()
        let kind: ExportManifest.Kind = baseOnly ? .base : (light ? .light : .complete)
        let files = try Self.exportFiles(for: record, light: light)
        let lidar = record.metadata.mode == .lidarMesh
        let parts: [[ExportFile]]
        if baseOnly {
            parts = [files.filter { !$0.path.contains("/") }]
        } else if let maxBytes {
            parts = Self.exportParts(files, lidar: lidar, maxBytes: maxBytes)
        } else {
            parts = [files]
        }
        let hasBase = lidar && (baseOnly || parts.count > 1)
        if hasBase && (record.metadata.stats["faces"] == 0 || !files.contains(where: { $0.path == "mesh.obj" && $0.size > 0 })) {
            throw ExportError.missingMesh
        }

        // All ZIPs from one request share an identical scan.json and README. Inventory is part-specific.
        var metadata = record.metadata
        metadata.formatVersion = ScanMetadata.currentVersion
        metadata.files.removeAll { ["export/", "base/", "base.jsonl", "PARTS.txt", "LIGHT_EXPORT.txt"].contains($0.path) }
        if light { metadata.files.removeAll { $0.path == "keyframes/" } }
        metadata.files.append(ScanFile(path: "export/", description: "Part manifests. Check these for available files and missing parts."))
        if hasBase {
            metadata.files.append(ScanFile(path: "base.jsonl", description: "Preview poses, calibrated to the included JPEGs. Use sourceImage to match originals."))
            metadata.files.append(ScanFile(path: "base/", description: "Reduced JPEGs. Binary depth and confidence retain their original paths."))
        }
        if light {
            metadata.files.append(ScanFile(path: "LIGHT_EXPORT.txt", description: "Intentional omissions in a light export."))
        }
        if parts.count > 1 {
            metadata.files.append(ScanFile(path: "PARTS.txt", description: "How to combine this set of ZIPs."))
        }
        let readme = hasBase ? ScanReadme.base : ScanReadme.text(for: metadata.mode)
        var urls: [URL] = []
        for (index, entries) in parts.enumerated() {
            let number = index + 1
            let isBase = hasBase && index == 0
            let suffix = parts.count > 1 ? "-part\(number)of\(parts.count)" : ""
            let destination = output.appendingPathComponent(baseName + suffix + (isBase ? "-base.zip" : ".zip"))
            let staging = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? fm.removeItem(at: staging) }
            let root = staging.appendingPathComponent(name)
            // Bound work before the first compression pass, then check actual ZIP bytes.
            var limit = maxBytes.map { max(2, $0 / 220_000) }
            while true {
                try fm.createDirectory(at: root, withIntermediateDirectories: true)
                for file in entries {
                    if file.path == "scan.json" || file.path == "README.txt" { continue }
                    try Self.stage(file.path, from: folder, to: root)
                }
                try write(metadata, to: root)
                try readme.write(to: root.appendingPathComponent("README.txt"), atomically: true, encoding: .utf8)
                if light {
                    try "Light export. The original keyframes/ folder is omitted. frames.jsonl retains the camera poses.\n"
                        .write(to: root.appendingPathComponent("LIGHT_EXPORT.txt"), atomically: true, encoding: .utf8)
                }
                if parts.count > 1 {
                    let instructions = hasBase
                        ? "Part 1 (-base.zip) works alone. Later parts contain originals and pose lists. Matching binary files are identical."
                        : "Part 1 contains the metadata. Files from the same frame are kept together."
                    let note = """
                        RawScan export of \(name), \(parts.count) parts. Read export/part-NNNN.json for this part number and file list.
                        \(instructions)
                        For the full \(light ? "light " : "")export, merge the contents of all parts into the same scan folder.

                        """
                    try note.write(to: root.appendingPathComponent("PARTS.txt"), atomically: true, encoding: .utf8)
                }

                var samples = 0
                if isBase {
                    samples = try LiDARBase.write(from: folder, to: root, light: light, limit: limit)
                    guard samples > 0 else { throw ExportError.noSamples }
                }
                try ExportManifest.write(in: root, metadata: record.metadata, exportID: exportID, kind: kind,
                                         number: number, count: parts.count, isBase: isBase)
                try Self.zip(folder: root, to: destination)
                guard let maxBytes else { break }
                let attributes = try fm.attributesOfItem(atPath: destination.path)
                let bytes = (attributes[.size] as? NSNumber)?.intValue ?? Int.max
                guard bytes > maxBytes else { break }
                // Retry from a clean staging folder. No stale previews, no silently oversized ZIPs.
                guard isBase, samples > 1 else { throw ExportError.tooLarge }
                let scaled = Int(Double(samples) * Double(maxBytes) / Double(bytes) * 0.90)
                limit = max(1, min(samples * 2 / 3, scaled))
                try fm.removeItem(at: root)
            }
            urls.append(destination)
        }
        finished = true
        return urls
    }

    /// Each share owns exactly one temporary folder, even when several share sheets overlap.
    static func removeExport(_ urls: [URL]) {
        guard let directory = urls.first?.deletingLastPathComponent(),
              directory.lastPathComponent.hasPrefix("RawScan-export-"),
              directory.deletingLastPathComponent().standardizedFileURL == FileManager.default.temporaryDirectory.standardizedFileURL
        else { return }
        try? FileManager.default.removeItem(at: directory)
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
