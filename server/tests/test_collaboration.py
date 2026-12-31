import base64
import json
from io import BytesIO
from uuid import uuid4

import pytest
from PIL import Image

from .conftest import isolated_database
from .support import bearer
from .test_child_registration import pair
from .test_parent_invitations import post


@pytest.fixture(scope="module")
def engine():
    with isolated_database() as db:
        yield db


def test_collaboration(client, engine, accepted):
    owner, partner, home = pair(client, 8861)
    family = home["familyId"]
    photo = BytesIO()
    Image.new("RGB", (80, 40), "red").save(photo, "PNG")
    row = {
        "author": owner["profile"]["yangyangId"],
        "kind": "时光日记",
        "subject": "自己",
        "body": "不分享正文",
        "photo": base64.b64encode(photo.getvalue()).decode(),
        "time": "2026-02-01",
    }
    key = str(uuid4())

    def write(version):
        result = client.put(
            "/v1/me/records",
            headers=bearer(owner),
            json={
                "importing": False,
                "items": [
                    {"kind": "diary", "record": key, "version": version, "payload": json.dumps(row)}
                ],
            },
        )
        assert result.status_code == 200

    write(0)

    def call(user, action="", status=200, album="宝宝", **fields):
        return post(
            client,
            user,
            "/v1/collaboration",
            dict(family=family, album=album, action=action, **fields),
            status,
        )

    ref = call(partner)["people"][0]["ref"]
    source = call(owner)["sources"][0]["ref"]
    for album in ("宝宝", "旅行"):
        room = call(partner, "grant", album=album, reader=ref, rights=15)["rooms"][0]
        keyargs = {"room": room["room"], "revision": room["revision"]}
        result = call(owner, "upload", album=album, source=source, **keyargs)
        assert len(result["rooms"][0]["entries"]) == 1

    def current():
        room = call(owner)["rooms"][0]
        return {
            "room": room["room"],
            "revision": room["revision"],
            "entry": room["entries"][0]["entry"],
        }

    old = current()
    assert call(owner, "download", **old)["image"]
    accepted["originals"] = False
    for action in ("download", "view", "upload", "like"):
        call(owner, action, 403, **old)
    call(partner, "grant", 403, reader=ref, rights=15, **old)
    accepted["originals"] = True
    call(owner, "remove", 403, **old)
    from sqlalchemy import text

    def original():
        with engine.connect() as c:
            payload = c.scalar(
                text("select payload from private_records where record=:k"), {"k": first}
            )
            return base64.b64decode(json.loads(payload)["photo"])

    first = key
    raw = photo.getvalue()
    travel = call(owner, album="旅行")["rooms"]
    for mask in range(16):
        key = str(uuid4())
        photo = BytesIO()
        Image.new("RGB", (80, 40), (mask, 0, 10)).save(photo, "PNG")
        row["photo"] = base64.b64encode(photo.getvalue()).decode()
        previous = {s["ref"] for s in call(owner)["sources"]}
        write(0)
        [fresh] = {s["ref"] for s in call(owner)["sources"]} - previous
        call(partner, "grant", reader=ref, rights=mask, **current())
        for bit, action in enumerate(("upload", "download", "like", "comment")):
            before = call(owner)["rooms"][0]["entries"]
            result = call(
                owner,
                action,
                200 if mask & (1 << bit) else 403,
                source=fresh,
                message="好看",
                **current(),
            )
            after = call(owner)["rooms"][0]["entries"]
            if not mask & (1 << bit):
                assert before == after
            elif action == "upload":
                assert len(after) == len(before) + 1
            elif action == "like":
                assert after[0]["liked"] != before[0]["liked"]
            elif action == "comment":
                assert len(after[0]["comments"]) == len(before[0]["comments"]) + 1
            if action == "download" and mask & 2:
                assert result["image"]
    call(owner, "comment", 409, message="迟到", **old)
    call(owner, "remove_comment", 403, **current())
    before = call(owner)["rooms"][0]["entries"][0]
    call(partner, "remove_comment", **current())
    assert call(owner)["rooms"][0]["entries"][0]["comments"] == before["comments"][1:]
    call(partner, "withdraw", 403, **current())
    call(partner, "remove", **current())
    call(owner, "view", 403, **(current() | {"entry": old["entry"]}))
    assert original() == raw and call(owner, album="旅行")["rooms"] == travel
    assert source in {s["ref"] for s in call(owner)["sources"]}
    call(owner, "upload", source=source, **current())
    call(partner, "grant", reader=ref, rights=0, **current())
    last = call(owner)["rooms"][0]["entries"][-1]["entry"]
    call(owner, "withdraw", **(current() | {"entry": last}))
    call(owner, "view", 403, **(current() | {"entry": last}))
    assert original() == raw and call(owner, album="旅行")["rooms"] == travel
    closing = current()
    accepted["restore"] = False
    call(owner, "download", 403, **closing)
    assert not any(call(partner, "close", **closing).values())
    accepted["restore"] = True
    assert not call(owner)["rooms"]
    call(owner, "view", 403, **old)

    def stop(user):
        path = "/v1/family-groups"
        request = {"family": family}
        token = post(client, user, path, request)["stopToken"]
        reply = post(client, user, path, request | {"action": "stop_sharing", "stopToken": token})
        assert not any(reply.values())

    accepted["identity"] = False
    stop(owner)
    accepted["identity"] = True
    assert not call(partner, album="旅行")["rooms"][0]["entries"]
    assert original() == raw
    accepted["identity"] = False
    stop(partner)
    accepted["identity"] = True
    assert not call(owner, album="旅行")["rooms"]
