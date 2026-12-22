import base64
import io
from hashlib import sha256
from uuid import uuid4

from PIL import Image
from sqlalchemy import text

from .support import bearer, credentials
from .test_child_registration import pair


def test_photos(client, engine):
    a, b, _ = pair(client, 9641)

    def scope(user):
        h = client.get("/v1/spaces", headers=bearer(user)).json()["items"][0]
        return {"family": h["familyId"], "member": h["member"]}

    src, dst = scope(a), scope(b)

    def call(user, path, body, status=200):
        r = client.post("/v1/photos/" + path, headers=bearer(user), json=body)
        assert r.status_code == status, r.text[:100]
        return r.json()

    out = io.BytesIO()
    img = Image.new("RGB", (3, 3), "red")
    img.save(out, "JPEG", comment=b"location-secret")
    raw = out.getvalue()
    upload = src | {
        "recipient": dst["member"],
        "target": call(b, "list", dst)["here"],
        "asset": str(uuid4()),
        "version": 0,
        "data": base64.b64encode(raw).decode(),
        "digest": sha256(raw).hexdigest(),
        "access": "original",
    }
    assert call(a, "change", upload) == call(a, "change", upload)
    with engine.connect() as conn:
        assert raw not in bytes(
            conn.scalar(
                text("select original from photo_grants where asset=:id"), {"id": upload["asset"]}
            )
        )
    read = dst | {"asset": upload["asset"], "version": 1, "kind": "original"}
    call(a, "read", read, 403)
    call(b, "read", read | {"family": str(uuid4())}, 403)
    other = client.post("/v1/sessions", json=credentials(9642) | {"device": "android"}).json()
    call(other, "read", read, 403)
    code = client.get("/v1/devices", headers=bearer(other)).json()["here"]["code"]
    assert (
        client.post(
            "/v1/devices",
            headers=bearer(b),
            json={"code": code, "password": credentials(9642)["password"], "recover": False},
        ).status_code
        == 200
    )
    call(other, "read", read, 403)
    assert not call(other, "list", dst)["items"]
    with engine.begin() as conn:
        conn.execute(
            text("update device_sessions set trusted=false where scope_id=:id"),
            {"id": upload["target"]},
        )
    call(b, "read", read, 403)
    with engine.begin() as conn:
        conn.execute(
            text("update device_sessions set trusted=true where scope_id=:id"),
            {"id": upload["target"]},
        )
    assert base64.b64decode(call(b, "read", read)["data"]) == raw
    down = upload | {"version": 1, "data": "", "access": "preview"}
    call(a, "change", down)
    call(b, "read", read, 403)
    read["version"] = 2
    call(b, "read", read, 403)
    read["kind"] = "preview"
    call(b, "read", read | {"version": 1}, 409)
    small = base64.b64decode(call(b, "read", read)["data"])
    assert small != raw and b"location-secret" not in small
    call(a, "change", down | {"version": 2, "access": "revoked"})
    call(b, "read", read, 403)
    assert not call(b, "list", dst)["items"]
    call(a, "change", upload, 409)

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
