import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// A temporary, self-contained view of a scan. Never resample a sensor buffer or write into the capture.
enum LiDARBase {
    private static let longestSide = 768

    /// Pick from the whole trajectory, even when only a few samples fit. The original pose lists stay intact.
    static func write(from folder: URL, to root: URL, light: Bool, limit: Int?) throws -> Int {
        let fm = FileManager.default
        var rows: [[String: Any]] = []
        let sources = light ? ["photos"] : ["photos", "keyframes"]
        for source in sources {
            let list = folder.appendingPathComponent(source == "photos" ? "photos.jsonl" : "frames.jsonl")
            guard fm.fileExists(atPath: list.path) else { continue }
            let lines = try Data(contentsOf: list).split(separator: 0x0A)
            for line in lines {
                guard var row = try JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                      let path = row["image"] as? String, valid(path, in: source, suffix: "jpg"),
                      fm.fileExists(atPath: folder.appendingPathComponent(path).path) else { continue }
                checkBuffers(in: &row, folder: folder, directory: source)
                rows.append(row)
            }
        }
        rows.sort { ($0["timestamp"] as? Double ?? 0) < ($1["timestamp"] as? Double ?? 0) }
        let count = min(rows.count, max(0, limit ?? rows.count))
        guard count > 0 else { return 0 }
        try fm.createDirectory(at: root.appendingPathComponent("base"), withIntermediateDirectories: true)
        var manifest = Data()
        for i in 0..<count {
            // Preserve the sweep even if one of two alternating streams has no scene depth.
            let bin = (i * rows.count / count)..<((i + 1) * rows.count / count)
            let ideal = count == 1 ? rows.count / 2 : i * (rows.count - 1) / (count - 1)
            let offset = bin.filter { rows[$0]["depth"] != nil }.min {
                abs($0 - ideal) < abs($1 - ideal)
            } ?? ideal
            try autoreleasepool {
                let row = try sample(rows[offset], from: folder, to: root)
                manifest.append(try JSONSerialization.data(withJSONObject: row, options: [.sortedKeys, .withoutEscapingSlashes]))
                manifest.append(0x0A)
            }
        }
        try manifest.write(to: root.appendingPathComponent("base.jsonl"), options: .atomic)
        return count
    }

    private static func valid(_ path: String, in directory: String, suffix: String) -> Bool {
        let filename = (path as NSString).lastPathComponent
        return path == directory + "/" + filename && filename.hasSuffix("." + suffix)
    }

    /// Capture can continue after a sensor or file write fails. Do not promise missing or truncated buffers.
    private static func checkBuffers(in row: inout [String: Any], folder: URL, directory: String) {
        func matches(_ value: Any?, bytes: Int) -> Bool {
            guard let path = value as? String, valid(path, in: directory, suffix: "bin"),
                  let info = try? folder.appendingPathComponent(path).resourceValues(forKeys: [.fileSizeKey])
            else { return false }
            return info.fileSize == bytes
        }
        guard let w = row["depthWidth"] as? Int, (1...65536).contains(w),
              let h = row["depthHeight"] as? Int, (1...65536).contains(h),
              matches(row["depth"], bytes: w * h * 4) else {
            for key in ["depth", "confidence", "depthWidth", "depthHeight"] { row[key] = nil }
            return
        }
        if !matches(row["confidence"], bytes: w * h) { row["confidence"] = nil }
    }

    private static func sample(_ original: [String: Any], from folder: URL, to root: URL) throws -> [String: Any] {
        var row = original
        guard let path = row["image"] as? String, var k = row["intrinsics"] as? [Double], k.count == 9,
              let width = (row["cameraImageWidth"] ?? row["imageWidth"]) as? Int, width > 0,
              let height = (row["cameraImageHeight"] ?? row["imageHeight"]) as? Int, height > 0,
              (row["cameraTransform"] as? [Double])?.count == 16 else { throw CocoaError(.fileReadCorruptFile) }
        let preview = "base/" + (path as NSString).lastPathComponent
        let image = try thumbnail(from: folder.appendingPathComponent(path), to: root.appendingPathComponent(preview))

        // Raw photo intrinsics can refer to the AR camera stream, not the JPEG. Scale both matrix rows.
        for column in 0..<3 {
            k[column] *= Double(image.width) / Double(width)
            k[3 + column] *= Double(image.height) / Double(height)
        }
        row["intrinsics"] = k
        row["sourceImage"] = path
        row["image"] = preview
        row["imageWidth"] = image.width
        row["imageHeight"] = image.height
        row["cameraImageWidth"] = image.width
        row["cameraImageHeight"] = image.height

        // Original paths allow merging in either order. The bytes are identical in both ZIPs.
        for key in ["depth", "confidence"] {
            if let binary = row[key] as? String { try ScanStore.stage(binary, from: folder, to: root) }
        }
        return row
    }

    private static func thumbnail(from input: URL, to output: URL) throws -> (width: Int, height: Int) {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: false, // Keep native sensor orientation.
            kCGImageSourceThumbnailMaxPixelSize: longestSide
        ]
        guard let source = CGImageSourceCreateWithURL(input as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        guard let destination = CGImageDestinationCreateWithURL(output as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.72] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
        return (image.width, image.height)
    }
}
