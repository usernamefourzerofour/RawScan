import SwiftUI
import RoomPlan

/// Wraps Apple's RoomCaptureView. Saves the raw CapturedRoomData plus Apple's processed CapturedRoom (USDZ + JSON).
final class RoomPlanController: NSObject, ObservableObject, RoomCaptureViewDelegate {
    enum State: Equatable {
        case ready, scanning, processing, done, failed(String)
    }

    @Published private(set) var state: State = .ready

    let captureView: RoomCaptureView
    private let folder: URL
    private var startedAt = Date()
    private var stoppedAt = Date()
    private var finalRoom: CapturedRoom?
    private var savedRawData = false

    init(folder: URL) {
        self.folder = folder
        captureView = RoomCaptureView(frame: .zero)
        super.init()
        captureView.delegate = self
    }

    // RoomCaptureViewDelegate inherits NSCoding; RawScan never archives the controller.
    required init?(coder: NSCoder) {
        return nil
    }

    func encode(with coder: NSCoder) {}

    func start() {
        startedAt = Date()
        captureView.captureSession.run(configuration: RoomCaptureSession.Configuration())
        state = .scanning
    }

    /// Stops scanning; RoomPlan then processes the room on the device and shows the result.
    func stop() {
        stoppedAt = Date()
        state = .processing
        captureView.captureSession.stop()
    }

    func cancel() {
        captureView.captureSession.stop()
    }

    // MARK: - RoomCaptureViewDelegate

    func captureView(shouldPresent roomDataForProcessing: CapturedRoomData, error: Error?) -> Bool {
        if let error {
            state = .failed(error.localizedDescription)
            return false
        }
        if let data = try? Self.encoder.encode(roomDataForProcessing) {
            savedRawData = (try? data.write(to: folder.appendingPathComponent("roomData.json"), options: .atomic)) != nil
        }
        return true
    }

    func captureView(didPresent processedResult: CapturedRoom, error: Error?) {
        if let error {
            state = .failed(error.localizedDescription)
            return
        }
        finalRoom = processedResult
        state = .done
    }

    // MARK: - Saving

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()

    func save() throws -> CaptureResult {
        guard let room = finalRoom else {
            throw CocoaError(.fileWriteUnknown)
        }
        try room.export(to: folder.appendingPathComponent("room.usdz"), exportOptions: .parametric)
        let json = try Self.encoder.encode(room)
        try json.write(to: folder.appendingPathComponent("room.json"), options: .atomic)

        var files = [
            ScanFile(path: "room.usdz", description: "Parametric RoomPlan model (walls, doors, windows, openings, objects)."),
            ScanFile(path: "room.json", description: "Apple CapturedRoom as JSON: dimensions, transforms, categories."),
        ]
        if savedRawData {
            files.append(ScanFile(path: "roomData.json", description: "Apple CapturedRoomData: raw, unprocessed capture data."))
        }
        return CaptureResult(
            folder: folder,
            mode: .roomPlan,
            startedAt: startedAt,
            duration: stoppedAt.timeIntervalSince(startedAt),
            coordinateSystem: "RoomPlan world: right-handed, Y up, meters",
            files: files,
            stats: ["walls": room.walls.count, "doors": room.doors.count, "windows": room.windows.count,
                    "openings": room.openings.count, "objects": room.objects.count, "floors": room.floors.count]
        )
    }
}

struct RoomCaptureViewRepresentable: UIViewRepresentable {
    let controller: RoomPlanController

    func makeUIView(context: Context) -> RoomCaptureView { controller.captureView }
    func updateUIView(_ uiView: RoomCaptureView, context: Context) {}
}
