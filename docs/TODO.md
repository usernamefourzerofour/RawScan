# TODO

## v1 (in progress)

- [x] LiDAR mesh capture with keyframes → `mesh.obj`, `frames.jsonl`, `keyframes/`
- [x] RoomPlan capture → `room.usdz`, `room.json`, `roomData.json`
- [x] TrueDepth capture → `calibration.json`, `frames.jsonl`, `frames/`
- [x] Scan list, notes for the agent, ZIP export, Files app access
- [x] First build on NoMac (built and archived with no compile errors)
- [x] Playback of LiDAR keyframes and TrueDepth frames (colour + colour-mapped depth)
- [x] Apple Watch live viewer (preview, record/stop, torch) – works on a real watch (build 5)
- [ ] Test all three modes on a real iPhone (TestFlight)

## Later

- Object Capture mode (photogrammetry photos + depth, processed off the phone)
- Optional raw LiDAR depth video (all frames, not just keyframes)
- Multi-room RoomPlan (`StructureBuilder`) for a whole floor
- Agent-side toolkit (Python): load a scan, fuse TrueDepth frames, merge mesh anchors, measure rooms
- Swift 6 strict concurrency
