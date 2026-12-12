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

The Xcode project and `Info.plist` are generated from `project.yml` and are not checked in.
Scanning needs a real device; the simulator has no LiDAR or TrueDepth camera.

## Credits

Watch screenshot sample: one frame of `freiburg1_desk` from the TUM RGB-D dataset, CC BY 4.0
(https://cvg.cit.tum.de/data/datasets/rgbd-dataset).

## Licence

MIT – see [LICENSE](LICENSE).
