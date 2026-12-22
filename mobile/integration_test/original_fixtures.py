"""Generate two fictional 1024 x 768 PNGs in a fresh temporary directory."""
import hashlib
from pathlib import Path
import struct
import tempfile
import zlib


def chunk(kind, data):
    return (struct.pack(">I", len(data)) + kind + data
            + struct.pack(">I", zlib.crc32(kind + data)))


if __name__ == "__main__":
    root = Path(tempfile.mkdtemp())
    for index, color in enumerate([b"\xff\x44\x00", b"\x00\x55\xff"]):
        row = b"\0" + (b"\xff" * 3 + color) * 512
        png = (b"\x89PNG\r\n\x1a\n"
               + chunk(b"IHDR", struct.pack(">IIBBBBB", 1024, 768, 8, 2, 0, 0, 0))
               + chunk(b"IDAT", zlib.compress(row * 768, 9))
               + chunk(b"IEND", b""))
        path = root / f"story-{index}.png"
        path.write_bytes(png)
        print(path, hashlib.sha256(png).hexdigest())
