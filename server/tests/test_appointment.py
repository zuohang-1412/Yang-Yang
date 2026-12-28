from concurrent.futures import ThreadPoolExecutor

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


def test_appointment(client, engine, monkeypatch):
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
    now = 1800000000
    monkeypatch.setattr("yangyang.family.questions.appointment_now", lambda: now)

    def act(action, rev, user=a, home=x, status=200, due=1800000060):
        return post(
            user,
            "questions/appointment",
            home | {"relation": r, "action": action, "revision": rev, "due": due, "kind": "meet"},
            status,
        )

    act("send", 0, c, z, 403)
    act("send", 0, a, y, 403)
    act("send", 0, status=409, due=now)
    assert act("send", 0)["mine"]
    act("send", 0, status=409)
    act("ring", 1, status=403)
    act("withdraw", 1, b, y, 403)
    assert act("read", 0, b, y)["mode"] == "pending"
    now += 60
    assert not act("claim", 1, b, y)["deliver"]
    with ThreadPoolExecutor(2) as pool:
        assert sum(pool.map(lambda _: act("claim", 1)["deliver"], range(2))) == 1
    act("ring", 1, b, y, 409)
    now += 61
    assert act("read", 0)["mode"] == "expired"
    act("send", 1, due=now + 60)
    act("ring", 2, b, y)
    act("mute", 3, b, y)
    act("ring", 3, b, y, 409)
    act("close", 4, b, y)
    act("ring", 5, b, y, 409)
    act("withdraw", 5)
    act("send", 6, due=now + 30)
    act("ring", 7, b, y)
    now += 30
    assert act("claim", 8, b, y)["deliver"]
    assert not act("claim", 8, b, y)["deliver"]
    post(b, "partnership", {"familyId": x["family"], "action": "stop", "rosterVersion": 1})
    act("read", 0, status=403)
    with engine.begin() as conn:
        assert not conn.scalar(text("select count(*) from appointment"))
