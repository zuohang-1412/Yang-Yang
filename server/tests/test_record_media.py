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


def test_group_photo_requires_every_subject_even_after_untag(client, engine):
    from .test_child_registration import CREATE, families, form

    a, b, _ = pair(client, 9480)
    for name in ("豆豆", "弟弟"):
        data = form(client, engine, a, families(client, a)[0]) | {"nickname": name}
        assert client.post(CREATE, json=data, headers=bearer(a)).is_success
    record = str(uuid4())
    data = create(client, a, record)
    req = share(client, a, record) | {"access": "preview"}
    plain = {k: req[k] for k in ("family", "member", "record", "digest")}
    own = post(client, a, "movie", plain)
    assert not own["subjects"]
    plain["revision"] = own["revision"]
    post(client, a, "movie", plain, 403)
    post(client, a, "movie", plain | {"allow": True})
    family = req["family"]
    with engine.begin() as conn:
        refs = list(
            conn.scalars(
                text(
                    "select member_ref from memberships where family_id=:f and member_ref not in (:member,:recipient)"
                ),
                req | {"f": family},
            )
        )
    assert len(refs) == 2
    tags = {f"member:{family}:{ref}": "同名" for ref in refs}
    data.update(journalFamily=family, journalPeople=tags)
    write(client, a, record, json.dumps(data), 1)
    tags.popitem()
    write(client, a, record, json.dumps(data), 2)
    post(client, a, "movie", plain | {"allow": True}, 409)
    post(client, a, "share-record", req, 403)
    copy = str(uuid4())
    create(client, a, copy)
    post(client, a, "share-record", req | {"record": copy}, 403)
    src = scope(client, a)
    legacy = {k: v for k, v in req.items() if k not in ("record", "video")} | {
        "version": 0,
        "data": data["photo"],
    }
    post(client, a, "change", legacy, 403)
    relation = post(client, a, "couple/list", src)["relation"]
    post(client, a, "couple/change", legacy | {"relation": relation}, 403)

    from .test_child_roles import actor_id, verify

    state = post(client, a, "permissions", req)
    assert len(state["subjects"]) == 2

    def decide(i, allow):
        state = post(client, a, "permissions", req)
        return {
            "item": req,
            "subject": state["subjects"][i]["key"],
            "revision": state["revision"],
            "allow": allow,
        }

    post(client, a, "decision", decide(0, True), 403)
    with engine.begin() as conn:
        for kid in conn.scalars(
            text("select person_id from memberships where member_ref in (:a,:b)"),
            {"a": refs[0], "b": refs[1]},
        ):
            verify(conn, kid, actor_id(conn, a))
    first = decide(0, True)
    post(client, b, "decision", first, 403)
    post(client, a, "decision", first)
    post(client, a, "decision", first, 409)
    post(client, a, "review-record", req, 403)
    post(client, a, "decision", decide(1, True))
    post(client, a, "review-record", req | {"access": "original"}, 403)
    frame = {k: req[k] for k in ("family", "member", "record", "digest")}
    state = post(client, a, "movie", frame)
    assert len(state["subjects"]) == 2
    assert not any(r["allowed"] for r in state["subjects"])
    post(client, b, "movie", frame, 403)
    post(client, a, "movie", frame | {"digest": "0" * 64}, 409)
    for subject in state["subjects"]:
        vote = frame | {"subject": subject["key"], "revision": state["revision"], "allow": True}
        state = post(client, a, "movie", vote)
        post(client, a, "movie", vote, 409)
    assert all(r["allowed"] for r in state["subjects"])
    locked = frame | {"revision": state["revision"]}
    post(client, a, "movie", locked)
    edit = post(client, a, "edit", frame)
    assert not any(r["allowed"] for r in edit["subjects"])
    post(client, b, "edit", frame, 403)
    post(client, a, "edit", locked, 409)
    for person in edit["subjects"]:
        choice = frame | {"subject": person["key"], "revision": edit["revision"], "allow": True}
        edit = post(client, a, "edit", choice)
    check_edit = frame | {"revision": edit["revision"]}
    post(client, a, "edit", check_edit)
    for mode in ("compose", "carousel", "export", "mask", "yearbook"):
        card = frame | {"mode": mode, "recipient": "a" * 64 if mode in ("export", "mask") else ""}
        post(client, a, "card", card | {"revision": edit["revision"]}, 409)
        state_card = post(client, a, "card", card)
        assert not any(r["allowed"] for r in state_card["subjects"])
        for person in state_card["subjects"]:
            decision = card | {"subject": person["key"], "allow": True}
            state_card = post(client, a, "card", decision | {"revision": state_card["revision"]})
        approved = card | {"revision": state_card["revision"], "allow": True}
        post(client, a, "card", approved)
        if mode == "export":
            post(client, a, "card", approved | {"recipient": "b" * 64}, 409)
        post(client, a, "card", approved | {"subject": person["key"], "allow": False})
        post(client, a, "card", approved, 409)
    post(client, a, "edit", choice | {"revision": edit["revision"], "allow": False})
    post(client, a, "edit", check_edit, 409)
    post(client, a, "movie", locked)
    post(client, a, "movie", vote | {"revision": state["revision"], "allow": False})
    post(client, a, "movie", locked, 409)
    view = post(client, a, "review-record", req)
    assert view["count"] == 2
    assert b"private-location" not in base64.b64decode(view["image"])
    thumb = legacy | {
        "data": view["image"],
        "digest": sha256(base64.b64decode(view["image"])).hexdigest(),
    }
    post(client, a, "change", thumb, 403)
    post(client, a, "couple/change", thumb | {"relation": relation}, 403)
    confirm = req | {"proof": view["proof"]}
    post(client, a, "share-record", confirm | {"record": copy}, 403)
    post(client, a, "decision", decide(1, False))
    post(client, a, "share-record", confirm, 403)
    post(client, a, "decision", decide(1, True))
    post(client, a, "share-record", confirm, 403)
    confirm["proof"] = post(client, a, "review-record", req)["proof"]
    item = post(client, a, "share-record", confirm)
    assert post(client, a, "share-record", confirm) == item
    read = scope(client, b) | {"asset": req["asset"], "kind": "preview", "version": 1}
    assert post(client, b, "read", read)["data"] == view["image"]
    received = str(uuid4())
    write(
        client,
        b,
        received,
        json.dumps({"author": b["profile"]["yangyangId"], "body": "", "photo": view["image"]}),
    )
    post(
        client, b, "movie", scope(client, b) | {"record": received, "digest": thumb["digest"]}, 403
    )
    post(client, b, "read", read | {"kind": "original"}, 403)
    post(client, a, "decision", decide(0, False))
    post(client, b, "read", read, 403)
    assert post(client, b, "media", scope(client, b))["items"] == []
    post(client, a, "share-record", confirm, 403)
    post(client, a, "stop", src | {"kind": "photo", "asset": req["asset"], "version": 1}, 204)


