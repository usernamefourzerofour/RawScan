import Foundation

/// The `README.txt` written into every scan folder, so an AI agent can understand a zip without this repo.
/// Keep it in sync with `docs/FORMAT.md`.
enum ScanReadme {
    static func text(for mode: ScanMode) -> String {
        common + "\n" + specific(for: mode)
    }

    /// Only written into the temporary ZIP staging folder, including when sharing older scans.
    static var base: String {
        let introduction = """
        RawScan LiDAR export (format 5)
        ===============================
        Start with the ZIP ending in -base.zip. That ZIP can be used on its own.
        The mesh and the original pose lists cover the whole capture. For images available in the
        base, read base.jsonl. In an originals-only part, use photos.jsonl and frames.jsonl and
        process only entries whose image exists here. Merge all parts into the same folder to use
        all originals. Identical metadata and sensor files can occur in more than one ZIP.
        scan.json describes the capture and export as a whole. Its stats are original capture counts.

        base.jsonl and base/
          One row per included preview in timestamp order. image names a JPEG in base/ (longest
          side at most 768 pixels). sourceImage names its original photo or keyframe, which may be
          in another ZIP. Use sourceImage as the unique key. The two streams can share index values.
          intrinsics already match imageWidth and imageHeight of the reduced JPEG. cameraTransform,
          timestamp and index are unchanged. depth and confidence, when present, are original files
          at their original paths. Scale the first two rows of intrinsics by depthWidth / imageWidth
          and depthHeight / imageHeight respectively to project depth. The base may include only a
          sample spread across the scan. Use the original lists for the full camera trajectory.
          A light export uses only photos for previews and omits the original keyframe folder.

        """
        return introduction + "\n" + text(for: .lidarMesh)
    }

    private static let common = """
    RawScan scan folder
    ===================

    Captured with RawScan (https://github.com/usernamefourzerofour/RawScan), an iPhone app that saves
    raw 3D capture data with as little processing on the phone as possible. Processing, cleaning,
    merging and measuring are meant to happen afterwards, e.g. on a computer.

    How to read this scan
    ---------------------
    1. Read scan.json for the scan ID, mode, units, coordinate system, stats and notes. Notes may
       include measured dimensions for checking scale. Keep measurements separate from estimates.
    2. In exports, read export/part-NNNN.json in each archive before merging. Combine only equal
       scanID and export id. partNumber starts at 1. Compare received numbers against partCount.
       files lists the paths and byte counts in this ZIP except the manifest itself. Paths are
       relative to this folder. captureFormatVersion identifies the original recording format.
    3. kind is complete, light (no original keyframes) or base (reduced images). isBase identifies
       the independent LiDAR base. Combine parts in any order. Ignore identical duplicates.
       Report missing parts and conflicting copies. You can use a base on its own.
    4. scan.json describes the whole recording. A pose in a JSONL list does not guarantee that its
       image is in this ZIP. Match by relative path. Count only available images and do not count
       a preview and its sourceImage twice. Prefer the original when both are available.
    5. Check each binary length against width * height * bytes per pixel. Exclude invalid samples.
       Report coverage gaps, registration uncertainty and any geometry added during reconstruction.

    "lighting" says what light the app added: "ambient" (none), "torch" (the rear flash LED, at
    least part of the time; it moves with the phone) or "screen" (a white screen lit the object
    from the front). It affects the colour images only, not the depth.

    Conventions
    - Units: meters, seconds.
    - Matrices in JSON are row-major arrays (m[row][col] flattened row by row).
    - Binary depth files: little-endian Float32, one value per pixel in meters, row-major, top-left
      first, no header. Width and height are in the matching JSON line. 0 or NaN = no measurement.
    - Images are in the camera sensor's native landscape orientation, not rotated or mirrored.

    """

