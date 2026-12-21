# RawScan output format

Each scan is a folder `Documents/Scans/<yyyyMMdd-HHmmss>-<mode>/` (exported as a ZIP of that folder).
The app writes the same text as `README.txt` into every scan, so an agent can read a ZIP on its own.
Source of truth: `RawScan/Store/ScanReadme.swift` (keep this file in sync).

### Standalone LiDAR base (version 4)

Choose **Export as ZIP → Base only** on a LiDAR recording to share one `<folder>-base.zip`.
It can also be created from an older recording. RawScan stages the export in a temporary directory.
It leaves the capture and its version on the phone unchanged.

- Start with `mesh.obj` and `base.jsonl`. The mesh is the entire original OBJ. The base also
  includes `scan.json`, `README.txt` and the complete original `frames.jsonl` and `photos.jsonl`
  where available. Those lists describe the original images, which may be absent.
- `base.jsonl` describes **only the included previews**, one row per JPEG in timestamp order.
  Each row keeps the source pose, timestamp and index. Use `sourceImage` as its unique key across
  the two streams. `image` points into `base/` (`photo_NNNNNN.jpg` or `image_NNNNNN.jpg`).
- JPEGs keep sensor orientation and measure at most 768 pixels on the long side. Both sets of
  image dimensions in each preview row describe the reduced JPEG. The first and second rows of
  its intrinsics are scaled from the original calibration width and height independently. Use
  them directly for the preview. To project depth, multiply the first row by
  `depthWidth / imageWidth` and the second by `depthHeight / imageHeight`.
- `depth` and `confidence`, when present, reference the original unchanged binaries in
  `photos/` or `keyframes/`. Missing JPEGs and invalid-length sensor buffers are excluded
  from the preview list. Light bases use photos only. The original pose lists remain unmodified.
- Large bases sample the sorted recording in evenly spaced groups, preferring frames with depth.
  The app checks the compressed size and retries with fewer previews as needed. If the mesh,
  metadata and one sample cannot fit, choose a larger limit or export a single complete ZIP.
  The counts in `scan.json` refer to the original capture. Count lines in `base.jsonl` to get
  the number of previews.

### Export in parts

Choose 25, 50, 100 or 250 MB. RawScan reserves 1 MB below the decimal limit, verifies the
finished archives and keeps each original frame together. A scan that fits in one part is
exported as a single ZIP. Otherwise each part is a normal ZIP with the same top folder and a
`PARTS.txt` note. Merge their contents into the same folder in any order.

For a split LiDAR recording, send `<folder>-part1of<M>-base.zip` first. It works alone as
described above. Parts 2 through M (`<folder>-part<N>of<M>.zip`) add the original JPEGs and
their corresponding sensor files. Each carries `scan.json`, `README.txt` and the original pose
lists so its frames can be placed even if the base is unavailable. Use rows whose image file
is present. Repeated depth and confidence files are byte-identical. The part number in
`PARTS.txt` is local to that archive. The extra previews never overwrite the originals.

RoomPlan and TrueDepth retain the original layout. Part 1 contains all top-level files and
the numbered frame groups follow in order.

### Light export

LiDAR scans with photos can also be exported "light" (`<folder>-light.zip`, or in parts
`<folder>-light-part<N>of<M>.zip`): the same folder without `keyframes/`. `frames.jsonl` stays (camera
poses), but the image, depth and confidence files it names are missing. Everything else is complete and
unchanged apart from the version 4 additions in a split LiDAR export. A light export has `LIGHT_EXPORT.txt` (export only, not in the scan folder) saying so.

## scan.json

```json
{
  "formatVersion": 3,
  "id": "UUID",
  "name": "LiDAR mesh 12 Dec 2026 at 09:30",
  "mode": "lidarMesh | roomPlan | trueDepth",
  "createdAt": "2026-12-12T08:30:00Z",
  "durationSeconds": 95,
  "notes": "Free text from the user, e.g. reference measurements",
  "units": "meters",
  "coordinateSystem": "Human-readable description of the coordinate system",
  "lighting": "ambient | torch | screen",
  "device": { "model": "iPhone16,1", "systemName": "iOS", "systemVersion": "18.2" },
  "appVersion": "0.1 (1)",
  "files": [ { "path": "mesh.obj", "description": "..." } ],
  "stats": { "vertices": 123456, "faces": 234567 }
}
```

`lighting` is the light the app added during the recording:

- `ambient`: none, only the light in the room.
- `torch`: the rear flash LED was on for at least part of the recording (LiDAR mesh and RoomPlan). The light
  moves with the phone, so colours and highlights change between keyframes.
