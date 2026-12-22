import base64
import hashlib
import json
from uuid import uuid4

from fastapi.testclient import TestClient
from sqlalchemy import select, update

from yangyang.family.backups import Block, Event
from yangyang.main import create_app

from .support import bearer
from .test_invitations import register
from .test_parent_invitations import home, post, public, setup

URL = "/v1/backups"


def manifest(user, raw, scope="个人"):
    return {
        "archive": str(uuid4()),
        "owner": public(user),
        "scope": scope,
        "digest": hashlib.sha256(raw).hexdigest(),
        "total": 1,
        "part": 0,
        "action": "put",
        "data": base64.b64encode(raw).decode(),
    }


def test_persistence(client, engine):
    a = register(client, 1301)
    x = register(client, 1302)
    raw = b"a" * 100
    req = manifest(a, raw)

    def call(action, status=200, **changes):
        return post(client, a, URL, dict(req, action=action, **changes), status)

    post(client, a, URL, dict(req, total=321), 422)
    large = dict(manifest(a, b"z" * 262144), total=320)
    post(client, a, URL, large)
    post(client, a, URL, dict(large, part=319))
    post(client, a, URL, dict(large, action="cancel", data=""))
    assert post(client, a, URL, manifest(a, b"z" * 262145), 413)["code"] == "backup_capacity"
    call("put", data=base64.b64encode(b"b" * 100).decode())
    call("commit", 409)
    call("get", 409)
    call("cancel")
    call("put")
    assert call("commit")["ready"]
    assert call("commit")["ready"]
    assert call("cancel")["ready"]
    post(client, x, URL, dict(req, action="get"), 403)
    with TestClient(create_app(engine=engine)) as second:
        entries = second.get(URL, headers=bearer(a)).json()["entries"]
        assert entries[0]["archive"] == req["archive"]
        assert post(second, a, URL, dict(req, action="get"))["data"] == req["data"]
    with engine.connect() as conn:
        assert raw not in conn.scalar(select(Block.payload).where(Block.archive == req["archive"]))
        assert "get" in conn.scalars(select(Event.action).where(Event.archive == req["archive"]))

    with engine.begin() as conn:
        conn.execute(update(Block).where(Block.archive == req["archive"]).values(payload=b"bad"))
    call("get", 409)


def test_family(client, engine):
    a, b, _ = setup(client, engine, 1303, combined=False)
    family = home(client, a)
    scope = family["familyId"]

    def access(enabled):
        grant = client.get("/v1/life", headers=bearer(a)).json()["scopes"][0]
        post(client, a, "/v1/life/scope", dict(grant, enabled=enabled))

    access(True)
    limit = dict(manifest(a, b"z" * 262144, scope), total=8)
    post(client, a, URL, limit)
    post(client, a, URL, dict(limit, part=7))
    post(client, a, URL, dict(limit, action="cancel", data=""))
    assert post(client, a, URL, dict(limit, total=9), 413)["code"] == "backup_capacity"
    item = {"id": str(uuid4()), "body": "虚构故事", "version": 0}
    post(
        client,
        a,
        "/v1/life",
        {
            "author": public(a),
            "family": scope,
            "rosterVersion": family["rosterVersion"],
            "record": item["id"],
            "version": 0,
            "readers": [{"publicId": public(b)}],
            "content": item["body"],
        },
    )
    for valid in (False, True):
        raw = json.dumps(
            {
                "owner": public(a),
                "scope": scope,
                "items": [item if valid else dict(item, body="篡改")],
            },
            ensure_ascii=False,
        ).encode()
        req = manifest(a, raw, scope)
        post(client, a, URL, req)
        post(client, a, URL, dict(req, action="commit"), 200 if valid else 409)
    with engine.connect() as conn:
        assert item["body"].encode() not in conn.scalar(
            select(Block.payload).where(Block.archive == req["archive"])
        )
    post(client, a, URL, dict(req, action="get"))
    post(
        client,
        a,
        "/v1/life",
        {
            "author": public(a),
            "family": scope,
            "rosterVersion": family["rosterVersion"],
            "record": str(uuid4()),
            "version": 0,
            "readers": [{"publicId": public(b)}],
            "content": "另一篇",
        },
    )
    post(client, a, URL, dict(req, action="get"))
    post(client, a, "/v1/life/stop", {"author": public(a), "record": item["id"]})
    post(client, a, URL, dict(req, action="get"), 409)
    access(False)
    post(client, a, URL, dict(req, action="get"), 403)


