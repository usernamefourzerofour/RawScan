"""Audit one RawScan export in place. Exit 0: valid, 2: partial, 1: invalid."""
import json
import math
import re
import sys
import zipfile
import zlib


def require(condition, message):
    if not condition:
        raise ValueError(message)


def member(name):
    require(isinstance(name, str) and "\\" not in name
            and not {"", ".", ".."}.intersection(name.split("/")), "Invalid archive path")
    return name


def matrix(row, name, size):
    values = row.get(name)
    require(isinstance(values, list) and len(values) == size
            and all(type(x) in (float, int) and math.isfinite(x) for x in values),
            f"Missing or invalid {name}")


def read_part(path):
    sizes, texts, roots = {}, {}, set()
    with zipfile.ZipFile(path) as archive:
        for info in archive.infolist():
            if info.is_dir() or info.filename.startswith("__MACOSX/"):
                continue
            root, _, name = member(info.filename).partition("/")
            if not name or name.startswith("."):
                continue
            roots.add(root)
            require(name not in sizes, f"Duplicate file {name}")
            sizes[name] = (info.file_size, info.CRC)
            if name.endswith(".bin"):
                # Reading through EOF also checks the ZIP CRC of the sensor buffer.
                require(0 < info.file_size <= 64 << 20, f"Invalid buffer size: {name}")
                archive.read(info)
            elif name.startswith("export/") or name in (
                    "scan.json", "PARTS.txt", "calibration.json", "base.jsonl", "photos.jsonl", "frames.jsonl"):
                limit = 64 << 20 if name.endswith(".jsonl") or name.startswith("export/") else 4 << 20
                require(info.file_size <= limit, f"Metadata too large: {name}")
                texts[name] = archive.read(info).decode("utf-8")
            elif name.endswith(".jpg"):
                require(4 <= info.file_size <= 64 << 20, f"Invalid JPEG size: {name}")
                data = archive.read(info)
                require(data.startswith(b"\xff\xd8") and data.endswith(b"\xff\xd9"),
                        f"Invalid JPEG markers: {name}")
            else:
                # Stream the mesh, room model and all remaining entries through the ZIP CRC.
                with archive.open(info) as entry:
                    while entry.read(1 << 20):
                        pass
    require(len(roots) == 1, "Expected one scan folder per ZIP")
    meta = json.loads(texts.get("scan.json", "{}"))
    manifests = [name for name in texts if name.startswith("export/")]
    export = {}
    if manifests:
        require(len(manifests) == 1, "Expected one manifest per archive")
        manifest = manifests[0]
        export = json.loads(texts[manifest])
        number, count = export["partNumber"], export["partCount"]
        require(manifest == f"export/part-{number:04d}.json", "Misnumbered manifest")
        require(export["scanID"] == meta.get("id"), "Manifest belongs to another scan")
        listed = {member(f["path"]): f["bytes"] for f in export["files"]}
        actual = {name: size for name, (size, _) in sizes.items() if name != manifest}
        require(len(listed) == len(export["files"]) and listed == actual, "Manifest inventory mismatch")
        kind = export["kind"]
        require(export["id"] and kind in ("base", "light", "complete"), "Invalid export")
        expected_base = meta.get("mode") == "lidarMesh" and number == 1 and (kind == "base" or count > 1)
        require(type(export["isBase"]) is bool and export["isBase"] == expected_base
                and expected_base == ("base.jsonl" in sizes), "Missing or unexpected base.jsonl")
        require(kind != "base" or (count == 1 and expected_base), "Invalid standalone base")
        require(count == 1 or "PARTS.txt" in sizes, "Missing PARTS.txt")
    else:
        require(meta.get("formatVersion", 1) < 5, "Missing export manifest")
        note = texts.get("PARTS.txt")
        if note is not None:
            match = re.search(r"part (\d+) of (\d+)", note)
            require(match, "Unknown PARTS.txt layout")
            number, count = map(int, match.groups())
        else:
            number = count = 1
        kind = "light" if "LIGHT_EXPORT.txt" in sizes else "complete"
        if count == 1 and "base.jsonl" in sizes:
            kind = "base"
    require(type(number) is int and type(count) is int and 1 <= number <= count <= 100000,
            "Invalid part numbers")
    if export or number == 1 or meta:
        require(meta.get("id") and meta.get("mode") and sizes.get("README.txt", (0,))[0],
                "Missing scan metadata or README")
    return (roots.pop(), export.get("id"), count, kind), number, meta, sizes, texts


