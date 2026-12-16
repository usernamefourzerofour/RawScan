import SwiftUI
import ImageIO
import QuickLookThumbnailing

/// A small preview of a scan for the list. Made from files already in the scan folder and kept only in memory:
/// nothing is written to the scan folder.
///
/// - LiDAR: the first full-resolution photo (`photos.jsonl`), else the first keyframe, turned upright.
/// - TrueDepth: a camera image a little into `frames.jsonl` (the first ones are often dark), turned upright.
/// - Room: a Quick Look thumbnail of `room.usdz`.
/// - Otherwise (e.g. LiDAR without photos): the mode icon.
struct ScanThumbnail: View {
    let record: ScanRecord
    var size: CGFloat = 48

    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Theme.background
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: record.metadata.mode.systemImage)
                    .font(.title3)
                    .foregroundStyle(Theme.accent)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .task(id: record.folder) {
            image = await ThumbnailLoader.shared.thumbnail(for: record, pixelSize: size * 3)
        }
        .accessibilityHidden(true)
    }
}

/// A large preview at the top of a scan's detail screen, made the same way as the list thumbnail.
struct ScanPreview: View {
    let record: ScanRecord

    @State private var image: UIImage?
    @State private var loaded = false

    var body: some View {
        ZStack {
            Theme.surface
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
            } else if loaded {
                VStack(spacing: 8) {
                    Image(systemName: record.metadata.mode.systemImage)
                        .font(.system(size: 40))
                    Text("No preview").font(Theme.mono(12))
                }
                .foregroundStyle(Theme.accent)
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 320)
        .clipShape(RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Theme.line, lineWidth: 1))
        .task(id: record.folder) {
            image = await ThumbnailLoader.shared.thumbnail(for: record, pixelSize: 640)
            loaded = true
        }
        .accessibilityHidden(true)
    }
}

final class ThumbnailLoader {
    static let shared = ThumbnailLoader()

    private let cache = NSCache<NSString, UIImage>()
    private let queue = DispatchQueue(label: "dk.erik.rawscan.thumbnails", qos: .utility)

    func thumbnail(for record: ScanRecord, pixelSize: CGFloat) async -> UIImage? {
        let key = "\(record.folder.path)#\(Int(pixelSize))" as NSString
        if let cached = cache.object(forKey: key) { return cached }

        let image: UIImage?
        switch record.metadata.mode {
        case .lidarMesh:
            // Prefer the first sharp full-resolution photo, then the first keyframe.
            if let photo = await firstFrame(in: record.folder, list: "photos.jsonl", pixelSize: pixelSize,
                                            orientation: .right) {
                image = photo
            } else {
                image = await firstFrame(in: record.folder, pixelSize: pixelSize, orientation: .right)
            }
        case .trueDepth:
            // Skip the first frames: the camera (and the screen lamp) is still adjusting and they are often black.
            image = await firstFrame(in: record.folder, pixelSize: pixelSize, orientation: .leftMirrored, skip: 45)
        case .roomPlan:
            image = await quickLook(record.folder.appendingPathComponent("room.usdz"), pixelSize: pixelSize)
        }
        if let image { cache.setObject(image, forKey: key) }
        return image
    }

    /// The first camera image listed in `frames.jsonl`, downsampled. Camera images are stored in the sensor's
    /// orientation, so `orientation` turns them upright for a phone held in portrait.
    private func firstFrame(in folder: URL, list: String = "frames.jsonl", pixelSize: CGFloat,
                            orientation: UIImage.Orientation, skip: Int = 0) async -> UIImage? {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: Self.loadFirstFrame(in: folder, list: list, pixelSize: pixelSize,
                                                                   orientation: orientation, skip: skip))
            }
        }
    }

    private static func loadFirstFrame(in folder: URL, list: String, pixelSize: CGFloat,
                                       orientation: UIImage.Orientation, skip: Int) -> UIImage? {
        guard let handle = try? FileHandle(forReadingFrom: folder.appendingPathComponent(list)) else {
            return nil
        }
        defer { try? handle.close() }
        // Read only the start of the file. The last line read may be cut off, so it is not used unless it is
        // the only one.
        guard let data = try? handle.read(upToCount: 512 * 1024) else { return nil }
        let lines = data.split(separator: UInt8(ascii: "\n"))
        guard !lines.isEmpty else { return nil }
        let line = lines[min(skip, max(0, lines.count - 2))]
        guard let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
              let path = (object["color"] ?? object["image"]) as? String,
              let source = CGImageSourceCreateWithURL(folder.appendingPathComponent(path) as CFURL, nil) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: pixelSize * 2,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: cgImage, scale: 1, orientation: orientation)
    }

    private func quickLook(_ url: URL, pixelSize: CGFloat) async -> UIImage? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: pixelSize, height: pixelSize),
                                                   scale: 1, representationTypes: .thumbnail)
        return try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).uiImage
    }
}
