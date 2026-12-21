import Foundation

/// A manifest per archive survives merging ZIPs in any order. "id" groups one export,
/// "scanID" identifies the recording even after exporting it again with different settings.
struct ExportManifest: Codable {
    enum Kind: String, Codable { case complete, light, base }
    struct Entry: Codable {
        let path: String
        let bytes: Int
    }
    let id: UUID
    let scanID: UUID
    let kind: Kind
    let partNumber: Int
    let partCount: Int
    let isBase: Bool
    let captureFormatVersion: Int
    let files: [Entry]

    static func write(in root: URL, metadata: ScanMetadata, exportID: UUID, kind: Kind,
                      number: Int, count: Int, isBase: Bool) throws {
        let fm = FileManager.default
        let entries = try fm.subpathsOfDirectory(atPath: root.path).sorted().compactMap { path -> Entry? in
            let url = root.appendingPathComponent(path)
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values.isRegularFile == true, let size = values.fileSize else { return nil }
            return Entry(path: path, bytes: size)
        }
        let manifest = ExportManifest(id: exportID, scanID: metadata.id, kind: kind, partNumber: number,
                                      partCount: count, isBase: isBase, captureFormatVersion: metadata.formatVersion,
                                      files: entries)
        let directory = root.appendingPathComponent("export")
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent(String(format: "part-%04d.json", number))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(manifest).write(to: destination, options: .atomic)
    }
}
