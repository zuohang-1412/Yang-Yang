"""Check only the synthetic YY_INSPECT batch, including interrupted imports."""

import base64
import json
import re
import sys
from pathlib import Path
from tempfile import TemporaryDirectory
from zipfile import ZipFile

from take_originals import take


def verify(source):
    root = Path(__file__).resolve().parents[1] / "mobile/integration_test"
    dart = (root / "original_batch_test.dart").read_text()
    photo = base64.b64decode(re.findall("'(iVB[^']+)'", dart)[1])
    sample = (root / "backup_sample.dart").read_text()
    video = base64.b64decode(re.search("'(AAAA[^']+)'", sample)[1])
    video += b"\x00\x04\x00\x00free" + bytes(262136)
    with TemporaryDirectory(dir=source.parent) as temp:
        dest = Path(temp)
        first = take(source, dest)
        assert first != take(source, dest)
        manifest = json.loads((first / "manifest.json").read_bytes())
        assert len(manifest["files"]) == 2
        assert manifest["exportedAt"].endswith("Z")
        for row in manifest["files"]:
            data = (first / row["file"]).read_bytes()
            assert data == {"photo": photo, "video": video}[row["kind"]]
            assert row["bytes"] == len(data) and row["caption"] == "散步"
            assert row["capturedAt"] == "2023-12-31T23:59:00+08:00"
            assert (
                row["diaryDay"]
                == {"photo": "2025-01-01", "video": "2022-06-09"}[row["kind"]]
            )
            assert row["livePair"] == 1
            print(row["kind"], len(data), row["capturedAt"], row["caption"])
        bad = dest / "bad.zip"
        with ZipFile(bad, "w") as z:
            for item in first.iterdir():
                z.writestr(
                    item.name,
                    b"x" if item.name.startswith("media-0002") else item.read_bytes(),
                )
        before = set(dest.iterdir())
        try:
            take(bad, dest)
        except ValueError:
            assert set(dest.iterdir()) == before
        else:
            raise AssertionError("accepted damaged second file")
        assert take(source, dest).is_dir()


if __name__ == "__main__":
    verify(Path(sys.argv[1]))
