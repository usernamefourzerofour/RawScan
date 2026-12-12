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
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return Data() }
        let rowBytes = width * bytesPerPixel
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

/// Appends one JSON object per line to a file on a serial background queue.
final class JSONLinesWriter {
    private let handle: FileHandle?
    private let queue: DispatchQueue
    private let encoder: JSONEncoder

    init(url: URL, queue: DispatchQueue) {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        handle = try? FileHandle(forWritingTo: url)
        self.queue = queue
        encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    }

    func append<T: Encodable>(_ value: T) {
        queue.async { [handle, encoder] in
            guard let handle, var data = try? encoder.encode(value) else { return }
            data.append(0x0A)
            handle.write(data)
        }
    }

    /// Closes the file after all queued writes.
    func close() {
        queue.sync { try? handle?.close() }
    }
}
