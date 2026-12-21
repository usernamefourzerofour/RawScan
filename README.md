# RawScan

A free, open-source iPhone app that captures **raw 3D scan data** with as little processing on the phone as
possible, and exports it as a ZIP that an AI agent (or your own scripts) can work with.

Coming to the App Store. A link will be added here after it is approved.

The idea: the phone is a sensor. Cleaning, merging, meshing, measuring and modelling happen afterwards, on a
computer or by an agent, where there is more power and the raw data is still intact.

## Capture modes (v1)

| Mode | Sensor | What you get |
| --- | --- | --- |
| **LiDAR mesh** | Rear LiDAR + wide camera | Raw ARKit mesh (`mesh.obj`, world coordinates, grouped by wall/floor/ceiling/…), plus a keyframe about once a second: JPEG, LiDAR depth, confidence, camera pose and intrinsics. The rear torch can light the scene. Photos and depth can be turned off, leaving only the mesh. |
| **Room (RoomPlan)** | Rear LiDAR | Apple RoomPlan's parametric room (`room.usdz`, `room.json`) plus the raw `CapturedRoomData`. The rear torch can light the scene. |
| **TrueDepth object** | Front TrueDepth camera | Unfiltered depth maps (Float32, meters), colour frames, full camera calibration and phone attitude. No mesh is built on the phone. It records until you stop it, with no time limit. The screen can be a white lamp at full brightness. |

Requires an iPhone with LiDAR (iPhone 12 Pro or later Pro models) for the LiDAR and RoomPlan modes, and Face ID
for TrueDepth.

## Photographing a LiDAR mesh

With photos enabled, the legend shows where to move next. **Magenta** means no candidate photo.
For **amber**, move sideways while keeping the same area in view. **Lime** means two saved photos
with matching depth taken from angles at least 8° apart. Rotating in place gives no extra angle.

Keep the centre dot on the same spot. The guide estimates how much farther to move the phone
sideways, in centimetres. At 2 m, start with about 29 cm. Follow the arrow as you move.
When the angle is sufficient, hold still for the automatic photo or tap the camera in manual
mode. The mesh stays amber until the second photo is saved and its depth checks pass.
If the guide says *Unverified*, try a steadier, more direct view and tap the camera again.

The first mesh appears as soon as ARKit supplies triangles, before photo checks. Preview tracking
can carry over, but mesh and photo capture start at Record. Always check sharpness and visibility
against the exported files.

## Viewing

- **Scan list**: each scan has a thumbnail (the first photo, a preview of the room, or the mode icon) and a
  short name such as "LiDAR mesh 16:58". The date is shown beside the name. Open a scan to rename it or add notes.
- **Playback**: open a LiDAR or TrueDepth scan that has saved frames. Tap the large preview at the top of the
  detail screen (it shows a play button). Playback opens and starts playing: the colour image on top, the
  depth map below (near is yellow, far is purple, black is no measurement). Tap the depth image to read a
  distance. The slider and frame buttons at the bottom pause and step through. A Room scan, or a LiDAR scan
  saved without photos, shows the preview only.
- **Apple Watch live viewer**: open RawScan on the watch while a LiDAR or TrueDepth capture screen is open on
  the phone. It shows a small camera or depth preview and can start and stop the recording. On LiDAR it can
  also switch the rear torch. Handy in TrueDepth mode, where the phone's screen faces the object and can be
  the lamp. Previews are never saved.

## Output format

Every scan is a folder (and a ZIP when exported) with:

- `scan.json` – metadata: mode, date, duration, device model, your notes (e.g. reference measurements), files, stats
- `README.txt` – a plain-text description of the files, so an agent can understand the ZIP on its own
- the raw data for the mode

For a LiDAR recording, choose **Export as ZIP → Base only** to send the whole mesh, camera poses,
smaller JPEGs and corresponding raw depth in one file. Pick the maximum size for the receiving app.
For the original images too, split a complete or light export. Send the ZIP ending in `-base.zip`
first. Each additional part carries the poses needed to place its images independently.

Each archive contains a part manifest under `export/`. Send the ZIPs intact. An AI can use their
IDs to detect mixed sets, list missing parts and match camera poses to available files. The enclosed
README explains geometry, camera conventions and raw binary layout without requiring this repository.

For a local check, run `python3 tools/check_export.py scan*.zip` with the ZIPs from one export.
Run the synthetic validator tests with `python3 -B -m unittest discover -s tools`.

The full format is in [docs/FORMAT.md](docs/FORMAT.md).

## How it was made

RawScan is vibe coded: it was built largely with AI coding agents. Its owner directed the work, tested it on
real devices and decided what to keep.

## Privacy

RawScan has no server, no account, no analytics and no network code. Scans stay on your iPhone until you export
them yourself. They are also visible in the Files app under *On My iPhone › RawScan*.
The privacy policy is in [docs/PRIVACY.md](docs/PRIVACY.md).

Scans of your home can reveal a lot. Never commit real scans to this repository.

## Building

Requirements: Xcode 16 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
xcodegen generate
open RawScan.xcodeproj
```

Run **Product → Test** with the RawScan scheme on an iPhone simulator to check the LiDAR export
using synthetic images and sensor buffers.

The Xcode project and `Info.plist` are generated from `project.yml` and are not checked in.
Scanning needs a real device; the simulator has no LiDAR or TrueDepth camera.

## Credits

Watch screenshot sample: one frame of `freiburg1_desk` from the TUM RGB-D dataset, CC BY 4.0
(https://cvg.cit.tum.de/data/datasets/rgbd-dataset).

## Licence

MIT – see [LICENSE](LICENSE).
