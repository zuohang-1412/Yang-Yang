import base64
import io
import json
from concurrent.futures import ThreadPoolExecutor
from hashlib import sha256
from uuid import uuid4

import av
import pytest
from PIL import Image
from sqlalchemy import text

from .support import bearer, credentials, sample_video
from .test_child_registration import pair

PHOTOS = "/v1/photos/"
RECORDS = "/v1/me/records"


def post(client, user, path, data, status=200):
    response = client.post(PHOTOS + path, json=data, headers=bearer(user))
    assert response.status_code == status, response.text[:150]
    if response.content:
        return response.json()


def scope(client, user):
    home = client.get("/v1/spaces", headers=bearer(user)).json()["items"][0]
    return {"family": home["familyId"], "member": home["member"]}


def write(client, user, record, payload, version=0, status=200):
    item = {"kind": "diary", "record": record, "version": version, "payload": payload}
    response = client.put(RECORDS, headers=bearer(user), json={"items": [item], "importing": False})
    assert response.status_code == status, response.text[:150]


def photo():
    buffer = io.BytesIO()
    Image.new("RGB", (32, 32), "green").save(buffer, "JPEG", comment=b"private-location")
    return buffer.getvalue()


def create(client, user, record, video=False):
    raw = sample_video() if video else photo()
    digest = sha256(raw).hexdigest()
    data = {
        "author": user["profile"]["yangyangId"],
        "title": "郊游",
        "body": "仅自己可见",
        "occurredAt": "2026-12-23T10:00:00",
    }
    if video:
        for part, offset in enumerate(range(0, len(raw), 131072)):
            block = {
                "record": record,
                "video": digest,
                "part": part,
                "data": base64.b64encode(raw[offset : offset + 131072]).decode(),
            }
            assert (
                client.put(RECORDS + "/video", headers=bearer(user), json=block).status_code == 204
            )
        data.update(video=digest, videoBytes=len(raw))
    else:
        data.update(photo=base64.b64encode(raw).decode())
    write(client, user, record, json.dumps(data))
    return data


def share(client, a, record, video=False):
    src = scope(client, a)
    (device,) = post(client, a, "media", src)["devices"]
    return src | {
        "asset": str(uuid4()),
        "record": record,
        "video": video,
        "recipient": device["member"],
        "target": device["target"],
        "access": "original",
        "digest": sha256(sample_video() if video else photo()).hexdigest(),
    }


@pytest.mark.parametrize("video", [False, True])
def test_trash_withdraws_owned_copy_and_attachment_atomically(client, engine, video):
    a, b, _ = pair(client, 9430 + 2 * video)
    src, dst = scope(client, a), scope(client, b)
    record = str(uuid4())
    data = create(client, a, record, video)
    send = share(client, a, record, video)
    path = "videos/read" if video else "read"
    receive = dst | {"asset": send["asset"], "version": 1, "kind": "original"}
    if video:
        receive["part"] = 0
    request = {
        "author": data["author"],
        "family": src["family"],
        "rosterVersion": 1,
        "record": record,
        "version": 0,
        "readers": [{"publicId": b["profile"]["yangyangId"]}],
        "content": "分享的文字",
    }
    assert client.post("/v1/life", json=request, headers=bearer(a)).status_code == 200
    first = post(client, a, "share-record", send)
    assert first == post(client, a, "share-record", send)
    post(client, a, "share-record", send | {"asset": str(uuid4())}, 409)
    assert post(client, a, "media", src)["items"][0]["record"] == record
    (item,) = post(client, b, "media", dst)["items"]
    assert not item["record"] and item["time"] == data["occurredAt"]
    assert data["body"] not in str(item)
    assert post(client, b, path, receive)["size"]
    key = {"asset": first["asset"], "kind": item["kind"], "version": 1}
    post(client, b, "sent-preview", dst | key, 403)
    post(client, b, "stop", dst | key, 403)
    assert post(client, a, "sent-preview", src | key)["size"]
    # Same digest in a different record, same record ID in another account.
    other = str(uuid4())
    create(client, a, other, video)
    create(client, b, record, video)
    second = post(client, a, "share-record", share(client, a, other, video))
    third = post(client, b, "share-record", share(client, b, record, video))
    trash = json.dumps(data | {"trashedAt": "2026-12-24T10:00:00"})
    write(client, a, record, trash, version=0, status=409)
    assert post(client, b, path, receive)["size"]
    write(client, a, record, trash, version=1)
    post(client, b, path, receive, 403)
    post(client, b, path, receive | {"kind": "preview"}, 403)
    post(client, a, "share-record", send | {"asset": str(uuid4())}, 409)
    assert client.post("/v1/life", json=request, headers=bearer(a)).status_code == 409
    assert {i["asset"] for i in post(client, b, "media", dst)["items"]} == {
        second["asset"],
        third["asset"],
    }
    with engine.connect() as conn:
        table = "video_grants" if video else "photo_grants"
        row = conn.execute(
            text(f"SELECT access,length(original),length(preview) FROM {table} WHERE asset=:asset"),
            {"asset": first["asset"]},
        ).one()
        assert tuple(row) == ("revoked", 0, 0)
        assert not conn.scalar(
            text("select count(*) from life_copies where sender=:me and record=:story"),
            {"me": src["member"], "story": record},
        )
    write(client, a, other, "", version=1)
    post(client, b, path, receive | {"asset": second["asset"]}, 403)
    assert post(client, a, path, receive | src | {"asset": third["asset"]})["size"]


