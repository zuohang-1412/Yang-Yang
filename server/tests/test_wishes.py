from concurrent.futures import ThreadPoolExecutor
from uuid import uuid4

import pytest
from sqlalchemy import text

from .conftest import isolated_database
from .support import bearer
from .test_child_registration import pair


@pytest.fixture
def engine():
    # Account numbers overlap parametrized home-join fixtures.
    with isolated_database() as db:
        yield db


def test_wishes(client, engine, monkeypatch):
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

    def act(user=a, scope=x, action="list", status=200, **kw):
        return post(
            user,
            "questions/wishes",
            scope | {"relation": r, "action": action, "ref": key} | kw,
            status,
        ).get("items")

    act(c, z, status=403)
    act(a, z, status=403)
    act(action="add", title="虚构踏青")
    act(action="add", title="虚构踏青")
    act(action="add", title="不同", status=409)
    act(action="finish", status=409)
    act(action="plan", day=day)
    assert not act()[0]["planned"]
    act(action="accept", revision=1, day=day, status=409)
    act(action="finish", revision=1, status=409)
    act(b, y, "cancel", revision=1)
    act(action="plan", day=day, revision=2)
    act(b, y, "accept", 409, revision=1, day=day)

    def confirm(_):
        res = client.post(
            "/v1/questions/wishes",
            headers=bearer(b),
            json=y | {"relation": r, "action": "accept", "day": day, "ref": key, "revision": 3},
        )
        return res.status_code

    with ThreadPoolExecutor(2) as pool:
        assert sorted(pool.map(confirm, range(2))) == [200, 409]
    assert confirm(0) == 409
    assert len(act()) == 1 and act()[0]["planned"] == day
    act(action="link", story=str(uuid4()), status=409)
    assert act(b, y, "finish", revision=4)[0]["done"] == day
    act(action="link", story=str(uuid4()), status=409)
    with engine.connect() as conn:
        assert "虚构踏青".encode() not in conn.scalar(text("select sealed from couple_wish"))
    import json

    story = str(uuid4())
    payload = json.dumps(
        {
            "author": a["profile"]["yangyangId"],
            "kind": "日记",
            "subject": "自己",
            "_privateDraft": None,
            "body": "我的秘密",
            "time": day + "T12:00:00+08:00",
        }
    )
    result = client.put(
        "/v1/me/records",
        headers=bearer(a),
        json={
            "importing": False,
            "items": [{"kind": "diary", "record": story, "version": 0, "payload": payload}],
        },
    )
    assert result.is_success, result.text[:100]
    act(b, y, "link", 409, story=story)
    assert act(action="link", story=story)[0]["story"] == story
    assert act(b, y)[0]["story"] == ""
    act(action="unlink", story=story, status=409)
    assert act(action="unlink", story=story, revision=1)[0]["story"] == ""
    act(action="link", story=story, revision=2)
    act(action="unlink", story=story, revision=1, status=409)
    for field in (
        {"memberKey": "proxy"},
        {"viewOnly": True},
        {"trashedAt": day},
        {"occurredAt": "2000-01-01"},
        {"author": "other"},
    ):
        with engine.begin() as conn:
            conn.execute(
                text("update private_records set payload=:v,version=version+1 where record=:id"),
                {"id": story, "v": json.dumps(json.loads(payload) | field)},
            )
        assert not act()[0]["story"]
        act(action="link", story=story, revision=3, status=409)
    stop = {"familyId": x["family"], "action": "stop", "rosterVersion": 1}
    post(a, "partnership", stop)
    act(b, y, status=403)
    with engine.connect() as conn:
        assert not conn.scalar(text("select count(*) from couple_wish"))
    post(b, "partnership", stop | {"action": "end", "rosterVersion": 2})
    p = {"relation": r}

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
            {"new": new_id, "old": p["relation"]},
        )
        conn.execute(
            text("update partnerships set invitation_id=:new where family_id=:f"),
            {"new": new_id, "f": x["family"]},
        )

    act(status=403)
    assert not act(relation=str(new_id))
