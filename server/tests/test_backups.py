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


def _new_reader(schema, user, code, expected):
    from sqlalchemy import create_engine

    from verify_backup import verify
    from yangyang.config import Settings

    engine = create_engine(
        Settings.local().database, connect_args={"options": f"-csearch_path={schema}"}
    )
    with TestClient(create_app(engine=engine)) as target:
        (info,) = target.get(URL, headers=bearer(user)).json()["entries"]

        from cryptography.hazmat.primitives.ciphers.aead import AESGCM

        from .support import sample_video

        recovered = bytearray()

        def fetch(url, body=None):
            if body is None:
                return target.get(url, headers=bearer(user)).json()
            result = post(target, user, url, body)
            block = base64.b64decode(result["data"])
            recovered.extend(AESGCM(code).decrypt(block[:12], block[12:], None))
            return result

        proof = verify(fetch, info["archive"], lambda: base64.urlsafe_b64encode(code), expected)
        assert proof["digest"] == info["digest"]
        assert base64.b64decode(json.loads(recovered)["items"][0]["clip"]) == sample_video()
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
    from .support import sample_video

    clip = sample_video()
    data["items"][0].update(
        clip=base64.b64encode(clip).decode(),
        video=hashlib.sha256(clip).hexdigest(),
        videoBytes=len(clip),
    )
    plain = json.dumps(data).encode()
    blocks = []
    for start in range(0, len(plain), 250000):
        nonce = urandom(12)
        blocks.append(nonce + AESGCM(code).encrypt(nonce, plain[start : start + 250000], None))
    req = manifest(sender, b"".join(blocks)) | {"total": len(blocks), "data": ""}
    for part, block in enumerate(blocks):
        post(client, sender, URL, dict(req, part=part, data=base64.b64encode(block).decode()))
    post(client, sender, URL, dict(req, action="commit", data=""))
    with engine.connect() as conn:
        schema = conn.scalar(text("select current_schema()"))
    assert schema.startswith("test_")
    from verify_backup import manifest_code

    expected = manifest_code(data, req["archive"])
    reader = get_context("spawn").Process(target=_new_reader, args=(schema, user, code, expected))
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

    proof = verify(fetch, req["archive"], lambda: base64.urlsafe_b64encode(code), expected)
    assert proof["manifestVersion"] == 1
    assert expected not in json.dumps(proof)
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
    for patch in (
        {"target": " FIXTUREA "},
        {"target": "fixturea"},
        {"target": "fixtureB", "sourceSession": proof["reader"]},
        {"target": 123},
    ):
        placement.write_text(json.dumps({**policy, **patch}))
        assert verification_time() == 0
    placement.write_text(json.dumps({**policy, "target": "fixtureB"}))
    assert verification_time() == proof["at"]
    # Historical evidence cannot keep an untrusted reader authorized.
    with engine.begin() as conn:
        conn.execute(
            text("update device_sessions set trusted=false where scope_id=:id"),
            {"id": proof["reader"]},
        )
    assert verification_time() == 0
    assert client.get(URL, headers=bearer(user)).status_code == 409
    assert client.post(URL, headers=bearer(user), json=req | {"action": "get"}).status_code == 403
    with engine.begin() as conn:
        conn.execute(
            text("update device_sessions set trusted=true where scope_id=:id"),
            {"id": proof["reader"]},
        )
    assert verification_time() == proof["at"]
    legacy = {k: v for k, v in proof.items() if k != "manifestVersion"}
    legacy["signature"] = witness.sign(json.dumps(legacy, sort_keys=True).encode()).hex()
    receipt.write_text(json.dumps(legacy))
    assert verification_time() == 0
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


def test_source_comparison_before_receipt():
    import pytest

    from verify_backup import Missing, manifest_code, verify

    archive = str(uuid4())
    png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
    one = {
        "id": "1",
        "body": "虚构故事",
        "photo": png,
        "photoHash": hashlib.sha256(png.encode()).hexdigest(),
    }
    two = {"id": "2", "body": "另一条"}
    source = {"owner": "a", "scope": "个人", "items": [one, two]}
    expected = manifest_code(source, archive)

    def read(doc, ref=expected, identity=archive):
        import os

        from cryptography.hazmat.primitives.ciphers.aead import AESGCM

        code = os.urandom(32)
        nonce = os.urandom(12)
        data = json.dumps(doc).encode()
        if doc["scope"] == "个人":
            data = nonce + AESGCM(code).encrypt(nonce, data, None)

        def fetch(path, body=None):
            if path == "/v1/devices":
                return {"here": {"trusted": True, "sessionId": "device"}}
            if path == "/v1/me":
                return {"yangyangId": doc["owner"]}
            if body is None:
                return {
                    "entries": [
                        manifest({"profile": {"yangyangId": doc["owner"]}}, data, doc["scope"])
                        | {"archive": identity}
                    ]
                }
            return {"data": base64.b64encode(data), "ready": True}

        return verify(fetch, identity, lambda: base64.urlsafe_b64encode(code), ref)

    assert read(source)["manifestVersion"] == 1
    for doc in [
        {**source, "items": [one]},
        {**source, "items": [{"id": "1", "body": one["body"]}, two]},
        {**source, "items": [one, dict(two, body="修改")]},
        {**source, "owner": "b"},
        {**source, "scope": "home"},
    ]:
        with pytest.raises(Missing, match="源清单"):
            read(doc)
    with pytest.raises(Missing):
        read(source, identity=str(uuid4()))
    with pytest.raises(Missing):
        read(source, ref="")