def test_independent_legacy_uploads_survive_and_can_be_stopped_individually(client):
    a, b, _ = pair(client, 9440)
    src, dst = scope(client, a), scope(client, b)
    record = str(uuid4())
    create(client, a, record)
    send = share(client, a, record)
    for kind in ("photo", "video", "couple"):
        raw = sample_video() if kind == "video" else photo()
        upload = src | {
            "target": send["target"],
            "recipient": send["recipient"],
            "asset": str(uuid4()),
            "version": 0,
            "access": "original",
            "data": base64.b64encode(raw).decode(),
            "digest": sha256(raw).hexdigest(),
        }
        if kind == "video":
            response = client.post(
                PHOTOS + "videos/change",
                content=raw,
                headers=bearer(a) | {"x-grant": json.dumps(upload | {"data": ""})},
            )
            assert response.status_code == 200
        elif kind == "couple":
            relation = post(client, a, "couple/list", src)["relation"]
            post(client, a, "couple/change", upload | {"access": "preview", "relation": relation})
        else:
            post(client, a, "change", upload)
    write(client, a, record, "", version=1)
    items = post(client, a, "media", src)["items"]
    assert len(items) == 3
    for count, row in enumerate(items):
        assert row["record"] == row["time"] == ""
        key = src | {"asset": row["asset"], "kind": row["kind"], "version": row["version"]}
        assert post(client, a, "sent-preview", key)["size"]
        post(client, a, "stop", key, 204)
        assert len(post(client, b, "media", dst)["items"]) == 2 - count
        post(client, a, "sent-preview", key, 409)


def test_permissions_replay_and_race_with_permanent_delete(client):
    a, b, _ = pair(client, 9442)
    src, dst = scope(client, a), scope(client, b)
    record = str(uuid4())
    data = create(client, a, record)
    send = share(client, a, record)
    for change in (
        {"member": dst["member"]},
        {"target": str(uuid4())},
        {"recipient": src["member"]},
    ):
        post(client, a, "share-record", send | change, 403)
    post(client, b, "share-record", share(client, b, record), 409)
    post(client, a, "share-record", send | {"digest": "1" * 64}, 409)
    for title in ("长" * 61, "不同\n行", 9):
        write(client, a, record, json.dumps(data | {"title": title}), version=1, status=422)
    preview = send | {"access": "preview"}
    first = post(client, a, "share-record", preview)
    read = dst | {"asset": first["asset"], "kind": "preview", "version": 1}
    assert b"private-location" not in base64.b64decode(post(client, b, "read", read)["data"])
    post(client, b, "read", read | {"kind": "original"}, 403)
    post(client, a, "stop", src | {"asset": first["asset"], "kind": "photo", "version": 1}, 204)
    post(client, a, "share-record", preview, 409)
    second = share(client, a, record)
    post(client, a, "share-record", second)
    post(client, b, "read", read, 403)
    post(client, a, "stop", src | {"asset": second["asset"], "kind": "photo", "version": 1}, 204)
    with ThreadPoolExecutor(2) as pool:
        sending = pool.submit(
            client.post, PHOTOS + "share-record", json=share(client, a, record), headers=bearer(a)
        )
        deleting = pool.submit(write, client, a, record, "", 1)
        assert sending.result().status_code in (200, 409)
        deleting.result()
    assert not post(client, b, "media", dst)["items"]
    assert not post(client, b, "list", dst)["items"]
    assert not client.get("/v1/timeline", headers=bearer(b)).json()["items"]