def test_adult_labels_mixed_photo_and_existing_grant(client, engine):
    from .test_child_registration import CREATE, families, form
    from .test_child_roles import actor_id, verify

    a, b, _ = pair(client, 9484)
    record = str(uuid4())
    data = create(client, a, record)
    req = share(client, a, record) | {"access": "preview"}
    family = req["family"]
    tags = {f"member:{family}:{req[k]}": "成人" for k in ("member", "recipient")}
    data.update(journalFamily=family, journalPeople=tags)
    write(client, a, record, json.dumps(data), 1)
    assert not post(client, a, "permissions", req)["subjects"]
    post(client, a, "share-record", req)
    read = scope(client, b) | {"asset": req["asset"], "kind": "preview", "version": 1}
    assert post(client, b, "read", read)["data"]
    child = form(client, engine, a, families(client, a)[0])
    assert client.post(CREATE, json=child, headers=bearer(a)).is_success
    with engine.begin() as conn:
        ref, kid = conn.execute(
            text(
                "select member_ref,person_id from memberships where family_id=:family and member_ref not in (:member,:recipient)"
            ),
            req,
        ).one()
        verify(conn, kid, actor_id(conn, a))
    key = f"member:{family}:{ref}"
    data["memberKey"] = key
    write(client, a, record, json.dumps(data), 2)
    post(client, b, "read", read, 403)
    post(client, a, "share-record", req, 403)
    post(
        client,
        a,
        "stop",
        scope(client, a) | {"kind": "photo", "asset": req["asset"], "version": 1},
        204,
    )
    req["asset"] = str(uuid4())
    state = post(client, a, "permissions", req)
    assert [r["key"] for r in state["subjects"]] == [key]
    post(
        client,
        a,
        "decision",
        {"item": req, "revision": state["revision"], "subject": key, "allow": True},
    )
    proof = post(client, a, "review-record", req)["proof"]
    post(client, a, "share-record", req | {"proof": proof})
    read["asset"] = req["asset"]
    assert post(client, b, "read", read)["data"]
    with engine.begin() as conn:
        conn.execute(
            text("update guardian_verifications set version=version+1 where child_id=:kid"),
            {"kid": kid},
        )
    post(client, b, "read", read, 403)
    post(client, a, "share-record", req | {"proof": proof}, 403)


