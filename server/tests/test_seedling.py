import base64
import io
from concurrent.futures import ThreadPoolExecutor
from hashlib import sha256
from uuid import uuid4

import pytest
from PIL import Image
from sqlalchemy import text

from .conftest import isolated_database
from .support import bearer
from .test_child_registration import pair


@pytest.fixture
def engine():
    # Account numbers overlap parametrized home-join fixtures.
    with isolated_database() as db:
        yield db


def test_seedling(client, engine, monkeypatch):
    a, b, _ = pair(client, 8210)
    c, _, _ = pair(client, 8212)

    def scope(u):
        h = client.get("/v1/spaces", headers=bearer(u)).json()["items"][0]
        return {"family": h["familyId"], "member": h["member"]}

    x, y, z = map(scope, (a, b, c))

    def post(u, path, body, status=200):
        r = client.post("/v1/" + path, headers=bearer(u), json=body)
        assert r.status_code == status, r.text[:100]
        return r.json()

    r = post(a, "questions", x)["relation"]
    key = str(uuid4())
    day = post(a, "questions", x)["day"]

    def grow(user=a, home=x, action="read", source="", revision=0, status=200):
        return post(
            user,
            "questions/seedling",
            home | {"relation": r, "action": action, "source": source, "revision": revision},
            status,
        )

    grow(c, z, status=403)
    grow(a, y, status=403)
    grow(action="decorate", status=409)

    def answer(user, home, value):
        post(
            user,
            "questions/choose",
            home
            | {"relation": r, "day": day, "action": "answer" if value else "skip", "answer": value},
        )

    answer(a, x, "私密")
    grow(action="join", source=day, status=409)
    answer(b, y, "")
    grow(action="join", source=day, status=409)

    def wish(user, home, action, revision):
        post(
            user,
            "questions/wishes",
            home
            | {
                "relation": r,
                "ref": key,
                "action": action,
                "revision": revision,
                "day": day,
                "title": "虚构踏青",
            },
        )

    picture = io.BytesIO()
    Image.new("RGB", (3, 3), "green").save(picture, "JPEG")
    raw = picture.getvalue()
    asset = str(uuid4())
    grant = x | {
        "recipient": y["member"],
        "target": post(b, "photos/list", y)["here"],
        "asset": asset,
        "version": 0,
        "data": base64.b64encode(raw).decode(),
        "digest": sha256(raw).hexdigest(),
        "access": "original",
    }
    post(a, "photos/change", grant)
    read = y | {"asset": asset, "version": 1, "kind": "original"}

    def snapshot():
        return post(b, "photos/list", y), post(b, "photos/read", read)["data"]

    before = snapshot()
    assert base64.b64decode(before[1]) == raw
    wish(a, x, "add", 0)
    wish(a, x, "plan", 0)
    wish(b, y, "accept", 1)
    grow(action="join", source=key, status=409)
    wish(a, x, "finish", 2)
    assert not grow(action="join", source=key)["earned"]
    with ThreadPoolExecutor(2) as pool:
        results = list(pool.map(lambda _: grow(b, y, "join", key, 1), range(2)))
    assert results[0] == results[1] and results[0]["earned"]
    assert grow(action="decorate", revision=2)["decorated"]
    assert snapshot() == before
    monkeypatch.setattr("yangyang.family.questions.today", lambda: "2099-10-10")
    assert grow(b, y)["decorated"]
    assert not grow(b, y, "remove", revision=3)["decorated"]
    assert snapshot() == before
    grow(action="decorate", revision=2, status=409)
    with engine.connect() as conn:
        assert conn.scalar(text("select count(*) from seedling")) == 1

    with engine.begin() as conn:
        conn.execute(
            text(
                "insert into child_origins(child_id,created_by,birth_date,transfer) select person_id,account_id,'1990-01-01',json_build_object('state','pending') from people where person_id=(select person_id from memberships where member_ref=:m)"
            ),
            {"m": y["member"]},
        )
    grow(status=403)
    with engine.begin() as conn:
        conn.execute(text("update child_origins set transfer=json_build_object('state','done')"))
    assert grow()["earned"]
    stop = {"familyId": x["family"], "action": "stop", "rosterVersion": 1}
    post(a, "partnership", stop)
    grow(b, y, status=403)
    post(b, "partnership", stop | {"action": "end", "rosterVersion": 2})
    grow(status=403)
    with engine.begin() as conn:
        conn.execute(
            text(
                "update partnerships set ended_at=null,first_stopped=null,second_stopped=null where family_id=:f"
            ),
            {"f": x["family"]},
        )

    # The public invitation flow currently prevents re-pairing the same two people.
    # Simulate a newly confirmed invitation in the same home, with identical members.
    with engine.begin() as conn:
        new_id = uuid4()
        conn.execute(
            text("""insert into partner_invitations
            (invitation_id,request_id,sender_id,recipient_id,intent,status,expires_at)
            select :new,gen_random_uuid(),sender_id,recipient_id,intent,status,expires_at
            from partner_invitations where invitation_id=:old"""),
            {"new": new_id, "old": r},
        )
        conn.execute(
            text("update partnerships set invitation_id=:new where family_id=:f"),
            {"new": new_id, "f": x["family"]},
        )

    grow(status=403)
    r = str(new_id)
    assert not grow()["earned"]

    d, e, _ = pair(client, 8230)
    x, y = scope(d), scope(e)
    r = post(d, "questions", x)["relation"]
    day = "2099-10-10"
    answer(d, x, "私密")
    answer(e, y, "秘密")
    key = str(uuid4())
    wish(d, x, "add", 0)
    wish(d, x, "plan", 0)
    wish(e, y, "accept", 1)
    wish(d, x, "finish", 2)
    with ThreadPoolExecutor(2) as pool:
        list(pool.map(lambda args: grow(*args), [(d, x, "join", day), (e, y, "join", key)]))
    assert grow(d, x)["different"] and grow(e, y)["selected"] == key
    assert grow(d, x)["selected"] == day and not grow(e, y)["earned"]
    for _ in range(2):
        assert not grow(e, y, "leave", "", 2)["selected"]
    grow(e, y, "join", key, 0, status=409)
    assert grow(d, x, "leave", "", 2)["revision"] == 4
    with ThreadPoolExecutor(2) as pool:
        results = list(
            pool.map(lambda args: grow(*args), [(d, x, "join", day, 4), (e, y, "join", day, 4)])
        )
    result = grow(d, x)
    assert sum(item["earned"] for item in results) == 1
    assert result["earned"] and "密" not in str(result)
    grow(e, y, "leave", "", 2, status=409)
