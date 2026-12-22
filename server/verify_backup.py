"""Run on a separately approved recovery client, against an isolated loopback API."""

import base64
import getpass
import hashlib
import io
import json
import os
import time
from http.client import HTTPConnection
from uuid import UUID

import av
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from PIL import Image


class Missing(ValueError):
    pass


def check_originals(data, owner, scope):
    doc = json.loads(data)
    if doc["scope"] != scope or doc["owner"] != owner or not doc["items"]:
        raise ValueError("scope")
    seen = set()
    for index, item in enumerate(doc["items"], 1):
        if not isinstance(item["body"], str) or not item["id"] or item["id"] in seen:
            raise ValueError("record")
        seen.add(item["id"])
        try:
            if "photo" in item or "photoHash" in item or item.get("kind") == "影像":
                photo = item["photo"]
                if hashlib.sha256(photo.encode()).hexdigest() != item["photoHash"]:
                    raise ValueError("photo")
                with Image.open(io.BytesIO(base64.b64decode(photo, validate=True))) as image:
                    if image.width * image.height > 16777216 or image.format not in ("PNG", "JPEG"):
                        raise ValueError("photo")
                    image.load()
        except (
            ValueError,
            KeyError,
            TypeError,
            AttributeError,
            OSError,
            av.error.FFmpegError,
            Image.DecompressionBombError,
        ):
            raise Missing(f"缺件 · 第{index}篇 · 照片缺失、损坏或格式不支持") from None
        try:
            if any(k in item for k in ("video", "videoBytes", "clip")):
                clip = base64.b64decode(item["clip"], validate=True)
                if (
                    len(clip) != item["videoBytes"]
                    or hashlib.sha256(clip).hexdigest() != item["video"]
                ):
                    raise ValueError("video")
                with av.open(io.BytesIO(clip), format="mov") as movie:
                    if not sum(1 for _ in movie.decode(video=0)):
                        raise ValueError("video")
        except (
            ValueError,
            KeyError,
            TypeError,
            AttributeError,
            OSError,
            av.error.FFmpegError,
            Image.DecompressionBombError,
        ):
            raise Missing(f"缺件 · 第{index}篇 · 视频缺失、损坏或格式不支持") from None


def verify(fetch, archive, code):
    device = fetch("/v1/devices")["here"]
    if not device["trusted"]:
        raise ValueError("untrusted")
    owner = fetch("/v1/me")["yangyangId"]
    (info,) = [r for r in fetch("/v1/backups")["entries"] if r["archive"] == archive]
    fields = {k: info[k] for k in ("archive", "scope", "total", "digest")}
    private = info["scope"] == "个人"
    cipher = AESGCM(base64.urlsafe_b64decode(code())) if private else None
    raw = bytearray()
    digest = hashlib.sha256()
    for i in range(info["total"]):
        result = fetch(
            "/v1/backups", {**fields, "owner": owner, "action": "get", "part": i, "data": ""}
        )
        if not result["ready"]:
            raise ValueError("pending")
        block = base64.b64decode(result["data"], validate=True)
        digest.update(block)
        raw.extend(cipher.decrypt(block[:12], block[12:], None) if cipher else block)
    if digest.hexdigest() != info["digest"]:
        raise ValueError("digest")
    check_originals(raw, owner, info["scope"])
    return {
        "archive": archive,
        "digest": info["digest"],
        "reader": device["sessionId"],
        "at": int(time.time()),
    }


def main():
    token = getpass.getpass("独立可信测试会话（不回显）")

    def fetch(path, body=None):
        conn = HTTPConnection("127.0.0.1", 18742, timeout=15)
        try:
            conn.request(
                "GET" if body is None else "POST",
                path,
                None if body is None else json.dumps(body),
                {"Authorization": "Bearer " + token, "Content-Type": "application/json"},
            )
            result = conn.getresponse()
            if result.status != 200:
                raise ValueError("request")
            return json.load(result)
        finally:
            conn.close()

    receipt = verify(
        fetch, str(UUID(input("副本编号 "))), lambda: getpass.getpass("个人恢复密钥（不回显）")
    )
    if os.getenv("YY_WITNESS_KEY_FILE"):
        with open(os.environ["YY_WITNESS_KEY_FILE"], "rb") as key:
            signer = Ed25519PrivateKey.from_private_bytes(key.read())
        receipt["signature"] = signer.sign(json.dumps(receipt, sort_keys=True).encode()).hex()
    print(json.dumps(receipt))


if __name__ == "__main__":
    try:
        main()
    except Missing as exc:
        raise SystemExit(str(exc)) from None
    except Exception:  # noqa: BLE001 - redact all input and credentials
        raise SystemExit("校验未通过。请检查会话、原件、授权和密钥。") from None
