import Foundation
import CoreImage
import ImageIO
import CoreVideo
import simd

/// Small helpers for writing raw capture data. Everything here copies bytes; nothing filters or resamples.
enum CaptureIO {
    static let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    /// JPEG of a camera pixel buffer in its native orientation.
    static func jpegData(from pixelBuffer: CVPixelBuffer, quality: Double = 0.9) -> Data? {
        let image = CIImage(cvPixelBuffer: pixelBuffer)
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let key = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
        return ciContext.jpegRepresentation(of: image, colorSpace: colorSpace, options: [key: quality])
    }

    /// Copies a single-plane pixel buffer row by row (dropping row padding) into tightly packed bytes.
    static func packedBytes(of pixelBuffer: CVPixelBuffer, bytesPerPixel: Int) -> Data {
        guard bytesPerPixel > 0, !CVPixelBufferIsPlanar(pixelBuffer),
              CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly) == kCVReturnSuccess else { return Data() }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return Data() }
        let rowBytes = width * bytesPerPixel
        guard rowBytes > 0, rowBytes <= bytesPerRow, height > 0 else { return Data() }
        var data = Data(count: rowBytes * height)
        data.withUnsafeMutableBytes { (out: UnsafeMutableRawBufferPointer) in
            guard let outBase = out.baseAddress else { return }
            for row in 0..<height {
                memcpy(outBase.advanced(by: row * rowBytes), base.advanced(by: row * bytesPerRow), rowBytes)
            }
        }
        return data
    }

    /// Row-major flattening of a 4x4 matrix (simd matrices are stored column by column).
    static func rowMajor(_ m: simd_float4x4) -> [Float] {
        (0..<4).flatMap { row in (0..<4).map { col in m[col][row] } }
    }

    static func rowMajor(_ m: simd_float3x3) -> [Float] {
        (0..<3).flatMap { row in (0..<3).map { col in m[col][row] } }
    }

    static func rowMajor(_ m: simd_float4x3) -> [Float] {
        // 4 columns, 3 rows → a 3x4 matrix.
        (0..<3).flatMap { row in (0..<4).map { col in m[col][row] } }
    }
}

/// A JSONL row commits a frame. All writers and associated payloads are confined to the same serial queue.
final class JSONLinesWriter {
    private let handle: FileHandle
    private let queue: DispatchQueue
    private let encoder: JSONEncoder
    private(set) var count = 0
    private var rollbackError: Error?

    init(url: URL, queue: DispatchQueue) throws {
        try Data().write(to: url, options: .withoutOverwriting)
        handle = try FileHandle(forWritingTo: url)
        self.queue = queue
        encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    }

    /// Enqueue once on the caller's IO queue. Appending must not schedule a second asynchronous write
    /// that might still be pending when the recording ends.
    func appendOnQueue<T: Encodable>(_ value: T, files: [(URL, Data)] = []) throws {
        dispatchPrecondition(condition: .onQueue(queue))
        if let rollbackError { throw rollbackError }
        var line = try encoder.encode(value)
        line.append(0x0A)
        let offset = try handle.offset()
        var written: [URL] = []
        do {
            for (url, bytes) in files {
                guard !bytes.isEmpty else { throw CocoaError(.fileWriteUnknown) }
                guard !FileManager.default.fileExists(atPath: url.path) else { throw CocoaError(.fileWriteFileExists) }
                try bytes.write(to: url, options: .atomic)
                written.append(url)
            }
            do {
                try handle.write(contentsOf: line)
            } catch {
                // ENOSPC can leave half a line. Never append to or finish an unrecoverable stream.
                do {
                    try handle.truncate(atOffset: offset)
                    try handle.seek(toOffset: offset)
                } catch {
                    rollbackError = error
                }
                throw error
            }
            count += 1
        } catch {
            for url in written { try? FileManager.default.removeItem(at: url) }
            throw error
        }
    }

    func closeOnQueue() throws {
        dispatchPrecondition(condition: .onQueue(queue))
        try handle.close()
        if let rollbackError { throw rollbackError }
    }
}
