"""Run on a separately approved recovery client, against an isolated loopback API."""

import base64
import getpass
import hashlib
import hmac
import io
import json
import os
import struct
import time
import warnings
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

    return doc


def _digest(value):
    return hashlib.sha256(
        json.dumps(value, separators=(",", ":"), ensure_ascii=False).encode()
    ).hexdigest()


def _value(value):
    if isinstance(value, float):
        return ["double", struct.pack(">d", value).hex()]
    if isinstance(value, dict):
        return ["object", sorted([_digest(k), _value(v)] for k, v in value.items())]
    if isinstance(value, list):
        return ["array", [_value(v) for v in value]]
    if isinstance(value, str):
        return ["text", hashlib.sha256(value.encode()).hexdigest()]
    return value


def manifest_code(doc, archive):
    records = []
    for entry in doc["items"]:
        fields = {
            k: v
            for k, v in entry.items()
            if k not in ("photo", "photoHash", "clip", "video", "videoBytes")
        }
        for key in ("photo", "clip"):
            if key in entry:
                raw = base64.b64decode(entry[key], validate=True)
                fields[key] = [len(raw), hashlib.sha256(raw).hexdigest()]
        records.append(_digest(_value(fields)))
    root = _digest(["YY1", archive, doc["owner"], doc["scope"], sorted(records)])
    return "YY1-" + base64.urlsafe_b64encode(bytes.fromhex(root)).decode().rstrip("=")


def verify(fetch, archive, code, expected):
    if not expected or not expected.isascii():
        raise Missing("缺少有效的源清单核对码，未签发回执。")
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
    doc = check_originals(raw, owner, info["scope"])
    if not hmac.compare_digest(manifest_code(doc, archive), expected):
        raise Missing("源清单不一致，请检查副本编号、账号、范围、记录和原件。未签发回执。")
    return {
        "manifestVersion": 1,
        "archive": archive,
        "digest": info["digest"],
        "reader": device["sessionId"],
        "at": int(time.time()),
    }


def main():
    warnings.simplefilter("error", getpass.GetPassWarning)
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
        fetch,
        str(UUID(getpass.getpass("副本编号（不回显）"))),
        lambda: getpass.getpass("个人恢复密钥（不回显）"),
        getpass.getpass("源清单核对码（不回显）").strip(),
    )
    if os.getenv("YY_WITNESS_KEY_FILE"):
        with open(os.environ["YY_WITNESS_KEY_FILE"], "rb") as key:
            signer = Ed25519PrivateKey.from_private_bytes(key.read())
        receipt["signature"] = signer.sign(json.dumps(receipt, sort_keys=True).encode()).hex()
        with open(
            os.environ["YY_WITNESS_RECEIPT_FILE"],
            "x",
            opener=lambda name, flags: os.open(name, flags, 0o600),
        ) as out:
            json.dump(receipt, out)
        print("源清单和原件核对通过，已保存签名回执。")
    else:
        print("源清单和原件核对通过，未签发异机回执。")


if __name__ == "__main__":
    try:
        main()
    except Missing as exc:
        raise SystemExit(str(exc)) from None
    except Exception:  # noqa: BLE001 - redact all input and credentials
        raise SystemExit("校验未通过。请检查会话、原件、授权和密钥。") from None
