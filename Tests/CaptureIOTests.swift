import XCTest
@testable import RawScan

final class CaptureIOTests: XCTestCase {
    private let queue = DispatchQueue(label: "rawscan.tests.capture")

    private func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        return folder
    }

    func testFailedPayloadLeavesNoRowOrPartialFilesAndCanRetry() throws {
        let folder = try makeFolder()
        let list = folder.appendingPathComponent("photos.jsonl")
        let image = folder.appendingPathComponent("photo.jpg")
        let depth = folder.appendingPathComponent("depth.bin")
        let missing = folder.appendingPathComponent("missing/depth.bin")
        let writer = try JSONLinesWriter(url: list, queue: queue)
        let bytes = Data([1, 2, 3, 4])
        let row = ["image": "photo.jpg", "depth": "depth.bin"]
        try queue.sync {
            XCTAssertThrowsError(try writer.appendOnQueue(row, files: [(image, bytes), (missing, bytes)]))
            XCTAssertEqual(writer.count, 0)
            XCTAssertFalse(FileManager.default.fileExists(atPath: image.path))
            XCTAssertTrue(try Data(contentsOf: list).isEmpty)
            try writer.appendOnQueue(row, files: [(image, bytes), (depth, bytes)])
            XCTAssertEqual(writer.count, 1)
            try writer.closeOnQueue()
        }
        let data = try Data(contentsOf: list)
        XCTAssertEqual(data.last, 0x0A)
        XCTAssertEqual(try JSONDecoder().decode([String: String].self, from: data), row)
        XCTAssertEqual(try Data(contentsOf: image), bytes)
        XCTAssertEqual(try Data(contentsOf: depth), bytes)
    }

    func testFailedEncodingAndDuplicatePathsPreservePreviousFrame() throws {
        let folder = try makeFolder()
        let list = folder.appendingPathComponent("frames.jsonl")
        let image = folder.appendingPathComponent("image.jpg")
        let writer = try JSONLinesWriter(url: list, queue: queue)
        let data = Data([1, 2])
        try queue.sync {
            try writer.appendOnQueue(["index": 1], files: [(image, data)])
            let before = try Data(contentsOf: list)
            XCTAssertThrowsError(try writer.appendOnQueue(["timestamp": Double.nan]))
            XCTAssertThrowsError(try writer.appendOnQueue(["index": 2], files: [(image, Data([3]))]))
            XCTAssertThrowsError(try JSONLinesWriter(url: list, queue: queue))
            XCTAssertEqual(writer.count, 1)
            try writer.closeOnQueue()
            XCTAssertEqual(try Data(contentsOf: image), data)
            XCTAssertEqual(try Data(contentsOf: list), before)
        }
    }
}