def test_video_multiple_trusted_devices_only_see_their_grant_and_delete_closes_both(client):
    a, b, _ = pair(client, 9444)
    src, dst = scope(client, a), scope(client, b)
    record = str(uuid4())
    create(client, a, record, video=True)
    full = share(client, a, record, video=True)
    post(client, a, "share-record", full)
    other = client.post("/v1/sessions", json=credentials(9445) | {"device": "android"}).json()
    post(client, other, "media", dst, 403)
    code = client.get("/v1/devices", headers=bearer(other)).json()["here"]["code"]
    result = client.post(
        "/v1/devices",
        headers=bearer(b),
        json={"code": code, "password": credentials(9445)["password"], "recover": False},
    )
    assert result.status_code == 200
    empty = post(client, other, "media", dst)
    assert not empty["items"]
    cover = full | {"asset": str(uuid4()), "target": empty["here"], "access": "preview"}
    post(client, a, "share-record", cover)
    assert len(post(client, a, "media", src)["items"]) == 2
    assert post(client, b, "media", dst)["items"][0]["asset"] == full["asset"]
    assert post(client, other, "media", dst)["items"][0]["asset"] == cover["asset"]
    read = dst | {"asset": cover["asset"], "part": 0, "kind": "preview", "version": 1}
    assert post(client, other, "videos/read", read)["size"]
    post(client, other, "videos/read", read | {"kind": "original"}, 403)
    post(client, other, "videos/read", read | {"kind": "playback"}, 403)
    post(client, other, "videos/read", read | {"asset": full["asset"]}, 403)
    write(client, a, record, "", version=1)
    for user in (b, other):
        assert not post(client, user, "media", dst)["items"]
    post(client, other, "videos/read", read, 403)
    post(client, b, "videos/read", read | {"asset": full["asset"], "kind": "original"}, 403)


def test_video_playback_never_grants_original_and_reshare_requires_new_access(client):
    a, b, _ = pair(client, 9460)
    src, dst = scope(client, a), scope(client, b)
    record = str(uuid4())
    create(client, a, record, video=True)
    send = share(client, a, record, video=True) | {"access": "playback"}
    item = post(client, a, "share-record", send)
    assert item == post(client, a, "share-record", send)
    assert item["access"] == "playback"
    assert post(client, b, "media", dst)["items"][0]["access"] == "playback"
    assert client.get("/v1/timeline", headers=bearer(b)).json()["items"][0]["download"] is False
    read = dst | {"asset": send["asset"], "version": 1, "part": 0, "kind": "playback"}
    post(client, a, "videos/read", read | src, 403)
    post(client, b, "videos/read", read | {"kind": "original"}, 403)
    assert post(client, b, "videos/read", read | {"kind": "preview"})["size"]
    raw = base64.b64decode(post(client, b, "videos/read", read)["data"])
    assert sha256(raw).hexdigest() == item["digest"] != send["digest"]
    with av.open(io.BytesIO(raw)) as video:
        assert len(list(video.decode(video=0))) == 10
        assert "creation_time" not in video.metadata
    full = send | {"asset": str(uuid4()), "access": "original"}
    post(client, a, "share-record", full, 409)
    post(client, a, "stop", src | {"asset": send["asset"], "version": 1, "kind": "video"}, 204)
    post(client, b, "videos/read", read, 403)
    assert not post(client, b, "media", dst)["items"]
    post(client, a, "share-record", full)
    assert client.get("/v1/timeline", headers=bearer(b)).json()["items"][0]["download"] is True
    post(client, b, "videos/read", read, 403)
    assert post(client, b, "videos/read", read | {"asset": full["asset"], "kind": "original"})[
        "size"
    ]
    photo_record = str(uuid4())
    create(client, a, photo_record)
    post(client, a, "share-record", share(client, a, photo_record) | {"access": "playback"}, 422)
