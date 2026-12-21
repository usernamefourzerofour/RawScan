# RawScan output format

Each scan is a folder `Documents/Scans/<yyyyMMdd-HHmmss>-<mode>/` (exported as a ZIP of that folder).
The app writes the same text as `README.txt` into every scan, so an agent can read a ZIP on its own.
Source of truth: `RawScan/Store/ScanReadme.swift` (keep this file in sync).

### Reading one or more ZIPs (version 5)

Each ZIP has an independent manifest, for example `export/part-0002.json`. All parts from one
export share the same `scan.json` and `README.txt`. A fresh export of the same recording gets a new
export ID. Do not mix sets using only their filenames or scan ID.

| Manifest field | Meaning |
| --- | --- |
| `id`, `scanID` | UUID for this export and UUID for the recording, respectively |
| `kind` | `complete`, `light` or `base` |
| `partNumber`, `partCount` | Current part (one-based) and number of archives in this set |
| `isBase` | True for the standalone base or first ZIP in a split LiDAR export |
| `captureFormatVersion` | Version of the original recording before staging the export |
| `files` | Objects with relative `path` and uncompressed `bytes` for every payload file except the manifest itself |

Check a received set on a computer with `python3 tools/check_export.py scan*.zip`. The command
reads ZIPs without extracting them. Exit 0 means the selected export passed the file checks,
2 means parts are missing, and 1 means invalid data. This does not measure optical quality.

### Standalone LiDAR base (introduced in version 4)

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
is present. Repeated depth and confidence files are byte-identical. Part numbers come from
the per-archive manifest. The extra previews never overwrite original JPEGs.

Every TrueDepth part includes the entire frame list and calibration if present. RoomPlan keeps
its model and JSON together. Large indivisible payloads can exceed the requested budget. In that
case the app asks for a larger size or an unsplit export.

### Light export

LiDAR scans with photos can also be exported "light" (`<folder>-light.zip`, or in parts
`<folder>-light-part<N>of<M>.zip`): the same folder without `keyframes/`. `frames.jsonl` stays (camera
poses), but the image, depth and confidence files it names are missing. Everything else is complete and
unchanged apart from the extra preview and export metadata described above. A light export has `LIGHT_EXPORT.txt` (export only, not in the scan folder) saying so.

## scan.json

```json
{
  "formatVersion": 5,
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
  described above.
- 5: new LiDAR photo rows carry `reliableTracking`. Capture stats may include failed or skipped
  samples. Every export carries per-part manifests, including when sharing an older recording.
  Missing legacy fields are unknown. Raw captures on the phone have no export directory.

### Live photo guidance

With normal preview tracking, Record starts a fresh reconstruction without resetting tracking.
The exported camera poses and mesh anchors share a rigid transform to the recording origin,
with gravity up and heading taken from the camera at Record. For nearly vertical views,
the portrait screen's right axis sets the heading. No preview mesh or images are exported.

Only committed photos contribute. A candidate needs a front-facing triangle centre within the image,
0.05–5 m away, with incidence cosine above 0.15 and no nearer reliable depth blocking the centre.
Amber includes unverified views. Lime requires two supported rays from the triangle to distinct
camera positions at least 8° apart. Rotating in place is insufficient.

For a supported ray the capture must be tracked and steady (smoothed translation below 0.3 m/s
and rotation below 0.6 rad/s), with incidence cosine at least 0.35. Test the centre and three
points 80% of the way from the centre to each corner. The centre and at least two of these three
points require confidence 1 or 2, a 1% border margin, and an absolute depth residual within the
larger of 3 cm and 3% of measured depth. No point may be outside the frame or blocked by
a nearer trusted reading. The temporary depth cache uses millimetres. Original files stay Float32.
The overlay retains up to 16 supporting directions per unconfirmed face, treating views
within 0.1° as duplicates. This can leave borderline cases amber during long pans.

The viewfinder casts a ray against the current mesh and uses the nearest triangle's evidence.
For each verified view, it estimates the screen-horizontal translation needed for 8° while
keeping that triangle in view. The estimate is not shown to the user; the legend explains the colours instead.
The estimate can change with new geometry, range and aim. Reaching the angle alone cannot
confirm a face. An automatic shot can then bypass the usual movement threshold once at
that position, subject to the selected interval, tracking and motion limits. Manual mode
never takes that shot automatically. Guidance is transient and does not change the ZIP.

### Guide included with the ZIP

The base introduction is included only when a base is part of the export. Every ZIP gets the common
guide and the section for its capture mode.

```text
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
```

```text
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
```

```text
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
```

```text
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
```