    private static func specific(for mode: ScanMode) -> String {
        switch mode {
        case .lidarMesh:
            return """
            Mode: lidarMesh (ARKit scene reconstruction, LiDAR)
            ---------------------------------------------------
            mesh.obj
              Raw ARKit mesh, transformed to world coordinates, nothing merged, simplified or cleaned.
              One object per ARKit mesh anchor ("o anchor_N"). Anchors can overlap slightly at their edges.
              Faces are grouped by ARKit classification ("g wall", "g floor", "g ceiling", "g table",
              "g seat", "g window", "g door", "g none"). Vertex normals are included ("f a//a b//b c//c").

            World coordinate system (ARKit): right-handed, Y points up (against gravity), origin and
            heading are where the phone was when recording started. -Z is roughly the direction the
            phone was facing when recording started.

            frames.jsonl (only if keyframes were captured)
              One JSON object per keyframe (about one per second):
              index, timestamp, image, depth, confidence, imageWidth, imageHeight, depthWidth,
              depthHeight, intrinsics (3x3, pixels, for the full-size image), cameraTransform
              (4x4, camera-to-world; ARKit camera space: +X right, +Y up, -Z forward in landscape-right
              sensor orientation), trackingState.
            keyframes/image_NNNNNN.jpg      Colour image from the wide camera.
            keyframes/depth_NNNNNN.bin      LiDAR depth map (Float32, meters), lower resolution than the image.
                                            Scale intrinsics by depthWidth / imageWidth to use them for depth.
            keyframes/confidence_NNNNNN.bin LiDAR confidence, UInt8 per pixel: 0 low, 1 medium, 2 high.

            photos.jsonl (only if photos were saved)
              Photos with pose. The user picks the resolution: the camera's full resolution (ARKit
              high-resolution frame capture, 12 MP on current iPhones) or the camera stream ARKit tracks with
              (1920x1440). imageWidth/imageHeight give the size; nothing is scaled. Taken
              automatically while the phone moved slowly and had moved or turned since the last photo
              (the user picks how often: by hand only, about every 2 s, every second or twice a second),
              or by hand ("trigger" tells which).
              Use these for textures and detail; use the keyframes for depth and dense coverage.
              One JSON object per photo:
              index, timestamp (same clock as frames.jsonl), trigger ("auto" or "manual"), image,
              imageWidth, imageHeight (the JPEG), cameraImageWidth, cameraImageHeight (the resolution the
              intrinsics are for; scale by imageWidth / cameraImageWidth if they differ), depth, confidence,
              depthWidth, depthHeight (only if ARKit delivered LiDAR depth with the photo), intrinsics (3x3,
              pixels), cameraTransform (4x4, camera-to-world, same conventions as frames.jsonl),
              nearestKeyframe (an earlier or simultaneous keyframe, when available), reliableTracking
              (optional, true when tracking was normal and phone motion was within the capture limits).
              Use the photo's own depth. Reproject any other frame through its own camera pose first.
            photos/photo_NNNNNN.jpg      Original colour photo from the wide camera.
            photos/depth_NNNNNN.bin      LiDAR depth (Float32, meters), if present.
            photos/confidence_NNNNNN.bin LiDAR confidence (UInt8: 0 low, 1 medium, 2 high), if present.

            Reconstructing LiDAR observations
              For either image or depth, scale row 1 of K by targetWidth / referenceWidth and row 2
              by targetHeight / referenceHeight. Use cameraImageWidth/Height as the reference if
              present, otherwise imageWidth/Height. Do not rotate the image without updating K.
              At column u and row v (top left), z is positive depth along the optical axis, in meters.
              Use worldPoint = cameraTransform @ [(u-cx)*z/fx, -(v-cy)*z/fy, -z, 1].
              A transform may drift. Check reprojection and visibility against depth and mesh.

            Live mesh legend (guidance only)
              Magenta means no candidate photo, amber means revisit, lime means two saved photos
              with reliableTracking and matching depth from directions at least 8 degrees apart.
              Keyframes do not count toward lime. The live colours are not baked into mesh.obj.
              A base may omit views, so check the available photos again. The tracking flag is not
              a sharpness measurement. Older photos without that field have unknown tracking quality.
              If present, stats.failedPhotos and failedKeyframes count requests without a saved sample,
              including dropped requests and photos still awaiting a camera response at stop.

            """
        case .roomPlan:
            return """
            Mode: roomPlan (Apple RoomPlan)
            -------------------------------
            room.usdz      Parametric model from RoomPlan: walls, doors, windows, openings and objects as boxes.
            room.json      Apple's CapturedRoom encoded as JSON (Codable). Each surface/object has
                           "dimensions" (meters), "transform" (4x4 simd matrix in Apple's own Codable
                           encoding, NOT the row-major convention above; check the order), category and
                           confidence.
            roomData.json  Optional raw CapturedRoomData when Apple supplied it and saving succeeded.
                           Can be re-processed later with RoomBuilder on an Apple device.

            Note: RoomPlan always does its own processing on the device to produce room.usdz/room.json.
            roomData.json is the closest thing to raw data that RoomPlan offers.

            """
        case .trueDepth:
            return """
            Mode: trueDepth (front TrueDepth camera)
            ----------------------------------------
            No mesh is built on the phone. To build one, fuse the depth frames (e.g. TSDF fusion with
            ICP registration between frames). There are no world poses. Phone attitude describes
            rotation only. It cannot determine translation or the motion of the object.

            calibration.json (only when camera calibration was available)
              intrinsicMatrix (3x3, pixels, valid for intrinsicMatrixReferenceDimensions),
              intrinsicMatrixReferenceDimensions, extrinsicMatrix (3x4), pixelSize (mm),
              lensDistortionCenter, lensDistortionLookupTable, inverseLensDistortionLookupTable.
              Scale the intrinsics to the depth and colour resolutions given in frames.jsonl.
              Distortion tables can be empty. Report missing calibration rather than guessing it.

            frames.jsonl
              One JSON object per captured frame: index, timestamp, color, depth, colorWidth,
              colorHeight, depthWidth, depthHeight, depthDataQuality ("high"/"low"),
              depthDataAccuracy ("absolute"/"relative"), optional attitude (quaternion x, y, z, w of
              the phone from Core Motion, xArbitraryZVertical), optional gravity (x, y, z in g).
              stats.skippedFramePairs, if present, counts pairs rejected during buffer conversion.
              These counters do not include frames dropped by the sensor.
            frames/color_NNNNNN.jpg   Colour image, registered to the depth map.
            frames/depth_NNNNNN.bin   Depth (Float32, meters). Unfiltered: holes are kept as 0/NaN.

            """
        }
    }
}