def test_migration_keeps_historical_children_across_records():
    from alembic import command
    from alembic.config import Config

    from .conftest import TestClient, create_app, isolated_database
    from .test_child_registration import CREATE, families, form

    with isolated_database() as db, TestClient(create_app(engine=db)) as c:
        a, _, home = pair(c, 9488)
        for name in ("甲", "乙"):
            body = form(c, db, a, families(c, a)[0]) | {"nickname": name}
            assert c.post(CREATE, json=body, headers=bearer(a)).is_success
        family = home["familyId"]
        with db.begin() as conn:
            cfg = Config("alembic.ini")
            cfg.attributes["connection"] = conn
            command.downgrade(cfg, "0096")
            keys = conn.execute(
                text("""select 'member:' || family_id || ':' || member_ref,account_id
                from memberships join people using(person_id) where family_id=:f"""),
                {"f": family},
            ).all()
            adults = {k: "成人" for k, account in keys if account}
            kids = {k for k, account in keys if not account}
            assert len(kids) == 2
            first, second = sorted(kids)
            for labels in ({"memberKey": first}, {"journalPeople": adults | {second: "乙"}}):
                payload = json.dumps({"photo": base64.b64encode(photo()).decode(), **labels})
                conn.execute(
                    text("""insert into private_records(owner,kind,record,version,payload,video)
                    select account_id,'diary',:id,1,:payload,'' from accounts where public_id=:a"""),
                    {"id": uuid4(), "payload": payload, "a": a["profile"]["yangyangId"]},
                )
            command.upgrade(cfg, "head")
            assert set(conn.scalars(text("select subject from mask_subjects"))) == kids | set(
                adults
            )
            assert conn.execute(text("select subjects,approvals from photo_protection")).one() == (
                sorted(kids),
                {},
            )
        with pytest.raises(RuntimeError, match="保护名单"), db.begin() as conn:
            cfg.attributes["connection"] = conn
            command.downgrade(cfg, "0096")


@pytest.mark.parametrize("video", [True, False])
def test_redact_only_own_approved_source(client, video):
    a, b, _ = pair(client, 5820 + 2 * video)
    record = str(uuid4())
    create(client, a, record, video)
    src = share(client, a, record, video)
    args = scope(client, a) | {
        "record": record,
        "digest": src["digest"],
        "recipient": "a" * 64,
        "mode": "maskVideo" if video else "mask",
    }
    state = post(client, a, "card", args)
    job = args | {
        "revision": state["revision"],
        "allow": True,
        "boxes": [{"left": 0, "top": 0, "right": 5000, "bottom": 10000}],
    }
    post(client, b, "redact", job, 403)
    post(client, a, "redact", job | {"recipient": "b" * 64}, 409)
    post(
        client, a, "redact", job | {"boxes": [{"left": 1, "top": 1, "right": 0, "bottom": 0}]}, 422
    )
    assert not post(client, a, "redact", job | {"boxes": []})["data"]
    result = post(client, a, "redact", job)
    raw = base64.b64decode(result["data"])
    assert b"private-location" not in raw
    assert sha256(raw).hexdigest() != src["digest"]
    if video:
        with av.open(io.BytesIO(raw)) as clip:
            assert len(clip.streams) == 1
            frames = [frame.to_image() for frame in clip.decode(video=0)]
            assert len(frames) == 10
    else:
        frames = [Image.open(io.BytesIO(raw))]
    assert len(result["frames"]) == len(frames)
    for frame in frames:
        assert max(frame.getpixel((0, 0))) <= 8


