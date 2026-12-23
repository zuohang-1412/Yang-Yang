"""Check a simulator's YY_INSPECT fixtures outside the app. Never use personal data."""

import base64
import hashlib
import json
import sys
from pathlib import Path
from zipfile import ZipFile

root = Path(sys.argv[1])
for kind in ("diary", "originals", "pdf", "data"):
    with ZipFile(root / f"inspect-{kind}.zip") as z:
        assert z.testzip() is None
        manifest = json.loads(z.read("manifest.json"))
        assert manifest["format"] == kind
        digest = manifest["sha256"]
        assert sorted(z.namelist()) == sorted([*digest, "manifest.json"])
        for name, expected in digest.items():
            assert hashlib.sha256(z.read(name)).hexdigest() == expected
        records = json.loads(z.read("records.json"))
        assert len(records) == dict(diary=3, originals=4, pdf=7, data=9)[kind]
        assert all(r["author"] and "originalDate" in r for r in records)
        assert all(not r["file"] if r["missing"] else True for r in records)
        if kind != "originals":
            diary = next(r for r in records if r["body"] == "虚构新年")
            assert diary["originalDate"] == "2025-01-01"
            if kind == "diary":
                text = z.read(diary["file"]).decode()
                assert all(v in text for v in [diary["author"], diary["originalDate"], diary["body"]])
        if kind != "diary":
            photos = [r for r in records if r["kind"] == "photo"]
            assert len(photos) == 2 and sum(r["missing"] for r in photos) == 1
            photo = next(r for r in photos if not r["missing"])
            assert z.read(photo["file"]).startswith(b"\x89PNG")
            assert photo["cover"] == (kind == "pdf")
        if kind in ("originals", "data"):
            sample = Path("mobile/integration_test/backup_sample.dart").read_text().split("base64Decode(")[1].split("'")[1]
            raw = base64.b64decode(sample) + bytes([0, 4, 0, 0]) + b"free" + bytes(262136)
            videos = [r for r in records if r["kind"] == "video"]
            assert len(videos) == 2 and sum(r["missing"] for r in videos) == 1
            movie = next(r for r in videos if not r["missing"])
            assert movie["originalDate"] == "2022-06-09" and z.read(movie["file"]) == raw
        if kind in ("pdf", "data"):
            gift = next(r for r in records if r["body"].startswith("虚构家书"))
            assert gift["author"] == "虚构长辈" and gift["originalDate"] is None
            assert gift["accepted"] == "2026-01-01" and "第63行" in gift["body"]
        if kind == "pdf":
            (root / "memoir.pdf").write_bytes(z.read("memoir.pdf"))
        print(kind, len(records), "OK")
