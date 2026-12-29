from concurrent.futures import ThreadPoolExecutor
from uuid import UUID

from fastapi.testclient import TestClient
from sqlalchemy import select
from sqlalchemy.orm import Session

from yangyang.family.models import Membership
from yangyang.main import create_app

from .conftest import isolated_database
from .support import bearer
from .test_admin import seed
from .test_parent_invitations import post


def test_board():
    with isolated_database() as engine, TestClient(create_app(engine=engine)) as client:
        check_board(client, engine)


def check_board(client, engine):
    a, b, x, _, z = seed(client, engine, 7190)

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
                "day": True,
                "first": 60,
                "second": 10,
                "guests": [{"ref": me(b)}],
            }
        ],
        "windows": [{"ref": me(x), "start": 1799999900000, "end": 1800000300000}],
    }

    def save(u, status=204):
        assert client.post("/v1/calendar/save", json=body, headers=bearer(u)).status_code == status

    item = body["events"][0]
    item.update(steps=[{"label": "带水", "done": True}], tag="出行", priority=2, stage=1)
    save(a)
    save(a)
    shared = read(b, "牙科")[0]["events"]
    assert len(shared) == 1 and shared[0]["steps"] == item["steps"]
    assert not read(x, "牙科")[0]["events"]
    item["stage"] = 2
    save(a, 409)
    body["revision"] = 1
    save(a)
    (card,) = read(b)[0]["events"]
    assert card["stage"] == 2 and card["thread"] == shared[0]["thread"]
    assert card["day"] and card["place"] == "门诊"
    assert [card["first"], card["second"]] == [60, 10]
    save(z, 404)
    body["revision"] = 2
    for field in ("steps", "tag", "priority", "stage"):
        del item[field]
    save(a)
    save(a)
    assert read(b)[0]["events"][0] == card
    body["revision"] = 3
    item.update(steps=[], tag="", priority=0, stage=0)
    save(a)
    (cleared,) = read(b)[0]["events"]
    assert not any(cleared[k] for k in ("steps", "tag", "priority", "stage"))
    body["revision"] = 4
    item["guests"] = []
    save(a)
    assert not read(b, "牙科")[0]["events"]

    # Simulate a stored pre-board document and an outstanding invitation.

    with Session(engine) as db:
        owner = db.scalar(select(Membership).where(Membership.member_ref == UUID(ref)))
        legacy = owner.calendar
        for k in ("steps", "tag", "priority", "stage"):
            del legacy["edit"]["events"][0][k]
        from sqlalchemy.orm.attributes import flag_modified

        flag_modified(owner, "calendar")
        db.commit()
    assert read(a)[0]["events"][0]["steps"] == []

    def invitations():
        return post(
            client, a, "/v1/calendar/invitations", {"owner": ref, "action": "read", "token": ""}
        )["cards"]

    pending = invitations()
    assert pending
    body["revision"] = 5
    item.update(tag="标签", stage=1)
    save(a)
    assert invitations() == pending

    def move(stage):
        with TestClient(client.app) as http:
            return http.post(
                "/v1/calendar/save",
                headers=bearer(a),
                json=body | {"revision": 6, "events": [item | {"stage": stage}]},
            ).status_code

    with ThreadPoolExecutor(2) as pool:
        assert sorted(pool.map(move, [0, 2])) == [204, 409]
    assert len(read(a)[0]["events"]) == 1
