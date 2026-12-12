# Working on RawScan

RawScan is an iPhone app (Swift, SwiftUI, ARKit, RealityKit, RoomPlan, AVFoundation) that captures raw 3D scan data
(LiDAR mesh + keyframes, RoomPlan, TrueDepth depth frames) and exports it as a ZIP for AI agents to process.

These instructions are for all coding agents (Claude, ChatGPT/Codex, Copilot, …). `CLAUDE.md` only points here.

## Core principle: minimal processing on the phone

- The phone captures and saves. It does **not** clean, merge, weld, decimate, smooth, fill holes or filter depth.
  Allowed: copying sensor buffers, the anchor-to-world transform for the ARKit mesh, JPEG encoding of camera images,
  converting disparity to Float32 depth, and Apple's own unavoidable processing (RoomPlan).
- Keep raw data next to any derived data. If something must be processed, save the raw input too.
- Every new file in a scan folder must be listed in `scan.json` (`files`) and described in the scan's `README.txt`
  (`RawScan/Store/ScanReadme.swift`) **and** in `docs/FORMAT.md`. An agent must be able to understand a ZIP
  without this repo.
- Changing an existing file format: bump `formatVersion` in `ScanMetadata` and describe the change in `docs/FORMAT.md`.

## Public repo: no private data

The repo is public (MIT). Never commit:

- keys, passwords, tokens, certificates, provisioning profiles, team IDs, signing xcconfigs or ExportOptions plists
- real scans, photos or depth data of anyone's home, or anything that shows an address or a person
- personal names, addresses or account details in code, comments, docs or commit messages

Test data must be synthetic or of neutral objects. `.gitignore` blocks `*.zip`, `scans/` and signing files.

## Working with Erik

- Talk to Erik in Danish unless he writes in English. Code, code comments, commit messages, README and docs are in English.
- Keep answers short and clear. Say what an action costs before doing it (see NoMac below).
- Plan and write code first. Only start a Mac when there is something to build, and ask Erik first.
- After every build: summarise errors and warnings briefly and suggest the next step.

## Project layout

| Path | Contents |
| --- | --- |
| `project.yml` | XcodeGen spec. The `.xcodeproj` and `Info.plist` are generated from it and not checked in. |
| `RawScan/RawScanApp.swift` | App entry. |
| `RawScan/Store/` | `ScanModel.swift` (modes, `scan.json` model), `ScanStore.swift` (folders, metadata, ZIP export), `ScanReadme.swift` (the per-scan `README.txt`). |
| `RawScan/Scanning/` | Capture code: `LiDARMeshSession` + `MeshExporter` (OBJ), `RoomPlanController`, `TrueDepthRecorder`, `CaptureIO` helpers. |
| `RawScan/Views/` | SwiftUI screens: scan list, capture screens, scan detail with notes and ZIP export. |
| `RawScan/Resources/` | Asset catalog (app icon), String Catalog, privacy manifest. |
| `RawScan/Views/PlaybackView.swift` | Plays back a recording: colour image and colour-mapped depth (`DepthColormap.swift`). Read-only. |
| `RawScan/Scanning/WatchLink.swift` | Phone side of the Apple Watch live viewer (WatchConnectivity): state, small previews, commands. |
| `RawScanWatch/` | watchOS app: live preview (camera or depth), record/stop and torch. Bundle ID `dk.erik.rawscan.watchkitapp`. |
| `Shared/` | Code compiled into both the iPhone and the watch app: `WatchProtocol.swift`, and `Theme.swift` (colours, fonts and controls of the dark "Instrument" look). |
| `docs/` | `FORMAT.md` (output format), `TODO.md` (open work). |

Names: app, target, scheme and project are **RawScan**. Bundle ID `dk.erik.rawscan`. iPhone only, portrait, iOS 17+.
Swift 5 language mode for now.

## Conventions

- Scans live in `Documents/Scans/<yyyyMMdd-HHmmss>-<mode>/`.
- Units are meters and seconds. Matrices in JSON are row-major. Binary depth is little-endian Float32, no header.
- Heavy work (file writing, OBJ export) runs on a serial background queue, never on the main thread for long.
- Copy what you need out of `ARFrame`/sample buffers right away; don't retain frames (ARKit stalls).
- English only for v1, but user-facing strings go through the String Catalog (`RawScan/Resources/Localizable.xcstrings`);
  use `String(localized:)` for strings returned as `String`.

## Building and testing with NoMac

All Xcode work runs on a NoMac cloud Mac (paid per minute). Ask Erik before starting one; always stop it, also after
a failure. Clone or pull the public repo on the Mac, then:

```sh
xcodegen generate -q
xcodebuild build -project RawScan.xcodeproj -scheme RawScan -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO -quiet
```

Signing for TestFlight uses the files NoMac keeps in `~/.nomac/signing/` on the Mac. Never copy them into the repo.
Scanning can only be tested on a real iPhone (TestFlight); the simulator has no LiDAR or TrueDepth.
