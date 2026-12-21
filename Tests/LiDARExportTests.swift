import XCTest
import UIKit
@testable import RawScan

final class LiDARExportTests: XCTestCase {
    private struct Sample: Decodable {
        let index: Int
        let timestamp: Double
        let image, sourceImage: String
        let imageWidth, imageHeight: Int
        let intrinsics, cameraTransform: [Double]
        let depth, confidence: String?
    }

    private let pose: [Double] = [1, 0, 0, 2, 0, 1, 0, 3, 0, 0, 1, 4, 0, 0, 0, 1]

    /// Two streams with overlapping indices. Photo calibration refers to a smaller sensor image.
    private func fixture() throws -> (URL, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source")
        let target = root.appendingPathComponent("target")
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: 1536, height: 1152)
        let jpeg = UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.9) {
            $0.fill(CGRect(origin: .zero, size: size))
        }
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        for folder in ["photos", "keyframes"] {
            let photo = folder == "photos"
            let directory = source.appendingPathComponent(folder)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var lines = Data()
            for index in 1...(photo ? 3 : 1) {
                let number = String(format: "%06d", index)
                let file = (photo ? "photo_" : "image_") + number + ".jpg"
                try jpeg.write(to: directory.appendingPathComponent(file))
                var row: [String: Any] = [
                    "index": index, "timestamp": photo ? index * 2 : 3, "image": "\(folder)/\(file)",
                    "imageWidth": 1536, "imageHeight": 1152, "cameraTransform": pose,
                    "intrinsics": [600, 0, 512, 0, 600, 384, 0, 0, 1]
                ]
                if photo {
                    row["trigger"] = "auto"
                    row["cameraImageWidth"] = 1024
                    row["cameraImageHeight"] = 768
                } else {
                    row["trackingState"] = "normal"
                }
                if index == 1 {
                    row["depthWidth"] = 2
                    row["depthHeight"] = 1
                    row["depth"] = "\(folder)/depth_\(number).bin"
                    row["confidence"] = "\(folder)/confidence_\(number).bin"
                    try Data([0, 0, 128, 63, 0, 0, 0, 64]).write(to: directory.appendingPathComponent("depth_\(number).bin"))
                    try Data([2, 1]).write(to: directory.appendingPathComponent("confidence_\(number).bin"))
                }
                lines.append(try JSONSerialization.data(withJSONObject: row))
                lines.append(0x0A)
            }
            try lines.write(to: source.appendingPathComponent(photo ? "photos.jsonl" : "frames.jsonl"))
        }
        return (source, target)
    }

    private func samples(in folder: URL) throws -> [Sample] {
        let data = try Data(contentsOf: folder.appendingPathComponent("base.jsonl"))
        return try data.split(separator: 0x0A).map { try JSONDecoder().decode(Sample.self, from: Data($0)) }
    }

    func testBaseKeepsPosesAndRawDepthAndScalesEachCamera() throws {
        let (source, target) = try fixture()
        XCTAssertEqual(try LiDARBase.write(from: source, to: target, light: false, limit: nil), 4)
        let rows = try samples(in: target)
        XCTAssertEqual(Set(rows.map(\.image)).count, 4)
        XCTAssertEqual(rows.compactMap(\.depth).count, 2)
        XCTAssertEqual(rows.compactMap(\.confidence).count, 2)
        for row in rows {
            XCTAssertTrue(row.image.hasPrefix("base/"))
            let jpeg = try XCTUnwrap(UIImage(contentsOfFile: target.appendingPathComponent(row.image).path)?.cgImage)
            XCTAssertEqual(row.imageWidth, jpeg.width)
            XCTAssertEqual(row.imageHeight, jpeg.height)
            XCTAssertLessThanOrEqual(max(jpeg.width, jpeg.height), 768)
            let sx = Double(jpeg.width) / (row.sourceImage.hasPrefix("photos/") ? 1024 : 1536)
            let sy = Double(jpeg.height) / (row.sourceImage.hasPrefix("photos/") ? 768 : 1152)
            XCTAssertEqual(row.intrinsics, [600 * sx, 0, 512 * sx, 0, 600 * sy, 384 * sy, 0, 0, 1])
            XCTAssertEqual(row.cameraTransform, pose)
            for path in [row.depth, row.confidence].compactMap({ $0 }) {
                XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent(path)),
                               try Data(contentsOf: source.appendingPathComponent(path)))
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.appendingPathComponent("base.jsonl").path))
    }

    func testLimitedBaseCoversBeginningAndEnd() throws {
        let (source, target) = try fixture()
        XCTAssertEqual(try LiDARBase.write(from: source, to: target, light: false, limit: 2), 2)
        XCTAssertEqual(try samples(in: target).map(\.timestamp).sorted(), [2, 6])
    }

    func testLightBaseOmitsKeyframesAndMissingFiles() throws {
        let (source, target) = try fixture()
        try FileManager.default.removeItem(at: source.appendingPathComponent("photos/photo_000002.jpg"))
        try FileManager.default.removeItem(at: source.appendingPathComponent("photos/confidence_000001.bin"))
        XCTAssertEqual(try LiDARBase.write(from: source, to: target, light: true, limit: nil), 2)
        let rows = try samples(in: target)
        XCTAssertEqual(rows.map(\.index).sorted(), [1, 3])
        XCTAssertTrue(rows.allSatisfy { $0.sourceImage.hasPrefix("photos/") && $0.confidence == nil })
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.appendingPathComponent("keyframes").path))
    }

    func testSplitKeepsFrameFilesTogetherAndRepeatsPoses() throws {
        let groups = ["000001", "000002"].map { n in
            ["photos/photo_\(n).jpg", "photos/depth_\(n).bin", "photos/confidence_\(n).bin"]
        }
        let metadata = ["scan.json", "README.txt", "photos.jsonl", "frames.jsonl"]
        let top = metadata + ["mesh.obj"]
        let files = (top + groups.flatMap { $0 }).map { ScanStore.ExportFile(path: $0, size: 100_000) }
        let parts = ScanStore.exportParts(files, lidar: true, maxBytes: 900_000)
        XCTAssertEqual(Set(try XCTUnwrap(parts.first).map(\.path)), Set(top))
        let originals = parts.dropFirst().map { Set($0.map(\.path)) }
        XCTAssertEqual(originals.count, groups.count)
        for group in groups { XCTAssertTrue(originals.contains(Set(metadata + group))) }
        XCTAssertEqual(ScanStore.exportParts(files, lidar: true, maxBytes: 2_000_000).count, 1)
    }

    func testBaseZIPUsesSystemArchiverAndPreservesCapture() throws {
        let (source, target) = try fixture()
        let store = ScanStore(root: target)
        let mesh = source.appendingPathComponent("mesh.obj")
        try Data("v 0 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 3\n".utf8).write(to: mesh)
        let capture = CaptureResult(folder: source, mode: .lidarMesh, startedAt: Date(), duration: 7,
                                    coordinateSystem: "Test", files: [], stats: ["photos": 3, "keyframes": 1])
        let record = try store.finish(capture)
        let metadata = source.appendingPathComponent("scan.json")
        let before = try Data(contentsOf: metadata)
        let urls = try store.makeZips(for: record, light: false, maxBytes: 1_000_000, baseOnly: true)
        defer { ScanStore.removeExport(urls) }
        XCTAssertEqual(urls.count, 1)
        let url = try XCTUnwrap(urls.first)
        XCTAssertTrue(url.lastPathComponent.hasSuffix("-base.zip"))
        let zip = try Data(contentsOf: url)
        XCTAssertLessThanOrEqual(zip.count, 1_000_000)
        XCTAssertTrue(zip.starts(with: [0x50, 0x4b, 0x03, 0x04]))
        // ZIP directory names are stored uncompressed, regardless of the compression of the entries.
        for path in ["mesh.obj", "scan.json", "README.txt", "photos.jsonl", "frames.jsonl", "export/part-0001.json",
                     "base.jsonl", "base/photo_000001.jpg", "base/image_000001.jpg", "photos/depth_000001.bin"] {
            XCTAssertNotNil(zip.range(of: Data(path.utf8)), path)
        }
        XCTAssertNil(zip.range(of: Data("photos/photo_000001.jpg".utf8)))
        XCTAssertEqual(before, try Data(contentsOf: metadata))
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.appendingPathComponent("base").path))
        XCTAssertThrowsError(try store.makeZips(for: record, light: false, maxBytes: 100, baseOnly: true))
        try FileManager.default.removeItem(at: mesh)
        XCTAssertThrowsError(try store.makeZips(for: record, light: false, maxBytes: 1_000_000, baseOnly: true))
    }

    func testTruncatedDepthRemovesAssociatedConfidence() throws {
        let (source, target) = try fixture()
        try Data([0]).write(to: source.appendingPathComponent("photos/depth_000001.bin"))
        XCTAssertEqual(try LiDARBase.write(from: source, to: target, light: true, limit: nil), 3)
        let first = try XCTUnwrap(samples(in: target).first)
        XCTAssertNil(first.depth)
        XCTAssertNil(first.confidence)
    }

    func testSameSecondCapturesAreIndependentAndNamesSurviveReload() throws {
        let (_, target) = try fixture()
        let store = ScanStore(root: target)
        let instant = Date()
        let first = try store.makeFolder(for: .lidarMesh, at: instant)
        let capture = CaptureResult(folder: first, mode: .lidarMesh, startedAt: instant, duration: 1,
                                    coordinateSystem: "Test", files: [], stats: [:])
        let record = try store.finish(capture)
        let year = Calendar.current.component(.year, from: instant)
        let name = "LiDAR mesh workshop \(year)"
        try store.update(record, name: name, notes: "Test")
        let second = try store.makeFolder(for: .lidarMesh, at: instant)
        XCTAssertNotEqual(first, second)
        store.discard(folder: second)
        store.reload()
        XCTAssertEqual(store.scans.first?.metadata.name, name)
        XCTAssertEqual(store.scans.first?.id, record.id)
    }

    func testManifestInventoriesOnlyThisPartAndKeepsCaptureVersion() throws {
        let (source, target) = try fixture()
        let store = ScanStore(root: target)
        let capture = CaptureResult(folder: source, mode: .lidarMesh, startedAt: Date(), duration: 1,
                                    coordinateSystem: "Test", files: [], stats: [:])
        var metadata = try store.finish(capture).metadata
        metadata.formatVersion = 3
        let id = UUID()
        try Data([1, 2, 3]).write(to: target.appendingPathComponent("payload.bin"))
        try ExportManifest.write(in: target, metadata: metadata, exportID: id, kind: .complete,
                                 number: 2, count: 3, isBase: false)
        let data = try Data(contentsOf: target.appendingPathComponent("export/part-0002.json"))
        let manifest = try JSONDecoder().decode(ExportManifest.self, from: data)
        XCTAssertEqual(manifest.id, id)
        XCTAssertEqual(manifest.scanID, metadata.id)
        XCTAssertEqual(manifest.captureFormatVersion, 3)
        XCTAssertEqual(manifest.partNumber, 2)
        XCTAssertEqual(manifest.partCount, 3)
        XCTAssertFalse(manifest.isBase)
        XCTAssertEqual(manifest.files.map(\.path), ["payload.bin"])
        XCTAssertEqual(manifest.files.map(\.bytes), [3])
    }

    func testEmptyMeshCannotBePublished() throws {
        let (_, target) = try fixture()
        let obj = target.appendingPathComponent("mesh.obj")
        XCTAssertThrowsError(try MeshExporter.writeOBJ(anchors: [], to: obj))
        XCTAssertFalse(FileManager.default.fileExists(atPath: obj.path))
    }
}