def test_legacy_video_tags_cover_untouched_siblings(client, engine):
    from .test_child_registration import CREATE, families, form

    a, _, _ = pair(client, 5770)
    for name in ("星星", "月亮"):
        assert client.post(
            CREATE,
            json=form(client, engine, a, families(client, a)[0]) | {"nickname": name},
            headers=bearer(a),
        ).is_success
    record = str(uuid4())
    create(client, a, record, True)
    src = share(client, a, record, True)
    family = src["family"]
    args = scope(client, a) | {
        "record": record,
        "digest": src["digest"],
        "mode": "maskVideo",
        "recipient": "b" * 64,
    }
    prior = post(client, a, "card", args)
    with engine.begin() as conn:
        refs = list(
            conn.scalars(
                text(
                    "select member_ref from memberships where family_id=:family and member_ref not in (:member,:recipient)"
                ),
                src,
            )
        )
    assert len(refs) == 2
    for ref in refs:
        other = str(uuid4())
        data = create(client, a, other, True)
        data.update(journalPeople={f"member:{family}:{ref}": "孩子"})
        with engine.begin() as conn:
            conn.execute(
                text("update private_records set payload=:payload where record=:record"),
                {"payload": json.dumps(data), "record": other},
            )
    post(client, a, "card", args | {"revision": prior["revision"], "allow": True}, 409)
    for rid in (record, str(uuid4())):
        if rid != record:
            create(client, a, rid, True)
        job = args | {"record": rid}
        state = post(client, a, "card", job)
        assert len(state["subjects"]) == 2
        post(
            client,
            a,
            "redact",
            job | {"allow": True, "revision": state["revision"], "boxes": []},
            403,
        )

    # The ordinary photo flow filters adult labels. A missing adult
    # decision must still prevent video export via an unlabelled sibling.
    adult = f"member:{family}:{src['recipient']}"
    data["memberKey"] = adult
    write(client, a, other, json.dumps(data), 1)
    write(client, a, other, json.dumps({k: v for k, v in data.items() if k != "memberKey"}), 2)
    state = post(client, a, "card", args)
    assert any(s["key"] == adult and not s["eligible"] for s in state["subjects"])


def test_gif_final_frame_and_private_comment():
    from fastapi import HTTPException
    from PIL import ImageSequence

    from yangyang.family.photos import preview
    from yangyang.family.redaction import MaskBox, render

    original = io.BytesIO()
    frames = [Image.new("RGB", (80, 60), color) for color in ("lime", "blue", "yellow")]
    for i, image in enumerate(frames):
        image.paste((255, 0, 0), (i * 32, 0, i * 32 + 16, 20))
    frames[0].save(
        original,
        "GIF",
        save_all=True,
        append_images=frames[1:],
        duration=100,
        comment=b"secret-address",
    )
    raw = original.getvalue()
    with pytest.raises(HTTPException):
        preview(raw)
    result = render(raw, False, [MaskBox(left=0, top=0, right=10000, bottom=4000)])
    out = base64.b64decode(result.data)
    assert b"secret-address" not in out and b"secret-address" in raw
    with Image.open(io.BytesIO(out)) as gif:
        assert len(result.frames) == gif.n_frames == 3
        for i, f in enumerate(ImageSequence.Iterator(gif)):
            assert f.convert("RGB").crop((0, 0, 80, 20)).getbbox() is None
            assert f.convert("RGB").getpixel((10, 50)) == frames[i].getpixel((10, 50))


