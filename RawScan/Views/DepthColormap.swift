import Foundation
import CoreGraphics
import SwiftUI

/// Colours depth values for viewing (playback and the watch preview). Viewing only: saved data is never changed.
/// Near is yellow, far is purple (reversed viridis); no measurement (0 or NaN) is near-black.
enum DepthColormap {
    struct RGB { var r: UInt8; var g: UInt8; var b: UInt8 }

    static let noDepth = RGB(r: 17, g: 17, b: 17)

    /// Viridis from 0 (purple) to 1 (yellow).
    private static let anchors: [(Float, RGB)] = [
        (0.000, RGB(r: 0x44, g: 0x01, b: 0x54)),
        (0.125, RGB(r: 0x47, g: 0x2d, b: 0x7b)),
        (0.250, RGB(r: 0x3b, g: 0x52, b: 0x8b)),
        (0.375, RGB(r: 0x2c, g: 0x72, b: 0x8e)),
        (0.500, RGB(r: 0x21, g: 0x91, b: 0x8c)),
        (0.625, RGB(r: 0x28, g: 0xae, b: 0x80)),
        (0.750, RGB(r: 0x5e, g: 0xc9, b: 0x62)),
        (0.875, RGB(r: 0xad, g: 0xdc, b: 0x30)),
        (1.000, RGB(r: 0xfd, g: 0xe7, b: 0x25)),
    ]

    static let lut: [RGB] = (0..<256).map { i in
        let t = Float(i) / 255
        let upper = anchors.firstIndex { $0.0 >= t } ?? anchors.count - 1
        let lower = max(upper - 1, 0)
        let (t0, c0) = anchors[lower]
        let (t1, c1) = anchors[upper]
        let f = t1 > t0 ? (t - t0) / (t1 - t0) : 0
        func mix(_ a: UInt8, _ b: UInt8) -> UInt8 { UInt8((Float(a) + (Float(b) - Float(a)) * f).rounded()) }
        return RGB(r: mix(c0.r, c1.r), g: mix(c0.g, c1.g), b: mix(c0.b, c1.b))
    }

    /// Colour for a depth value: `near` is yellow, `far` is purple.
    static func color(depth: Float, near: Float, far: Float) -> RGB {
        guard depth.isFinite, depth > 0 else { return noDepth }
        let span = max(far - near, 1e-6)
        let t = 1 - min(max((depth - near) / span, 0), 1)
        return lut[Int(t * 255)]
    }

    /// Gradient for a colour bar from near (leading) to far (trailing).
    static var gradient: Gradient {
        Gradient(colors: anchors.reversed().map {
            Color(red: Double($0.1.r) / 255, green: Double($0.1.g) / 255, blue: Double($0.1.b) / 255)
        })
    }

    /// The 2nd and 98th percentile of the valid values, so a few outliers don't wash out the colours.
    static func range(of values: [Float]) -> (near: Float, far: Float)? {
        let valid = values.filter { $0.isFinite && $0 > 0 }.sorted()
        guard valid.count > 10 else { return nil }
        let near = valid[Int(Float(valid.count - 1) * 0.02)]
        let far = valid[Int(Float(valid.count - 1) * 0.98)]
        return far > near ? (near, far) : (near, near + 0.01)
    }

    /// An RGB image of a depth map, `step` = 1 for full size, 2 for half size and so on.
    static func image(depth: UnsafeBufferPointer<Float>, width: Int, height: Int, step: Int = 1,
                      near: Float, far: Float) -> CGImage? {
        let outWidth = width / step
        let outHeight = height / step
        guard outWidth > 0, outHeight > 0, depth.count >= width * height else { return nil }
        var pixels = [UInt8](repeating: 255, count: outWidth * outHeight * 4)
        for y in 0..<outHeight {
            for x in 0..<outWidth {
                let c = color(depth: depth[(y * step) * width + x * step], near: near, far: far)
                let o = (y * outWidth + x) * 4
                pixels[o] = c.r
                pixels[o + 1] = c.g
                pixels[o + 2] = c.b
            }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: outWidth, height: outHeight, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: outWidth * 4, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// Formats a depth in meters for display: millimeters below 2 m, otherwise meters.
    static func format(_ meters: Float, far: Float) -> String {
        if far < 2 {
            return "\(Int((meters * 1000).rounded())) mm"
        }
        return String(format: "%.2f m", meters)
    }
}
