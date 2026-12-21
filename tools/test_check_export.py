"""Synthetic archives only. Run python3 -m unittest discover -s tools."""
import json
import tempfile
import unittest
import zipfile
from pathlib import Path

from check_export import audit

JPEG = b"\xff\xd8synthetic\xff\xd9"  # Marker check only. No image decoder is required.
PHOTO = dict(image="photos/photo_000001.jpg", intrinsics=[1] * 9, cameraTransform=[1] * 16,
             depth="photos/depth_000001.bin", confidence="photos/confidence_000001.bin",
             depthWidth=2, depthHeight=1)
BASE = dict(PHOTO, image="base/photo_000001.jpg", sourceImage=PHOTO["image"])
SENSORS = {PHOTO["depth"]: bytes(8), PHOTO["confidence"]: bytes(2)}
ORIGINALS = {PHOTO["image"]: JPEG, **SENSORS}


class CheckExportTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.poses = {"photos.jsonl": json.dumps(PHOTO).encode()}
        self.base = {**self.poses, "mesh.obj": b"mesh", "base.jsonl": json.dumps(BASE).encode(),
                     BASE["image"]: JPEG, **SENSORS}

    def pack(self, files, number=1, count=1, kind="complete", version=5, export_id="E",
             mode="lidarMesh", wrong_size=False, declared=(), stats=None):
        data = {"README.txt": b"Format", "scan.json": json.dumps(
            dict(id="S", formatVersion=version, mode=mode, stats=stats or {},
                 files=[{"path": p} for p in declared])).encode(), **files}
        if count > 1:
            data["PARTS.txt"] = f"RawScan export, part {number} of {count} of scan example.".encode()
        if version == 5:
            inventory = [dict(path=p, bytes=len(v)) for p, v in data.items()]
            if wrong_size:
                inventory[-1]["bytes"] += 1
            manifest = dict(scanID="S", id=export_id, kind=kind, partNumber=number,
                            partCount=count, isBase="base.jsonl" in data, files=inventory)
            data[f"export/part-{number:04d}.json"] = json.dumps(manifest).encode()
        elif number > 1 and version < 4:
            del data["scan.json"], data["README.txt"]
        path = self.root / f"{len(list(self.root.iterdir()))}.zip"
        with zipfile.ZipFile(path, "w") as archive:
            for name, blob in data.items():
                archive.writestr("scan/" + name, blob)
        return path

    def test_base_complete_partial_and_bare_part(self):
        base = self.pack(self.base, 1, 2)
        extra = self.pack({**self.poses, **ORIGINALS}, 2, 2)
        self.assertEqual(audit([extra, base])["status"], "ok")
        self.assertEqual(audit([base])["missingParts"], [2])
        self.assertEqual(audit([extra])["streams"]["photos.jsonl"]["posed"], 1)
        bare = self.pack(ORIGINALS, 2, 2, version=3)
        self.assertEqual(audit([bare])["unlistedJPEGs"], 1)
        first = self.pack({**self.poses, "mesh.obj": b"mesh"}, 1, 2, version=3)
        self.assertEqual(audit([bare, first])["status"], "ok")

    def test_legacy_and_deliberate_omissions(self):
        for version in (1, 2, 3, 5):
            self.assertEqual(audit([self.pack({"mesh.obj": b"mesh"}, version=version)])["status"], "ok")
        for version in (4, 5):
            base = self.pack(self.base, kind="base", version=version)
            self.assertEqual(audit([base])["streams"]["base.jsonl"]["posed"], 1)
        light = {**self.poses, **ORIGINALS, "mesh.obj": b"mesh", "LIGHT_EXPORT.txt": b"light",
                 "frames.jsonl": json.dumps(dict(PHOTO, image="keyframes/image_000001.jpg")).encode()}
        self.assertEqual(audit([self.pack(light, kind="light")])["streams"]["frames.jsonl"]["present"], 0)

    def test_mixed_sets_and_bad_inventory(self):
        base = self.pack(self.base, 1, 2)
        other = self.pack({**self.poses, **ORIGINALS}, 2, 2, export_id="other")
        for group in [[base, other], [base, base], [self.pack(self.base, kind="base", wrong_size=True)]]:
            with self.assertRaises(ValueError):
                audit(group)

    def test_mesh_crc_and_empty_capture(self):
        path = self.pack({"mesh.obj": b"synthetic mesh payload"})
        path.write_bytes(path.read_bytes().replace(b"synthetic mesh payload", b"synthetic mesh corrupt"))
        with self.assertRaises(zipfile.BadZipFile):
            audit([path])
        with self.assertRaises(ValueError):
            audit([self.pack({"mesh.obj": b"header"}, stats={"faces": 0})])

    def test_repeated_metadata_must_match(self):
        first = self.pack(self.base, 1, 2)
        second = self.pack({**self.poses, **ORIGINALS}, 2, 2, stats={"photos": 1})
        with self.assertRaisesRegex(ValueError, "Conflicting copies of scan.json"):
            audit([first, second])

    def test_malformed_or_missing_frame_data(self):
        good = {"mesh.obj": b"mesh", **self.poses, **ORIGINALS}
        for change in [{PHOTO["confidence"]: bytes(1)}, {PHOTO["depth"]: bytes(4)}, {PHOTO["image"]: b"bad"},
                       {"photos.jsonl": b"{"}, {"photos.jsonl": json.dumps(dict(PHOTO, cameraTransform=[])).encode()},
                       {"../unsafe": b"x"}]:
            with self.assertRaises(ValueError):
                audit([self.pack({**good, **change})])
        del good[PHOTO["image"]]
        with self.assertRaises(ValueError):
            audit([self.pack(good)])

    def test_partial_base_still_requires_preview_and_source_pose(self):
        for path in (BASE["image"], "photos.jsonl", PHOTO["depth"]):
            files = self.base.copy()
            del files[path]
            with self.assertRaises(ValueError):
                audit([self.pack(files, count=2)])

    def test_room_plan_allows_optional_raw_data(self):
        files = {"room.usdz": b"room", "room.json": b"{}"}
        self.assertEqual(audit([self.pack(files, mode="roomPlan")])["status"], "ok")

    def test_true_depth_does_not_invent_a_world_pose(self):
        row = dict(color="frames/color_000001.jpg", depth="frames/depth_000001.bin", depthWidth=2, depthHeight=1)
        files = {"frames.jsonl": json.dumps(row).encode(), row["color"]: JPEG, row["depth"]: bytes(8),
                 "calibration.json": json.dumps(dict(intrinsicMatrix=[1] * 9)).encode()}
        archive = self.pack(files, mode="trueDepth")
        report = audit([archive])
        self.assertEqual(report["streams"]["frames.jsonl"]["posed"], 0)
        self.assertTrue(report["hasCalibration"])
        del files["calibration.json"]
        self.assertFalse(audit([self.pack(files, mode="trueDepth")])["hasCalibration"])
        with self.assertRaises(ValueError):
            audit([self.pack(files, mode="trueDepth", declared=["calibration.json"])])

    def test_partial_legacy_counts_are_capture_totals(self):
        contents = {**self.poses, "mesh.obj": b"mesh"}
        first = self.pack(contents, 1, 2, version=3, stats={"photos": 1})
        report = audit([first])
        self.assertEqual(report["status"], "partial")
        self.assertEqual(report["streams"]["photos.jsonl"], dict(listed=1, present=0, posed=0))
        with self.assertRaises(ValueError):
            audit([self.pack(contents, 1, 2, version=3, stats={"photos": 2})])


if __name__ == "__main__":
    unittest.main()
