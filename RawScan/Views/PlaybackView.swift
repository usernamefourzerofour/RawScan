import SwiftUI
import UIKit

/// One recorded frame, read from `frames.jsonl` (TrueDepth) or the keyframes in `frames.jsonl` (LiDAR mesh).
struct PlaybackFrame {
    var timestamp: Double
    var image: URL
    var depth: URL?
    var depthWidth: Int
    var depthHeight: Int
}

/// Loads frames and renders them for playback. Reads the saved files only; nothing is written.
final class PlaybackModel: ObservableObject {
    @Published private(set) var frames: [PlaybackFrame] = []
    @Published private(set) var index = 0
    @Published private(set) var image: UIImage?
    @Published private(set) var depthImage: CGImage?
    @Published private(set) var range: (near: Float, far: Float)?
    @Published private(set) var isLoading = true
    @Published var isPlaying = false

    private let folder: URL
    private let queue = DispatchQueue(label: "rawscan.playback", qos: .userInitiated)
    private var currentDepth: [Float] = []
    private var currentDepthSize = (0, 0)
    private var playTask: Task<Void, Never>?
    private var renderGeneration = 0

    init(folder: URL) {
        self.folder = folder
    }

    var hasDepth: Bool { frames.contains { $0.depth != nil } }

    func load() {
        queue.async {
            let frames = Self.readFrames(in: self.folder)
            let range = Self.depthRange(of: frames)
            DispatchQueue.main.async {
                self.frames = frames
                self.range = range
                self.isLoading = false
                self.show(0)
                // Start playing right away when the screen opens.
                self.play()
            }
        }
    }

    func show(_ newIndex: Int) {
        guard !frames.isEmpty else { return }
        index = min(max(newIndex, 0), frames.count - 1)
        let frame = frames[index]
        let range = self.range
        renderGeneration += 1
        let generation = renderGeneration
        queue.async {
            let image = UIImage(contentsOfFile: frame.image.path)
            var depth: [Float] = []
            var depthImage: CGImage?
            if let url = frame.depth, let values = Self.readDepth(url, count: frame.depthWidth * frame.depthHeight) {
                depth = values
                if let range {
                    depthImage = values.withUnsafeBufferPointer {
                        DepthColormap.image(depth: $0, width: frame.depthWidth, height: frame.depthHeight,
                                            near: range.near, far: range.far)
                    }
                }
            }
            DispatchQueue.main.async {
                guard generation == self.renderGeneration else { return }
                self.image = image
                self.depthImage = depthImage
                self.currentDepth = depth
                self.currentDepthSize = (frame.depthWidth, frame.depthHeight)
            }
        }
    }

    /// Depth in meters at a point given as fractions (0...1) of the depth image's width and height.
    func depth(atFractionX fx: CGFloat, y fy: CGFloat) -> Float? {
        let (width, height) = currentDepthSize
        guard width > 0, height > 0, currentDepth.count == width * height else { return nil }
        let x = min(max(Int(fx * CGFloat(width)), 0), width - 1)
        let y = min(max(Int(fy * CGFloat(height)), 0), height - 1)
        let value = currentDepth[y * width + x]
        return value.isFinite && value > 0 ? value : nil
    }

    func togglePlay() {
        isPlaying ? pause() : play()
    }

    func play() {
        guard frames.count > 1 else { return }
        if index >= frames.count - 1 { show(0) }
        isPlaying = true
        playTask = Task { @MainActor [weak self] in
            while let self, self.isPlaying, self.index < self.frames.count - 1 {
                let delay = self.frames[self.index + 1].timestamp - self.frames[self.index].timestamp
                try? await Task.sleep(nanoseconds: UInt64(min(max(delay, 0.03), 2) * 1_000_000_000))
                guard !Task.isCancelled, self.isPlaying else { return }
                self.show(self.index + 1)
            }
            if !Task.isCancelled { self?.isPlaying = false }
        }
    }

    func pause() {
        isPlaying = false
        playTask?.cancel()
        playTask = nil
    }

    // MARK: - Reading

    private static func readFrames(in folder: URL) -> [PlaybackFrame] {
        guard let text = try? String(contentsOf: folder.appendingPathComponent("frames.jsonl"), encoding: .utf8) else {
            return []
        }
        return text.split(separator: "\n").compactMap { line in
            guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let imagePath = (object["color"] ?? object["image"]) as? String else { return nil }
            let depthPath = object["depth"] as? String
            return PlaybackFrame(
                timestamp: object["timestamp"] as? Double ?? 0,
                image: folder.appendingPathComponent(imagePath),
                depth: depthPath.map { folder.appendingPathComponent($0) },
                depthWidth: object["depthWidth"] as? Int ?? 0,
                depthHeight: object["depthHeight"] as? Int ?? 0
            )
        }
    }

    private static func readDepth(_ url: URL, count: Int) -> [Float]? {
        guard count > 0, let data = try? Data(contentsOf: url), data.count >= count * 4 else { return nil }
        return data.withUnsafeBytes { raw in
            (0..<count).map { Float(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self))) }
        }
    }

    /// One colour scale for the whole recording, from a sample of up to 15 frames.
    private static func depthRange(of frames: [PlaybackFrame]) -> (near: Float, far: Float)? {
        let withDepth = frames.filter { $0.depth != nil }
        guard !withDepth.isEmpty else { return nil }
        let stride = max(withDepth.count / 15, 1)
        var sample: [Float] = []
        for frame in Swift.stride(from: 0, to: withDepth.count, by: stride).map({ withDepth[$0] }) {
            guard let url = frame.depth,
                  let values = readDepth(url, count: frame.depthWidth * frame.depthHeight) else { continue }
            sample.append(contentsOf: Swift.stride(from: 0, to: values.count, by: 7).map { values[$0] })
        }
        return DepthColormap.range(of: sample)
    }
}

