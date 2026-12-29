import base64
import io
from uuid import UUID, uuid4

from PIL import Image
from sqlalchemy import select

from yangyang.family.models import EventPost

from .support import bearer
from .test_admin import seed
from .test_parent_invitations import post


def test_discussion(client, engine):
    a, b, x, _, z = seed(client, engine, 7180)

    def read(u, q=""):
        return post(client, u, "/v1/calendar/read", {"query": q})["items"]

    def me(u):
        return read(u)[0]["selfRef"]

    ref = me(a)
    body = {
        "owner": ref,
        "revision": 0,
        "books": "私密",
        "events": [
            {
                "key": "one",
                "book": "私密",
                "title": "牙科",
                "place": "门诊",
                "start": 1800000000000,
                "end": 1800003600000,
                "day": False,
                "first": 60,
                "second": 10,
                "guests": [{"ref": me(b)}],
            }
        ],
        "windows": [{"ref": me(x), "start": 1799999900000, "end": 1800000300000}],
    }

    def save(u, status=204):
        assert client.post("/v1/calendar/save", json=body, headers=bearer(u)).status_code == status

    save(a)
    buf = io.BytesIO()
    Image.new("RGB", (8, 8), "green").save(buf, "PNG")
    op = str(uuid4())
    target = {"owner": ref, "key": "one", "thread": read(b)[0]["events"][0]["thread"]}
    msg = {
        "action": "comment",
        "operation": op,
        "message": "集合",
        "image": base64.b64encode(buf.getvalue()).decode(),
    }

    def call(user, status=200, **fields):
        response = client.post(
            "/v1/calendar/discussion", json=target | fields, headers=bearer(user)
        )
        assert response.status_code == status
        return response.json()

    outsider = seed(client, engine, 7190)[0]
    for other in (x, z, outsider):
        call(other, 404, **msg)
    assert call(b, **msg) == call(b, **msg)
    assert read(a)[0]["events"][0]["notice"]
    call(b, 409, **(msg | {"message": "变更"}))
    get = {"action": "photo", "operation": call(a)["lines"][0]["attachment"]}
    assert call(a, **get)["image"]
    call(x, 404, **get)
    call(outsider, 404, **get)
    call(b, 422, **(msg | {"image": "not-image", "operation": str(uuid4())}))
    with engine.connect() as db:
        stored = db.execute(select(EventPost).where(EventPost.operation == UUID(op))).one()
        assert stored.action == "comment"
        assert "集合".encode() not in stored.sealed
        assert b"PNG" not in stored.photo and b"JFIF" not in stored.photo

    assign = {"action": "assign", "operation": str(uuid4()), "assignee": me(b)}
    call(b, 404, **assign)
    call(a, 404, **(assign | {"assignee": me(x)}))
    assert call(a, **assign)["lead"] == me(b)
    assert read(b)[0]["events"][0]["notice"]
    body["revision"] = 1
    body["events"][0]["guests"] = []
    save(a)
    call(b, 404, **get)
    call(b, 404, **msg)
    assert not read(b)[0]["events"]
    body["revision"] = 2
    body["events"][0]["guests"] = [{"ref": me(b)}]
    save(a)
    call(b, 404, **get)
    assert not read(b)[0]["events"][0]["notice"]