def validate_stream(name, text, files, mode, originals_required, sources):
    images = set()
    found = 0
    for line in text.splitlines():
        if not line.strip():
            continue
        row = json.loads(line)
        image = member(row.get("color" if mode == "trueDepth" else "image"))
        require(image.endswith(".jpg") and image not in images, f"Invalid or duplicate image: {image}")
        images.add(image)
        if name == "base.jsonl":
            require(image.startswith("base/") and row.get("sourceImage") in sources,
                    f"Missing source pose for {image}")
        if mode == "lidarMesh":
            matrix(row, "intrinsics", 9)
            matrix(row, "cameraTransform", 16)
        if image not in files:
            require(not originals_required and name != "base.jsonl", f"Missing {image}")
            continue
        found += 1
        if mode == "trueDepth" or row.get("confidence"):
            require(row.get("depth"), f"Missing depth for {image}")
        if row.get("depth"):
            w, h = row.get("depthWidth"), row.get("depthHeight")
            require(type(w) is int and type(h) is int and w > 0 and h > 0, f"Invalid depth size: {image}")
            for key, width in [("depth", 4), ("confidence", 1)]:
                if row.get(key):
                    binary = member(row[key])
                    require(files.get(binary, (0,))[0] == w * h * width, f"Missing or wrong length: {binary}")
    return images, found


def audit(paths):
    group = None
    parts, files, texts, meta = set(), {}, {}, {}
    for path in paths:
        identity, number, scan, entries, docs = read_part(path)
        require(not group or identity == group, "Mixed scans or exports")
        group = identity
        require(number not in parts, f"Duplicate part {number}")
        parts.add(number)
        if scan:
            require(not meta or (scan["id"], scan["mode"]) == (meta["id"], meta["mode"]),
                    "Mixed scans")
            meta = scan
        # Legacy ZIPs may have different notes and metadata in each part.
        exemptions = {"PARTS.txt"} if identity[1] else {"scan.json", "README.txt", "PARTS.txt"}
        for key in (entries.keys() & files.keys()) - exemptions:
            require(entries[key] == files[key], f"Conflicting copies of {key}")
        files.update(entries)
        texts.update(docs)
    require(group, "Usage: python3 tools/check_export.py one.zip [more.zip ...]")
    _, export_id, count, kind = group
    missing = sorted(set(range(1, count + 1)) - parts)
    mode = meta.get("mode")
    report = dict(status="partial" if missing else "ok", mode=mode, kind=kind, scanID=meta.get("id"),
                  exportID=export_id, missingParts=missing, streams={})
    if 1 in parts:
        required = {"lidarMesh": ["mesh.obj"], "roomPlan": ["room.json", "room.usdz"],
                    "trueDepth": ["frames.jsonl"]}[mode]
        if mode == "lidarMesh" and (kind == "base" or (count > 1 and meta.get("formatVersion", 1) >= 4)):
            required.append("base.jsonl")
        for item in meta.get("files", []):
            path = item["path"]
            if "/" not in path and path.endswith((".json", ".jsonl", ".obj", ".usdz")):
                required.append(path)
        for path in required:
            require(files.get(path, (0,))[0], f"Missing or empty {path}")
    if mode == "trueDepth":
        report["hasCalibration"] = "calibration.json" in texts
        if any(f["path"] == "calibration.json" for f in meta.get("files", [])):
            require(report["hasCalibration"], "Missing declared calibration.json")
    if mode == "lidarMesh":
        report["hasMesh"] = "mesh.obj" in files
        if report["hasMesh"]:
            require(meta.get("stats", {}).get("faces") != 0, "Scan reports an empty mesh")
        report["hasBase"] = "base.jsonl" in files
    if "calibration.json" in texts:
        matrix(json.loads(texts["calibration.json"]), "intrinsicMatrix", 9)
    streams = {"photos.jsonl": "photos", "frames.jsonl": "frames" if mode == "trueDepth" else "keyframes",
               "base.jsonl": None}
    listed = set()
    for name, counter in streams.items():
        expected = meta.get("stats", {}).get(counter)
        if name not in texts:
            require(not expected, f"Missing {name}")
            continue
        need = not missing and kind != "base" and not (kind == "light" and name == "frames.jsonl")
        images, present = validate_stream(name, texts[name], files, mode, need, listed)
        require(expected is None or expected == len(images), f"Incorrect count for {name}")
        require(images or name != "base.jsonl", "Empty base.jsonl")
        listed.update(images)
        report["streams"][name] = dict(listed=len(images), present=present,
                                       posed=present if mode == "lidarMesh" else 0)
    unlisted = sum(p.endswith(".jpg") and p not in listed for p in files)
    require(not unlisted or not meta, "JPEGs without matching metadata")
    report["unlistedJPEGs"] = unlisted
    return report


if __name__ == "__main__":
    try:
        result = audit(sys.argv[1:])
    except (EOFError, OSError, ValueError, KeyError, TypeError, AttributeError, RuntimeError,
            OverflowError, zipfile.BadZipFile, zlib.error) as error:
        print(json.dumps({"status": "invalid", "error": str(error)}))
        sys.exit(1)
    print(json.dumps(result, indent=2))
    sys.exit(2 if result["missingParts"] else 0)