/// Plays back a recording: the colour image on top, the depth map in colour below, like a video.
struct PlaybackView: View {
    @StateObject private var model: PlaybackModel
    @State private var probe: (point: CGPoint, text: String)?

    init(folder: URL) {
        _model = StateObject(wrappedValue: PlaybackModel(folder: folder))
    }

    var body: some View {
        Group {
            if model.isLoading {
                ProgressView()
            } else if model.frames.isEmpty {
                ContentUnavailableView("No frames", systemImage: "film",
                                       description: Text("This scan has no saved images."))
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        cameraSection
                        if model.hasDepth { depthSection }
                    }
                    .padding()
                }
                // The controls stay at the bottom of the screen, so play is always in reach.
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    controls
                        .padding(.horizontal)
                        .padding(.vertical, 10)
                        .background(Self.background.opacity(0.95))
                }
            }
        }
        .background(Self.background)
        .foregroundStyle(.white)
        .toolbarBackground(Self.background, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .navigationTitle("Playback")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if model.isLoading { model.load() } }
        .onDisappear { model.pause() }
        .onChange(of: model.index) { probe = nil }
    }

    private static let background = Theme.background

    private var aspect: CGFloat {
        guard let size = model.image?.size, size.height > 0 else { return 4 / 3 }
        return size.width / size.height
    }

    private var cameraSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Camera").font(.headline)
            if let image = model.image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(aspect, contentMode: .fit)
            } else {
                Rectangle().fill(.black).aspectRatio(aspect, contentMode: .fit)
            }
        }
    }

    private var depthSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Depth · distance to the camera").font(.headline)
            Group {
                if let depthImage = model.depthImage {
                    Image(decorative: depthImage, scale: 1)
                        .resizable()
                        .interpolation(.none)
                } else {
                    Rectangle().fill(Color(red: 0.07, green: 0.07, blue: 0.07))
                }
            }
            .aspectRatio(aspect, contentMode: .fit)
            .overlay {
                GeometryReader { geometry in
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture(coordinateSpace: .local) { location in
                            probeDepth(at: location, in: geometry.size)
                        }
                    if let probe {
                        Circle()
                            .stroke(.white, lineWidth: 2)
                            .frame(width: 14, height: 14)
                            .position(probe.point)
                        Text(probe.text)
                            .font(.caption.monospacedDigit().bold())
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.black.opacity(0.7), in: Capsule())
                            .position(x: min(max(probe.point.x, 40), geometry.size.width - 40),
                                      y: max(probe.point.y - 18, 10))
                    }
                }
            }
            if let range = model.range {
                colorBar(range)
            }
            Text("Tap the depth image to read the distance.")
                .font(.caption)
                .foregroundStyle(.white.opacity(0.7))
        }
    }

    private func colorBar(_ range: (near: Float, far: Float)) -> some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(spacing: 4) {
                Capsule()
                    .fill(LinearGradient(gradient: DepthColormap.gradient, startPoint: .leading, endPoint: .trailing))
                    .frame(height: 12)
                HStack {
                    Text(DepthColormap.format(range.near, far: range.far))
                    Spacer()
                    Text(DepthColormap.format((range.near + range.far) / 2, far: range.far))
                    Spacer()
                    Text(DepthColormap.format(range.far, far: range.far))
                }
                .font(.caption.monospacedDigit())
            }
            HStack(spacing: 6) {
                Rectangle()
                    .fill(Color(red: 0.07, green: 0.07, blue: 0.07))
                    .frame(width: 14, height: 14)
                    .overlay(Rectangle().stroke(.white, lineWidth: 1))
                Text("No depth").font(.caption)
            }
        }
    }

    private var controls: some View {
        VStack(spacing: 8) {
            Slider(
                value: Binding(get: { Double(model.index) }, set: { model.show(Int($0.rounded())) }),
                in: 0...Double(max(model.frames.count - 1, 1)),
                step: 1,
                onEditingChanged: { editing in if editing { model.pause() } }
            )
            .tint(.white)
            .disabled(model.frames.count < 2)
            HStack {
                Button { model.pause(); model.show(model.index - 1) } label: {
                    Image(systemName: "backward.frame.fill")
                }
                .accessibilityLabel(Text("Previous frame"))
                Spacer()
                Button { model.togglePlay() } label: {
                    Image(systemName: model.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 48))
                }
                .accessibilityLabel(model.isPlaying ? Text("Pause") : Text("Play"))
                Spacer()
                Button { model.pause(); model.show(model.index + 1) } label: {
                    Image(systemName: "forward.frame.fill")
                }
                .accessibilityLabel(Text("Next frame"))
            }
            .font(.title2)
            Text("Frame \(model.index + 1) of \(model.frames.count)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.white.opacity(0.7))
        }
    }

    private func probeDepth(at location: CGPoint, in size: CGSize) {
        guard size.width > 0, size.height > 0, let range = model.range else { return }
        let text: String
        if let value = model.depth(atFractionX: location.x / size.width, y: location.y / size.height) {
            text = DepthColormap.format(value, far: range.far)
        } else {
            text = String(localized: "No depth")
        }
        probe = (location, text)
    }
}
