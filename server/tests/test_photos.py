import base64
import io
import json
from hashlib import sha256
from uuid import uuid4

import av
import pytest
from PIL import Image
from sqlalchemy import text

from .support import bearer, credentials
from .test_child_registration import pair


@pytest.mark.parametrize("video", [False, True])
@pytest.mark.parametrize("ended", [False, True])
def test_photos(client, engine, video, ended):
    first = (8571 if ended else 9641) + (2 if video else 0)
    a, b, _ = pair(client, first)

    def scope(user):
        h = client.get("/v1/spaces", headers=bearer(user)).json()["items"][0]
        return {"family": h["familyId"], "member": h["member"]}

    src, dst = scope(a), scope(b)

    def call(user, path, body, status=200):
        url = "/v1/photos/" + ("videos/" if video else "") + path
        if video and path == "change":
            r = client.post(
                url,
                headers=bearer(user) | {"x-grant": json.dumps(body | {"data": ""})},
                content=base64.b64decode(body["data"]),
            )
        else:
            if video and path == "read":
                body = {"part": 0} | body
            r = client.post(url, headers=bearer(user), json=body)
        assert r.status_code == status, r.text[:100]
        return r.json()

    out = io.BytesIO()
    img = Image.new("RGB", (3, 3), "red")
    img.save(out, "JPEG", comment=b"location-secret")
    raw = out.getvalue()
    if video:
        out = io.BytesIO()
        with av.open(out, "w", format="mp4") as movie:
            track = movie.add_stream("mpeg4", rate=24)
            track.width = track.height = 32
            for packet in (
                track.encode(av.VideoFrame.from_image(img.resize((32, 32)))) + track.encode()
            ):
                movie.mux(packet)
        raw = out.getvalue()
        raw += bytes(262144)
    upload = src | {
        "recipient": dst["member"],
        "target": call(b, "list", dst)["here"],
        "asset": str(uuid4()),
        "version": 0,
        "data": base64.b64encode(raw).decode(),
        "digest": sha256(raw).hexdigest(),
        "access": "original",
    }
    if video:
        from .support import sample_video

        clip = sample_video()
        cover = upload | {
            "access": "preview",
            "asset": str(uuid4()),
            "data": base64.b64encode(clip).decode(),
            "digest": sha256(clip).hexdigest(),
        }
        call(a, "change", cover, 413)
        call(
            a,
            "change",
            cover
            | {
                "data": base64.b64encode(raw[:-262144]).decode(),
                "digest": sha256(raw[:-262144]).hexdigest(),
            },
            422,
        )
        out = io.BytesIO()
        img.save(out, "JPEG")
        cover.update(
            data=base64.b64encode(out.getvalue()).decode(),
            digest=sha256(out.getvalue()).hexdigest(),
        )
        call(a, "change", cover)
        call(a, "change", cover)
        request = dst | {"asset": cover["asset"], "version": 1, "kind": "preview"}
        assert call(b, "read", request)["data"]
        call(b, "read", request | {"kind": "original"}, 403)
        with engine.connect() as conn:
            assert (
                conn.scalar(
                    text("select length(original) from video_grants where asset=:id"),
                    {"id": cover["asset"]},
                )
                == 0
            )
        call(a, "change", cover | {"access": "revoked", "version": 1, "data": ""})
        call(b, "read", request, 403)
        limit = 50 * 1024 * 1024
        padded = raw.ljust(limit, b"\0")
        large = upload | {"asset": str(uuid4()), "data": "", "digest": sha256(padded).hexdigest()}
        for content, status in [(padded + b"x", 413), (padded, 200)]:
            result = client.post(
                "/v1/photos/videos/change",
                headers=bearer(a) | {"x-grant": json.dumps(large)},
                content=content,
            )
            assert result.status_code == status
        assert result.json()["size"] == limit
        last = call(
            b,
            "read",
            dst | {"asset": large["asset"], "version": 1, "kind": "original", "part": 399},
        )
        assert base64.b64decode(last["data"]) == padded[-131072:]
        call(a, "change", large | {"version": 1, "access": "revoked"})
        del padded, content, result
        call(
            a,
            "change",
            upload
            | {"data": base64.b64encode(b"bad").decode(), "digest": sha256(b"bad").hexdigest()},
            422,
        )
    assert call(a, "change", upload) == call(a, "change", upload)
    with engine.connect() as conn:
        assert raw not in bytes(
            conn.scalar(
                text(
                    "select original from video_grants where asset=:id"
                    if video
                    else "select original from photo_grants where asset=:id"
                ),
                {"id": upload["asset"]},
            )
        )
    if ended:
        assert (
            client.post(
                "/v1/partnership",
                headers=bearer(a),
                json={"familyId": src["family"], "action": "end", "rosterVersion": 1},
            ).status_code
            == 200
        )
        assert not any(d["member"] == dst["member"] for d in call(a, "list", src)["devices"])
        call(a, "change", upload | {"asset": str(uuid4())}, 403)
        call(a, "change", upload)
    read = dst | {"asset": upload["asset"], "version": 1, "kind": "original"}
    call(a, "read", read, 403)
    call(b, "read", read | {"family": str(uuid4())}, 403)
    other = client.post(
        "/v1/sessions",
        json=credentials(first + 1) | {"device": "android"},
    ).json()
    call(other, "read", read, 403)
    code = client.get("/v1/devices", headers=bearer(other)).json()["here"]["code"]
    assert (
        client.post(
            "/v1/devices",
            headers=bearer(b),
            json={
                "code": code,
                "password": credentials(first + 1)["password"],
                "recover": False,
            },
        ).status_code
        == 200
    )
    call(other, "read", read, 403)
    assert not call(other, "list", dst)["items"]
    assert not client.get("/v1/timeline", headers=bearer(other)).json()["items"]
    with engine.begin() as conn:
        conn.execute(
            text("update device_sessions set trusted=false where scope_id=:id"),
            {"id": upload["target"]},
        )
    call(b, "read", read, 403)
    assert client.get("/v1/timeline", headers=bearer(b)).status_code == 403
    with engine.begin() as conn:
        conn.execute(
            text("update device_sessions set trusted=true where scope_id=:id"),
            {"id": upload["target"]},
        )
    for attempt in range(2):
        assert (
            b"".join(
                base64.b64decode(call(b, "read", read | ({"part": i} if video else {}))["data"])
                for i in range(3 if video else 1)
            )
            == raw
        )

    def timeline():
        return client.get("/v1/timeline", headers=bearer(b)).json()["items"]

    assert timeline()[0]["download"]
    down = upload | {"version": 1, "data": "", "access": "preview"}
    call(a, "change", down)
    assert not timeline()[0]["download"]
    call(b, "read", read, 403)
    read["version"] = 2
    call(b, "read", read, 403)
    read["kind"] = "preview"
    call(b, "read", read | {"version": 1}, 409)
    small = base64.b64decode(call(b, "read", read)["data"])
    assert small != raw and b"location-secret" not in small
    call(a, "change", down | {"version": 2, "access": "revoked"})
    call(b, "read", read, 403)
    assert not timeline()
    assert not call(b, "list", dst)["items"]
    call(a, "change", upload, 409)

    if ended:
        return

    # Simulate a new membership in the same family for the same account.
    new_asset = str(uuid4())
    call(a, "change", upload | {"asset": new_asset})
    with engine.begin() as conn:
        conn.execute(
            text("update memberships set member_ref=gen_random_uuid() where member_ref=:ref"),
            {"ref": dst["member"]},
        )
    new_scope = scope(b)
    assert new_scope != dst
    assert not call(b, "list", new_scope)["items"]
    for who in (dst, new_scope):
        call(b, "read", who | {"asset": new_asset, "kind": "original", "version": 1}, 403)

    if not video:
        from .test_leave import change, end, preview

        pending = upload | {"asset": str(uuid4()), "recipient": new_scope["member"]}
        call(b, "change", pending, 403)
        end(client, b)
        change(client, b, "leave", preview(client, b)["target"])
        call(a, "change", pending, 403)
        call(a, "change", pending | {"access": "revoked", "data": "", "version": 1}, 403)
        call(b, "list", new_scope, 403)