@pytest.mark.parametrize("animated", [False, True])
def test_mask_adult_label_blocks_unmarked_duplicate_without_granting_preview(client, animated):
    a, _, _ = pair(client, 5790 + 2 * animated)
    original, copy = str(uuid4()), str(uuid4())
    raw = photo()
    if animated:
        buf = io.BytesIO()
        Image.new("RGB", (40, 30), "red").save(
            buf, "GIF", save_all=True, append_images=[Image.new("RGB", (40, 30), "blue")]
        )
        raw = buf.getvalue()
    data = {
        "photo": base64.b64encode(raw).decode(),
        "body": "",
        "author": a["profile"]["yangyangId"],
    }
    write(client, a, copy, json.dumps(data))
    req = share(client, a, copy) | {"digest": sha256(raw).hexdigest(), "access": "preview"}
    mask = scope(client, a) | {
        "record": copy,
        "mode": "mask",
        "recipient": "e" * 64,
        "digest": req["digest"],
    }
    prior = post(client, a, "card", mask)
    tagged = data | {"journalPeople": {f"member:{req['family']}:{req['recipient']}": "成人"}}
    write(client, a, original, json.dumps(tagged))
    post(client, a, "card", mask | {"record": original}, 403)
    post(client, a, "card", mask, 403)
    write(client, a, original, json.dumps(data), 1)
    post(
        client, a, "redact", mask | {"revision": prior["revision"], "allow": True, "boxes": []}, 403
    )
    if animated:
        post(client, a, "permissions", req, 422)
    else:
        assert not post(client, a, "permissions", req)["subjects"]
    post(client, a, "share-record", req, 422 if animated else 200)


@pytest.mark.parametrize("video", [True, False])
def test_clip_isolated_permission_and_preview(client, video):
    a, b, _ = pair(client, 5890 + 2 * video)
    record = str(uuid4())
    create(client, a, record, video)
    digest = share(client, a, record, video)["digest"]
    req = scope(client, a) | {
        "record": record,
        "digest": digest,
        "recipient": "d" * 64,
        "mode": "clipVideo" if video else "clip",
    }
    old = post(client, a, "card", req | {"mode": "maskVideo" if video else "mask"})
    state = post(client, a, "card", req)
    frame = req | {"revision": state["revision"], "allow": True}
    segment = {"source": frame, "start": 0, "end": 0, "speed": 1, "freeze": False}
    job = {
        "parts": [segment],
        "fade": False,
        "denoise": False,
        "voice": "",
        "caption": "",
        "gif": False,
    }
    post(client, b, "clips", job, 403)
    post(
        client,
        a,
        "clips",
        job | {"parts": [segment | {"source": frame | {"revision": old["revision"]}}]},
        409,
    )
    for gif in (True, False):
        result = post(client, a, "clips", job | {"gif": gif})
        raw = base64.b64decode(result["data"])
        assert b"private-location" not in raw
        assert result["extension"] == ("gif" if gif else "mp4")
        assert result["frames"]
    assert post(client, a, "card", req) == state


def test_clip_excludes_trimmed_frames_and_audio():
    from array import array
    from types import SimpleNamespace

    from yangyang.family.clips import TICK, mix, movie, timeline

    raw = io.BytesIO()
    frames = [
        Image.new("RGB", (320, 320), "red" if i < 2 or i >= 8 else "green") for i in range(10)
    ]
    audio = array("h", [12000 if i < 2 * TICK or i >= 8 * TICK else 0 for i in range(10 * TICK)])
    movie(raw, frames, audio)
    part = SimpleNamespace(
        source=SimpleNamespace(video=True), start=3, end=7, speed=2, freeze=False
    )
    images, sound = timeline(raw.getvalue(), part)
    assert len(images) == 2 and len(sound) == TICK * 2
    assert all(im.getpixel((10, 10))[0] < 8 for im in images)
    assert max(map(abs, sound)) < 32
    quiet = array("h", [400] * TICK + [2000] * TICK)
    assert mix(quiet, b"", True) == array("h", [50] * TICK + [2000] * TICK)
    part.freeze = True
    images, sound = timeline(raw.getvalue(), part)
    assert len(images) == 10 and not any(sound)


