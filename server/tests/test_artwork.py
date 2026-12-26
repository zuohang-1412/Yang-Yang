import base64
from io import BytesIO
from uuid import uuid4

from PIL import Image
from sqlalchemy import text

from .test_care_grants import bootstrap, items, request_for
from .test_parent_invitations import post

URL = "/v1/artwork"


def test_artwork(client, engine):
    owner, partner, elder = bootstrap(client, engine, 8891)
    other, _, outsider = bootstrap(client, engine, 8981)
    a = request_for(client, owner, elder)
    b = request_for(client, other, outsider)
    child = items(client, owner, "/v1/managed-children")[0]
    data = {k: a[k] for k in ("requestId", "familyId", "childRef")}
    stream = BytesIO()
    Image.new("RGB", (30, 40)).save(stream, "JPEG")
    data.update(
        authorizationRef=child["authorizationRef"],
        created="2026-01-02",
        words="三棵树",
        original=base64.b64encode(stream.getvalue()).decode(),
        remove=False,
    )

    def send(user=owner, status=200, **changes):
        return post(client, user, URL, data | changes, status)

    for key in ("familyId", "childRef"):
        send(status=403, **{key: b[key]})
    send(status=403, authorizationRef=str(uuid4()))
    send(status=409, original="AAAA")
    send(status=409, created="2026-02-30")
    send()
    send()
    send(status=409, words="替换")
    (row,) = items(client, owner, URL)
    assert row["artist"] == "豆豆" and row["recorder"] and row["recorder"] != "豆豆"
    for key, value in data.items():
        if key != "remove":
            assert row[key] == value
    for user in (partner, other, outsider, elder):
        assert not items(client, user, URL)
        send(user, 403, remove=True)
    send(remove=True)
    send(remove=True)
    assert not items(client, owner, URL)
    send(status=409)
    send(requestId=str(uuid4()))
    with engine.begin() as db:
        db.execute(
            text("update child_managers set ends_at=now() where authorization_ref=:ref"),
            {"ref": child["authorizationRef"]},
        )
    assert not items(client, owner, URL)
    send(status=403)


def test_same_family_sibling(client, engine):
    from .test_child_registration import CREATE, form
    from .test_parent_invitations import home

    owner, _, _ = bootstrap(client, engine, 8991)
    first = items(client, owner, "/v1/managed-children")[0]
    post(
        client,
        owner,
        CREATE,
        form(client, engine, owner, home(client, owner)) | {"nickname": "暖暖"},
    )
    sibling = next(
        c
        for c in items(client, owner, "/v1/managed-children")
        if c["childRef"] != first["childRef"]
    )
    post(
        client,
        owner,
        URL,
        {
            "requestId": str(uuid4()),
            "familyId": first["familyId"],
            "childRef": sibling["childRef"],
            "authorizationRef": first["authorizationRef"],
            "created": "2026-01-02",
            "words": "秘密",
            "original": "",
            "remove": False,
        },
        403,
    )