- `screen`: the screen was white at full brightness and lit the object from the front (TrueDepth).

None of these change the depth data: LiDAR and TrueDepth measure with their own infrared light.

### Format versions

- 1: first version.
- 2: adds `lighting` to `scan.json`. Version 1 scans have no `lighting` field.
- 3: `lidarMesh` scans can have full-resolution photos with their pose: `photos.jsonl` and `photos/`, and a
  `photos` count in `stats`. Nothing else changed; version 2 readers can ignore the new files.
- 4: standalone LiDAR bases and their companion parts add the preview manifest and reduced images
  described above. The version 3 example above represents a stored capture.
  Version 4 exports retain the same JSON schema and describe the base files in `files`.

```text
RawScan scan folder
===================

Captured with RawScan (https://github.com/usernamefourzerofour/RawScan), an iPhone app that saves
raw 3D capture data with as little processing on the phone as possible. Processing, cleaning,
merging and measuring are meant to happen afterwards, e.g. on a computer.

Start with scan.json: mode, date, duration, device, notes from the user (often reference
measurements taken with a tape measure; use them to check scale), the list of files and stats.
If this scan came as several ZIP files (each with a PARTS.txt), unzip all parts into the same
folder for the full export. A LiDAR base ZIP also works on its own. If there is a LIGHT_EXPORT.txt,
keyframes/ was left out on purpose; read it.

"lighting" says what light the app added: "ambient" (none), "torch" (the rear flash LED, at
least part of the time; it moves with the phone) or "screen" (a white screen lit the object
from the front). It affects the colour images only, not the depth.

Conventions
- Units: meters, seconds.
- Matrices in JSON are row-major arrays (m[row][col] flattened row by row).
- Binary depth files: little-endian Float32, one value per pixel in meters, row-major, top-left
  first, no header. Width and height are in the matching JSON line. 0 or NaN = no measurement.
- Images are in the camera sensor's native landscape orientation, not rotated or mirrored.
```

```text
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

photos.jsonl (only if full-resolution photos were taken)
  Sharp photos with pose. The user picks the resolution: the camera's full resolution (ARKit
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
  nearestKeyframe (index of the last keyframe saved before the photo, for its depth map).
photos/photo_NNNNNN.jpg      Full-resolution colour photo from the wide camera.
photos/depth_NNNNNN.bin      LiDAR depth (Float32, meters), if present.
photos/confidence_NNNNNN.bin LiDAR confidence (UInt8: 0 low, 1 medium, 2 high), if present.
```

```text
Mode: roomPlan (Apple RoomPlan)
-------------------------------
room.usdz      Parametric model from RoomPlan: walls, doors, windows, openings and objects as boxes.
room.json      Apple's CapturedRoom encoded as JSON (Codable). Each surface/object has
               "dimensions" (meters), "transform" (4x4 simd matrix in Apple's own Codable
               encoding, NOT the row-major convention above; check the order), category and
               confidence.
roomData.json  Apple's CapturedRoomData: the raw, unprocessed capture data, encoded as JSON.
               Can be re-processed later with RoomBuilder on an Apple device.

Note: RoomPlan always does its own processing on the device to produce room.usdz/room.json.
roomData.json is the closest thing to raw data that RoomPlan offers.
```

```text
Mode: trueDepth (front TrueDepth camera)
----------------------------------------
No mesh is built on the phone. To build one, fuse the depth frames (e.g. TSDF fusion with
ICP registration between frames). The object was usually turned in front of a phone that
stood still, or the phone was moved around the object; the attitude in each frame tells which.

calibration.json
  intrinsicMatrix (3x3, pixels, valid for intrinsicMatrixReferenceDimensions),
  intrinsicMatrixReferenceDimensions, extrinsicMatrix (3x4), pixelSize (mm),
  lensDistortionCenter, lensDistortionLookupTable, inverseLensDistortionLookupTable.
  Scale the intrinsics to the depth and colour resolutions given in frames.jsonl.

frames.jsonl
  One JSON object per captured frame: index, timestamp, color, depth, colorWidth,
  colorHeight, depthWidth, depthHeight, depthDataQuality ("high"/"low"),
  depthDataAccuracy ("absolute"/"relative"), attitude (quaternion x, y, z, w of the phone
  from Core Motion, reference frame xArbitraryZVertical), gravity (x, y, z in g).
frames/color_NNNNNN.jpg   Colour image, registered to the depth map.
frames/depth_NNNNNN.bin   Depth (Float32, meters). Unfiltered: holes are kept as 0/NaN.
```