def test_restore_ticket(client, engine):
    from .support import credentials
    from .test_child_registration import pair

    owner, other, _ = pair(client, 9663)
    login = credentials(9663)
    target = client.post("/v1/sessions", json=login | {"device": "android"}).json()
    request = manifest(owner, b"x" * 100)
    post(client, owner, URL, request)
    post(client, owner, URL, dict(request, action="commit"))

    def check(user, action, code="", status=200, keys="a" * 64):
        return post(
            client,
            user,
            URL + "/restore",
            {"action": action, "archive": request["archive"], "keys": keys, "code": code},
            status,
        )

    check(target, "request", status=403)
    check(other, "request", status=403)
    here = client.get("/v1/devices", headers=bearer(target)).json()["here"]
    post(
        client,
        owner,
        "/v1/devices",
        {"password": login["password"], "code": here["code"], "recover": False},
    )
    assert check(owner, "local")["ready"]
    assert not check(target, "local")["ready"]
    ticket = check(target, "request")["code"]
    assert not check(target, "consume", ticket)["ready"]
    check(target, "approve", ticket, 403)
    check(owner, "approve", ticket, 409, "b" * 64)
    check(target, "cancel", ticket)
    check(owner, "approve", ticket, 409)
    ticket = check(target, "request")["code"]
    check(owner, "approve", ticket)
    assert check(target, "poll", ticket)["ready"]
    from concurrent.futures import ThreadPoolExecutor

    def consume(_):
        with TestClient(create_app(engine=engine)) as http:
            return http.post(
                URL + "/restore",
                headers=bearer(target),
                json={
                    "archive": request["archive"],
                    "keys": "a" * 64,
                    "action": "consume",
                    "code": ticket,
                },
            ).status_code

    with ThreadPoolExecutor(2) as pool:
        assert sorted(pool.map(consume, range(2))) == [200, 409]
    # The response can be lost. The original target can discover its grant on restart.
    check(target, "consume", ticket, 409)
    assert check(target, "local")["ready"]
    assert not check(owner, "local")["ready"]
    check(target, "request", status=409)
    # A second archive cannot use a revoked source or a different trusted target.
    third = client.post("/v1/sessions", json=login | {"device": "ios"}).json()
    endpoint = "/v1/devices"
    code = client.get(endpoint, headers=bearer(third)).json()["here"]["code"]
    post(client, owner, endpoint, {"password": login["password"], "code": code, "recover": False})
    request = manifest(owner, b"y" * 100)
    post(client, owner, URL, request)
    post(client, owner, URL, dict(request, action="commit"))
    check(third, "request", status=409)
    keys = "b" * 64
    code = check(target, "request", keys=keys)["code"]
    check(owner, "approve", code, keys=keys)
    check(third, "consume", code, 403, keys)
    check(owner, "cancel", code, keys=keys)
    check(target, "consume", code, 409, keys)
    code = check(target, "request", keys=keys)["code"]
    check(owner, "approve", code, keys=keys)
    source = client.get(endpoint, headers=bearer(owner)).json()["here"]
    post(
        client,
        target,
        endpoint + "/revoke",
        {"password": login["password"], "sessionId": source["sessionId"]},
    )
    check(target, "consume", code, 403, keys)


