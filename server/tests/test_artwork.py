import base64
from io import BytesIO
from uuid import uuid4

import pytest
from PIL import Image
from sqlalchemy import text

from .conftest import isolated_database
from .test_care_grants import bootstrap, items, request_for
from .test_parent_invitations import post

URL = "/v1/artwork"


@pytest.fixture(scope="module")
def engine():
    with isolated_database() as db:
        yield db


def test_artwork(client, engine):
    owner, partner, elder = bootstrap(client, engine, 8891)
    other, _, outsider = bootstrap(client, engine, 8981)
    a = request_for(client, owner, elder)
    b = request_for(client, other, outsider)
    child = items(client, owner, "/v1/managed-children")[0]
    data = {k: a[k] for k in ("requestId", "familyId", "childRef")}
    stream = BytesIO()
    from PIL.PngImagePlugin import PngInfo

    picture = Image.new("RGBA", (2048, 80), "white")
    picture.paste((255, 0, 0, 0), (0, 0, 1024, 80))
    picture.paste((0, 0, 255, 0), (64, 0, 128, 80))
    info = PngInfo()
    info.add_text("GPS", "secret-location")
    picture.save(stream, "PNG", pnginfo=info)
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
    from .support import bearer

    def views(user):
        return client.get(URL, headers=bearer(user)).json()["received"]

    choice = dict(
        data, original="", action="share", recipientRef=row["readers"][0]["ref"], revision=0
    )
    foreign = items(client, other, "/v1/managed-children")[0]
    foreign_data = dict(
        data,
        familyId=b["familyId"],
        childRef=b["childRef"],
        authorizationRef=foreign["authorizationRef"],
    )
    foreign_row = send(other, **foreign_data)["items"][0]
    send(status=403, **dict(choice, recipientRef=foreign_row["readers"][0]["ref"]))
    send(other, 403, **choice)
    send(**choice)
    send(**choice)
    (view,) = views(elder)
    assert set(view) == {"artist", "recorder", "words", "preview"}
    assert view["words"] == data["words"] and view["preview"] != data["original"]
    assert view["preview"] == row["preview"]
    raw = base64.b64decode(view["preview"])
    assert b"secret-location" not in raw
    with Image.open(BytesIO(raw)) as image:
        assert image.size == (1024, 40)
        assert image.getextrema() == ((255, 255),) * 3
    assert not views(outsider) and not views(partner)
    send(**dict(choice, action="withdraw", revision=1))
    assert not views(elder)
    send(status=409, **choice)
    send(**dict(choice, revision=2))
    send(remove=True)
    assert not views(elder)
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
    stream = BytesIO()
    Image.new("RGB", (20, 20)).save(stream, "PNG")
    data = {
        "requestId": str(uuid4()),
        "familyId": first["familyId"],
        "childRef": first["childRef"],
        "authorizationRef": first["authorizationRef"],
        "created": "2026-01-02",
        "words": "秘密",
        "original": base64.b64encode(stream.getvalue()).decode(),
        "remove": False,
    }
    row = post(client, owner, URL, data)["items"][0]
    data.update(
        requestId=str(uuid4()),
        childRef=sibling["childRef"],
        authorizationRef=sibling["authorizationRef"],
    )
    saved = post(client, owner, URL, data)
    assert not next(r for r in saved["items"] if r["requestId"] == data["requestId"])["readers"]
    post(
        client,
        owner,
        URL,
        dict(data, original="", action="share", recipientRef=row["readers"][0]["ref"]),
        403,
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


def test_share_loses_authority_while_waiting(client, engine):
    from concurrent.futures import ThreadPoolExecutor
    from time import monotonic, sleep

    owner, _, elder = bootstrap(client, engine, 8941)
    a = request_for(client, owner, elder)
    child = items(client, owner, "/v1/managed-children")[0]
    stream = BytesIO()
    Image.new("RGB", (20, 20)).save(stream, "PNG")
    data = {k: a[k] for k in ("requestId", "familyId", "childRef")}
    data.update(
        authorizationRef=child["authorizationRef"],
        created="2026-01-02",
        words="一棵树",
        original=base64.b64encode(stream.getvalue()).decode(),
        remove=False,
    )
    row = post(client, owner, URL, data)["items"][0]
    data.update(action="share", recipientRef=row["readers"][0]["ref"], original="")
    with ThreadPoolExecutor() as pool:
        with engine.begin() as db:
            db.execute(
                text("update child_managers set ends_at=now() where authorization_ref=:ref"),
                {"ref": child["authorizationRef"]},
            )
            pending = pool.submit(post, client, owner, URL, data, 403)
            if pending.done():
                pending.result()
            deadline = monotonic() + 5
            while not db.scalar(
                text(
                    "select exists(select from pg_stat_activity where pg_backend_pid() = any(pg_blocking_pids(pid)))"
                )
            ):
                if pending.done():
                    pending.result()
                db.execute(text("select pg_stat_clear_snapshot()"))
                assert monotonic() < deadline
                sleep(0.02)
        pending.result(timeout=5)
    with engine.begin() as db:
        assert (
            db.scalar(text("select revision from artworks where id=:id"), {"id": data["requestId"]})
            == 0
        )
