# Roadmap

## v1

- LiDAR mesh capture with keyframes: `mesh.obj`, `frames.jsonl`, `keyframes/`
- RoomPlan capture: `room.usdz`, `room.json`, `roomData.json`
- TrueDepth capture until you stop it (no time limit): `calibration.json`, `frames.jsonl`, `frames/`
- Scan list with thumbnails and short names, notes, ZIP export, and the Files app
- Playback of LiDAR keyframes and TrueDepth frames (colour and colour-mapped depth)
- Rear torch for LiDAR and Room scans, and the screen as a lamp for TrueDepth
- Apple Watch live viewer: camera or depth preview, record and stop, and the torch on LiDAR

## Left to test

- All three modes on a real iPhone: capture, playback and ZIP export

## Later

- Object Capture mode (photogrammetry photos + depth, processed off the phone)
- Optional raw LiDAR depth video (all frames, not just keyframes)
- Multi-room RoomPlan (`StructureBuilder`) for a whole floor
- Agent-side toolkit (Python): load a scan, fuse TrueDepth frames, merge mesh anchors, measure rooms
- Swift 6 strict concurrency