def _new_reader(schema, user, code):
    from sqlalchemy import create_engine

    from verify_backup import verify
    from yangyang.config import Settings

    engine = create_engine(
        Settings.local().database, connect_args={"options": f"-csearch_path={schema}"}
    )
    with TestClient(create_app(engine=engine)) as target:
        (info,) = target.get(URL, headers=bearer(user)).json()["entries"]

        def fetch(url, body=None):
            if body is None:
                return target.get(url, headers=bearer(user)).json()
            return post(target, user, url, body)

        proof = verify(fetch, info["archive"], lambda: base64.urlsafe_b64encode(code))
        assert proof["digest"] == info["digest"]
        assert not info.get("verifiedAt")
    engine.dispose()


def test_separate_process(engine, client, tmp_path, monkeypatch):
    from multiprocessing import get_context
    from os import urandom

    from cryptography.hazmat.primitives.ciphers.aead import AESGCM
    from sqlalchemy import text

    from .support import credentials

    sender = register(client, 1308)
    login = credentials(1308)
    user = client.post("/v1/sessions", json={**login, "device": "android"}).json()
    pending = client.get("/v1/devices", headers=bearer(user)).json()["here"]
    post(
        client,
        sender,
        "/v1/devices",
        {"password": login["password"], "code": pending["code"], "recover": False},
    )
    code = urandom(32)
    nonce = urandom(12)
    png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
    data = {
        "owner": public(sender),
        "scope": "个人",
        "items": [
            {
                "id": "1",
                "body": "虚构测试",
                "photo": png,
                "photoHash": hashlib.sha256(png.encode()).hexdigest(),
            }
        ],
    }
    raw = nonce + AESGCM(code).encrypt(nonce, json.dumps(data).encode(), None)
    req = manifest(sender, raw)
    post(client, sender, URL, req)
    post(client, sender, URL, dict(req, action="commit", data=""))
    with engine.connect() as conn:
        schema = conn.scalar(text("select current_schema()"))
    assert schema.startswith("test_")
    reader = get_context("spawn").Process(target=_new_reader, args=(schema, user, code))
    reader.start()
    reader.join(30)
    if reader.is_alive():
        reader.terminate()
        reader.join()
    assert reader.exitcode == 0
    # Synthetic trust policy only. No deployment key, inventory or device claim.
    from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey

    from verify_backup import verify

    def fetch(url, body=None):
        if body is None:
            return client.get(url, headers=bearer(user)).json()
        return post(client, user, url, body)

    proof = verify(fetch, req["archive"], lambda: base64.urlsafe_b64encode(code))
    witness = Ed25519PrivateKey.generate()
    signature = witness.sign(json.dumps(proof, sort_keys=True).encode()).hex()
    placement = tmp_path / (req["archive"] + ".placement")
    receipt = tmp_path / (req["archive"] + ".receipt")
    source = client.get("/v1/devices", headers=bearer(sender)).json()["here"]["sessionId"]
    policy = {
        "source": "fixtureA",
        "target": "fixtureA",
        "sourceSession": source,
        "reader": proof["reader"],
        "publicKey": witness.public_key().public_bytes_raw().hex(),
    }
    monkeypatch.setenv("YY_ARCHIVE_WITNESSES", str(tmp_path))
    receipt.write_text(json.dumps({**proof, "signature": signature}))
    placement.write_text(json.dumps(policy))

    def verification_time():
        return client.get(URL, headers=bearer(sender)).json()["entries"][0]["verifiedAt"]

    assert verification_time() == 0
    placement.write_text(json.dumps({**policy, "target": "fixtureB"}))
    assert verification_time() == proof["at"]
    receipt.write_text(json.dumps({**proof, "signature": "00" * 64}))
    assert verification_time() == 0


def test_target_missing():
    import pytest

    from verify_backup import Missing, check_originals

    for kind, fields in (
        ("照片", {"photo": "YWJj", "photoHash": hashlib.sha256(b"YWJj").hexdigest()}),
        ("视频", {"clip": "YWJj", "video": hashlib.sha256(b"abc").hexdigest(), "videoBytes": 3}),
    ):
        doc = {"owner": "sample", "scope": "个人", "items": [{"id": "1", "body": "内容", **fields}]}
        with pytest.raises(Missing, match="第1篇 · " + kind):
            check_originals(json.dumps(doc), "sample", "个人")
