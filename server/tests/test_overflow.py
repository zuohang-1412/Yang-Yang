from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta
from uuid import uuid4

from alembic import command
from alembic.config import Config
from fastapi.testclient import TestClient
from sqlalchemy import text

from yangyang.identity import capacity
from yangyang.main import create_app

from .conftest import isolated_database
from .support import bearer, credentials
from .test_care_grants import bootstrap
from .test_leave import preview


def race(*jobs):
    with ThreadPoolExecutor(2) as threads:
        return list(threads.map(lambda f: f().status_code, jobs))


def test_overflow(monkeypatch):
    with isolated_database() as engine, TestClient(create_app(engine=engine)) as client:
        exercise(client, engine, monkeypatch)


def exercise(client, engine, monkeypatch):
    a, _, b = bootstrap(client, engine, 9680)
    now = capacity.clock()
    monkeypatch.setattr(capacity, "clock", lambda: now)

    def uid(u):
        return u["profile"]["yangyangId"]

    def post(u, path, **data):
        return client.post("/v1/" + path, headers=bearer(u), json=data)

    def quota(u, path="pool"):
        return client.get("/v1/me/quota/" + path, headers=bearer(u)).json()

    def slot(u, v, action, gb=0):
        row = next(s for s in quota(u)["slots"] if uid(v) in s["label"])
        return post(
            u,
            "me/quota/pool",
            owner=uid(u),
            key=row["key"],
            version=row["version"],
            action=action,
            gb=gb,
        )

    def cancel(u, term):
        return post(
            u,
            "me/quota/pool",
            owner=uid(u),
            key="term",
            version=term["version"],
            action="unsubscribe",
            gb=0,
        )

    def upload(u, i, value):
        return post(u, "me/quota/samples", sample=i, content=value)

    def review(u, action="view", version="", owner=None):
        return post(u, "me/quota/migration", owner=owner or uid(u), action=action, version=version)

    def buy(u, n):
        return post(
            u,
            "me/quota/capacity",
            owner=uid(u),
            receipt=str(uuid4()),
            number=n,
            extra=200,
            months=1,
            cents=900,
        ).json()

    end = datetime.fromisoformat(buy(a, 1)["expires"])
    assert slot(a, b, "offer", 3).is_success and slot(b, a, "accept").is_success
    assert cancel(a, quota(a)["terms"][0]).is_success
    for u in (a, b):
        assert upload(u, 1, "a" * 5000).json()["created"]
        assert upload(u, 2, "b" * 1000).json()["created"]
    # Round-trip the real cancelled order and live grant within this test schema.
    cfg = Config("alembic.ini")
    with engine.begin() as connection:
        cfg.attributes["connection"] = connection
        command.downgrade(cfg, "0071")
        command.upgrade(cfg, "0072")
        command.check(cfg)
    now = end - timedelta(microseconds=1)
    assert all(not review(u).json()["deadline"] for u in (a, b))
    now = end
    deadline = end + timedelta(days=90)
    versions = []
    for u in (a, b):
        silent = review(u).json()
        assert review(u, "ack", silent["version"]).status_code == 409
        first = review(u, "remind").json()
        assert len(first["alerts"]) == 1 and not first["notices"]
        assert first["days"] == 90 and datetime.fromisoformat(first["deadline"]) == deadline
        assert [x["sample"] for x in first["files"]] == [2]

        def ack(user=u, version=first["version"]):
            return review(user, "ack", version)

        assert sorted(race(ack, ack)) == [200, 409]
        v = review(u).json()["version"]
        assert review(u, "ack", v).status_code == 409
        versions.append(v)
    assert review(b, owner=uid(a)).status_code == 409
    untrusted = client.post("/v1/sessions", json=credentials(9680)).json()
    assert review(untrusted, owner=uid(a)).status_code == 409
    now = deadline - timedelta(days=1)
    for i, u in enumerate((a, b)):
        again = review(u, "remind").json()
        assert len(again["alerts"]) == 2
        assert review(u, "ack", versions[i]).status_code == 409
        result = review(u, "ack", again["version"]).json()
        assert result["days"] == 1 and len(result["notices"]) == 2
        versions[i] = result["version"]
    now = deadline - timedelta(microseconds=1)
    assert review(b, "hold", versions[1]).status_code == 409
    assert review(b).json()["days"] == 1
    now = deadline
    assert review(a).json()["ready"]
    assert review(b, "hold", versions[1]).status_code == 409
    versions = [review(u).json()["version"] for u in (a, b)]
    prev = preview(client, b)
    args = {k: prev[k] for k in ("familyId", "target", "rosterVersion")} | {"action": "leave"}

    def plan():
        return post(b, "departures/preview", **args).json()

    before = plan()

    def hold():
        return review(b, "hold", versions[1])

    assert sorted(race(hold, hold)) == [200, 409]
    assert quota(b, "usage")["usedBytes"] == 5000
    after = plan()
    assert before["stamp"] != after["stamp"] and len(after["files"]) == 2 and after["used"] == 5000
    assert post(b, "me/quota/export", sample=2).json()["content"] == "b" * 1000
    assert upload(b, 2, "b" * 1000).status_code == 409
    assert review(b, "restore", review(b).json()["version"]).status_code == 409
    with engine.begin() as con:
        con.execute(
            text(
                "UPDATE cloud_samples SET content=repeat('x',1000) WHERE sample=2 AND owner=(SELECT account_id FROM accounts WHERE public_id=:id)"
            ),
            {"id": uid(a)},
        )
    assert review(a, "hold", versions[0]).status_code == 409
    changed = review(a).json()
    assert not changed["ready"] and not changed["notices"]
    assert review(a, "hold", changed["version"]).status_code == 409
    # Renewal while over quota must invalidate the expired window even before quarantine.
    later = datetime.fromisoformat(buy(a, 2)["expires"])
    assert not review(a).json()["deadline"]
    assert review(a, "hold", versions[0]).status_code == 409
    renewed = datetime.fromisoformat(buy(b, 1)["expires"])
    assert hold().status_code == 409
    assert review(b, "restore", review(b).json()["version"]).is_success
    assert quota(b, "usage")["usedBytes"] == 6000
    assert later == renewed
    now = renewed
    assert review(a).json()["days"] == 90 and not review(a).json()["alerts"]
    fresh = review(b).json()
    assert fresh["days"] == 90 and fresh["notices"] == []
    now += timedelta(days=91)
    assert review(b, "hold", fresh["version"]).status_code == 409
    expired = review(b, "remind").json()
    assert not expired["ready"] and not expired["notices"]
    assert review(b, "hold", expired["version"]).status_code == 409
    assert quota(b, "usage")["usedBytes"] == 6000
    # Unprovable provenance: keep export access without manufacturing a deadline.
    with engine.begin() as con:
        con.execute(text("UPDATE accounts SET migration='{}' WHERE public_id=:id"), {"id": uid(b)})
    unknown = review(b, "remind").json()
    assert not unknown["deadline"] and not unknown["ready"] and not unknown["alerts"]
    assert unknown["excess"] == 1000 and unknown["files"][0]["sample"] == 2
    assert review(b, "hold", unknown["version"]).status_code == 409
    assert post(b, "me/quota/export", sample=2).json()["content"] == "b" * 1000
    assert (
        client.post(
            "/v1/me/quota/migration", json={"owner": uid(a), "action": "view", "version": ""}
        ).status_code
        == 401
    )
