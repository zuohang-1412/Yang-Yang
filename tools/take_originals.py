"""Extract a Yangyang originals ZIP to a new private folder after verification."""

import argparse
import hashlib
import json
import re
import tempfile
from datetime import datetime
from pathlib import Path
from zipfile import ZipFile


def take(source: Path, parent: Path) -> Path:
    with ZipFile(source) as package, tempfile.TemporaryDirectory(dir=parent) as tmp:
        folder = Path(tmp) / "originals"
        folder.mkdir(mode=0o700)
        names = package.namelist()
        if (
            len(names) != len(set(names))
            or sum(i.file_size for i in package.infolist()) > 56 * 1024**2
        ):
            raise ValueError("重复名称或包过大")
        raw = package.read("manifest.json")
        rows = json.loads(raw)["files"]
        if not rows or len(rows) + 1 != len(names):
            raise ValueError("清单与文件不符")
        groups = {}
        for i, row in enumerate(rows, 1):
            name = row["file"]
            kind = row["kind"]
            suffix = {"photo": "jpg|png", "video": "mov|mp4"}[kind]
            if not re.fullmatch(rf"media-{i:04d}\.({suffix})", name):
                raise ValueError("文件名不符")
            data = package.read(name)
            if (
                not data
                or len(data) != row["bytes"]
                or hashlib.sha256(data).hexdigest() != row["sha256"]
            ):
                raise ValueError("原件校验失败")
            captured = row["capturedAt"]
            if captured:
                # Python 3.9 on macOS requires an explicit UTC offset.
                iso = captured[:-1] + "+00:00" if captured.endswith("Z") else captured
                if datetime.fromisoformat(iso).tzinfo is None:
                    raise ValueError("拍摄时间缺少时区")
            if (
                not isinstance(row["caption"], str)
                or type(row["livePair"]) is not int
                or row["livePair"] < 0
            ):
                raise ValueError("配文或实况组无效")
            if row["livePair"]:
                groups.setdefault(row["livePair"], []).append(kind)
            (folder / name).write_bytes(data)
        if any(sorted(pair) != ["photo", "video"] for pair in groups.values()):
            raise ValueError("实况缺件")
        (folder / "manifest.json").write_bytes(raw)
        # Unique destination on the same filesystem, including on retry.
        result = Path(tempfile.mkdtemp(prefix="originals-", dir=parent))
        try:
            folder.replace(result)
        except BaseException:
            result.rmdir()
            raise
        return result


if __name__ == "__main__":
    parser = argparse.ArgumentParser(
        description="核对原件，解包到新目录，时间与配文见 manifest.json"
    )
    parser.add_argument("zip", type=Path)
    parser.add_argument("parent", type=Path)
    args = parser.parse_args()
    print(take(args.zip, args.parent))