def test_clip_rejects_discontinuous_video():
    from fractions import Fraction
    from types import SimpleNamespace

    from yangyang.family.clips import timeline

    raw = io.BytesIO()
    with av.open(raw, "w", format="mp4") as dst:
        v = dst.add_stream("libx264", rate=10)
        v.width = v.height = 32
        for pts in [10, 11, 14, 15]:
            frame = av.VideoFrame.from_image(Image.new("RGB", (32, 32), "red"))
            frame.pts = pts
            frame.time_base = Fraction(1, 10)
            dst.mux(v.encode(frame))
        dst.mux(v.encode())
    with pytest.raises(ValueError, match="timestamp"):
        timeline(raw.getvalue(), SimpleNamespace(source=SimpleNamespace(video=True)))


def test_recall_excludes_archived_source_without_revoking_album(client):
    from uuid import NAMESPACE_URL, uuid5

    a, b, _ = pair(client, 4510)
    record = str(uuid4())
    owner = create(client, a, record)["author"]
    post(client, a, "share-record", share(client, a, record))
    dst = scope(client, b)
    query = dst | {"recall": True}
    assert len(post(client, b, "media", query)["items"]) == 1
    mark = {
        "owner": owner,
        "story": str(uuid5(NAMESPACE_URL, f"yangyang/personal/{owner}/{record}")),
        "archived": True,
        "version": 0,
    }
    assert client.post("/v1/personal-archive", json=mark, headers=bearer(a)).status_code == 200
    assert not post(client, b, "media", query)["items"]
    assert len(post(client, b, "media", dst)["items"]) == 1


@pytest.mark.parametrize("action", ["stop", "end"])
def test_recall_does_not_resurface_stopped_partner(client, action):
    a, b, home = pair(client, 4512 if action == "stop" else 4514)
    record = str(uuid4())
    create(client, a, record)
    post(client, a, "share-record", share(client, a, record) | {"access": "preview"})
    query = scope(client, b) | {"recall": True}
    assert len(post(client, b, "media", query)["items"]) == 1
    change = {"familyId": home["familyId"], "rosterVersion": 1, "action": action}
    assert client.post("/v1/partnership", json=change, headers=bearer(a)).status_code == 200
    assert not post(client, b, "media", query)["items"]


def test_sharing_copy_pixels_sound_and_metadata():
    from array import array

    from yangyang.family.clips import TICK, movie
    from yangyang.family.redaction import MaskBox, render

    box = MaskBox(left=0, top=0, right=4000, bottom=10000)
    outputs = []
    for color in ("green", "blue"):
        frames = [Image.new("RGB", (320, 320), color) for _ in range(10)]
        frames[-1].paste("red", (0, 0, 90, 320))
        source = io.BytesIO()
        movie(source, frames, array("h", [500, -500] * (5 * TICK)))
        tagged = io.BytesIO()
        private = {
            "location": "+00.0000+000.0000/",
            "title": "fictional-school",
            "comment": "private-note",
            "filename": "private://fictional-original.mov",
        }
        with (
            av.open(io.BytesIO(source.getvalue())) as src,
            av.open(tagged, "w", format="mp4", options={"movflags": "use_metadata_tags"}) as dst,
        ):
            dst.metadata.update(private)
            tracks = [dst.add_stream_from_template(s) for s in src.streams]
            for packet in src.demux():
                if packet.dts is not None:
                    packet.stream = tracks[packet.stream.index]
                    dst.mux(packet)
        raw = tagged.getvalue()
        before = sha256(raw).digest()
        with av.open(io.BytesIO(raw)) as original:
            assert private.items() <= original.metadata.items()
            assert len(original.streams.audio) == 1
        copy = base64.b64decode(render(raw, True, [box]).data)
        assert sha256(raw).digest() == before
        assert all(value.encode() not in copy for value in private.values())
        with av.open(io.BytesIO(copy)) as result:
            assert [s.type for s in result.streams] == ["video"]
            assert not {"location", "title", "comment", "filename"} & result.metadata.keys()
            decoded = [f.to_image() for f in result.decode(video=0)]
            assert len(decoded) == 10
            assert all(max(f.getpixel((50, 50))) < 10 for f in decoded)
            outputs.append(decoded[-1].getpixel((240, 100)))
    assert outputs[0][1] > 110 and outputs[1][2] > 230