def test_daily_resume(client, engine):
    from concurrent.futures import ThreadPoolExecutor

    from sqlalchemy import delete

    from yangyang.family.backups import Archive

    a = register(client, 1391)
    b = register(client, 1392)
    part = b"x" * 80
    req = dict(manifest(a, part * 3), total=3, data=base64.b64encode(part).decode())
    uid = req["archive"]

    def call(action, i=0):
        return post(client, a, URL, dict(req, action=action, part=i))

    assert call("status")["data"] == "000"
    with ThreadPoolExecutor(2) as pool:
        list(pool.map(call, ["put", "put"]))
    call("put", 1)
    call("put", 2)
    post(client, b, URL, dict(req, action="status"), 403)
    with engine.begin() as conn:
        conn.execute(update(Archive).where(Archive.id == uid).values(created=1))
        conn.execute(delete(Block).where(Block.archive == uid, Block.part == 1))
    assert call("status")["data"] == "101"
    call("put", 1)
    with ThreadPoolExecutor(2) as pool:
        assert all(x["ready"] for x in pool.map(call, ["commit", "commit"]))
    assert call("status")["ready"]
    with engine.connect() as conn:
        events = list(conn.scalars(select(Event.action).where(Event.archive == uid)))
        assert events.count("put") == 4
        assert events.count("commit") == 1
        assert len(list(conn.scalars(select(Block).where(Block.archive == uid)))) == 3


def test_family_recovery(client, engine):
    from concurrent.futures import ThreadPoolExecutor

    import pytest
    from sqlalchemy import delete, event, text

    from yangyang.family.life import LifeCopy

    a, b, _ = setup(client, engine, 7710, combined=False)
    x, _, _ = setup(client, engine, 7714, combined=False)
    h = home(client, a)
    family = h["familyId"]
    other = home(client, x)
    assert h["name"] == other["name"] and family != other["familyId"]
    with engine.begin() as conn:
        conn.execute(
            text("""insert into memberships(family_id,person_id,manages_roster)
            select :family,p.person_id,false from people p join accounts a using(account_id)
            where a.public_id=:who"""),
            {"family": other["familyId"], "who": public(a)},
        )
    life = "/v1/life"
    endpoint = URL + "/family"

    def board():
        return client.get(life, headers=bearer(a)).json()

    def enable(value, home_id=family):
        grant = next(s for s in board()["scopes"] if s["family"] == home_id)
        post(client, a, life + "/scope", dict(grant, enabled=value))

    enable(True, other["familyId"])

    enable(True)
    items = [{"id": str(uuid4()), "version": 0, "body": f"虚构{i}"} for i in range(5)]

    def send(item, version):
        post(
            client,
            a,
            life,
            {
                "author": public(a),
                "family": family,
                "rosterVersion": h["rosterVersion"],
                "record": item["id"],
                "version": version,
                "readers": [{"publicId": public(b)}],
                "content": item["body"],
            },
        )

    for item in items:
        send(item, 0)
    raw = json.dumps({"owner": public(a), "scope": family, "items": items}).encode()
    req = manifest(a, raw, family)
    post(client, a, URL, req)
    post(client, a, URL, dict(req, action="commit"))
    enable(False)
    enable(True)
    assert not board()["items"]
    body = {"archive": req["archive"], "family": family, "digest": req["digest"], "confirm": ""}
    post(client, x, endpoint, body, 403)
    post(client, a, endpoint, dict(body, family=other["familyId"]), 403)
    old = post(client, a, endpoint, body)
    post(client, a, life + "/stop", {"author": public(a), "record": items[2]["id"]})
    with engine.begin() as conn:
        conn.execute(delete(LifeCopy).where(LifeCopy.record == items[3]["id"]))
    send(items[4], 1)
    post(client, a, endpoint, dict(body, confirm=old["ticket"]), 409)
    plan = post(client, a, endpoint, body)
    assert [line["available"] for line in plan["lines"]] == [True, True, False, False, False]
    assert "虚构" not in str(plan)
    confirm = dict(body, confirm=plan["ticket"])

    def fail_second(conn, cursor, statement, parameters, context, many):
        nonlocal writes
        if statement.startswith("INSERT INTO life_restore"):
            writes += 1
            if writes == 2:
                raise RuntimeError("forced rollback")

    writes = 0
    event.listen(engine, "before_cursor_execute", fail_second)
    try:
        with pytest.raises(RuntimeError, match="forced rollback"):
            post(client, a, endpoint, confirm)
    finally:
        event.remove(engine, "before_cursor_execute", fail_second)
    assert not board()["items"]
    with ThreadPoolExecutor(2) as pool:
        assert list(pool.map(lambda _: post(client, a, endpoint, confirm), range(2))) == [
            plan,
            plan,
        ]
    assert sorted(i["content"] for i in board()["items"]) == ["虚构0", "虚构1"]
    enable(False)
    post(client, a, endpoint, confirm, 403)
    enable(True)
    post(client, a, endpoint, confirm, 409)
    assert not board()["items"]
    with engine.begin() as conn:
        conn.execute(update(Block).where(Block.archive == req["archive"]).values(payload=b"broken"))
    assert post(client, a, endpoint, body, 409)["code"] == "invalid_blocks:1"
    assert not board()["items"]
