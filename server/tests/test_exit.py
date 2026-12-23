from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta
from hashlib import sha256
from uuid import uuid4

from yangyang.identity import capacity

from .support import bearer
from .test_care_grants import bootstrap
from .test_leave import preview


def race(*jobs):
    with ThreadPoolExecutor(2) as threads:
        return list(threads.map(lambda f: f().status_code, jobs))


def test_exit(client, engine, monkeypatch):
    a, _, b = bootstrap(client, engine, 9670)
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

    order = post(
        a,
        "me/quota/capacity",
        owner=uid(a),
        receipt=str(uuid4()),
        number=1,
        extra=200,
        months=1,
        cents=900,
    ).json()
    old = quota(a)["terms"][0]
    assert upload(a, 1, "a" * 6000).json()["created"]
    assert cancel(a, old).status_code == 409
    term = quota(a)["terms"][0]
    assert term["over"] == 1000 and cancel(b, term).status_code == 409
    assert race(lambda: cancel(a, term), lambda: cancel(a, term)) == [200, 200]
    assert quota(a)["terms"][0]["cancelled"]
    assert slot(a, b, "offer", 2).is_success and slot(b, a, "accept").is_success
    secret = "b" * 6000
    assert upload(b, 2, secret).json()["created"]
    d = preview(client, b)
    body = {k: d[k] for k in ("familyId", "target", "rosterVersion")} | {"action": "leave"}

    def plan(content):
        p = post(b, "departures/preview", **body).json()
        proof = int(sha256((p["stamp"] + content).encode()).hexdigest()[:15], 16) + 1
        return p, lambda: post(b, "rosters", **body, proof=proof)

    p, leave = plan(secret)
    assert (p["before"], p["after"]) == (7000, 5000)
    assert post(a, "departures/preview", **body).status_code == 409
    assert post(b, "rosters", **body).status_code == 409
    assert upload(b, 3, "c").json()["created"]
    assert leave().status_code == 409
    _, leave = plan(secret + "c")
    assert slot(a, b, "revoke").is_success
    assert leave().status_code == 409
    p, leave = plan(secret + "c")
    assert p["before"] == 5000
    codes = race(leave, lambda: post(a, "rosters", **(body | {"action": "remove"})))
    assert sorted(codes) in ([200, 404], [200, 409])
    assert leave().status_code in (404, 409)
    assert post(b, "me/quota/export", sample=2).json()["content"] == secret
    assert post(a, "me/quota/export", sample=2).status_code == 404
    now = datetime.fromisoformat(order["expires"]) - timedelta(microseconds=1)
    assert quota(a, "usage")["limitBytes"] == 205000
    now += timedelta(microseconds=1)
    assert quota(a, "usage")["limitBytes"] == 5000
    assert datetime.fromisoformat(quota(a, "capacity")["graceEnd"]) == now + timedelta(days=90)
    assert cancel(a, term).status_code == 409


def test_exit_races_upload(client, engine):
    _, _, user = bootstrap(client, engine, 9680)
    d = preview(client, user)
    body = {k: d[k] for k in ("familyId", "target", "rosterVersion")} | {"action": "leave"}

    def post(path, **data):
        return client.post("/v1/" + path, headers=bearer(user), json=data)

    def confirm(content):
        plan = post("departures/preview", **body).json()
        digest = sha256((plan["stamp"] + content).encode()).hexdigest()
        return lambda: post("rosters", **body, proof=int(digest[:15], 16) + 1)

    assert post("me/quota/samples", sample=1, content="one").json()["created"]
    first = confirm("one")
    assert confirm("bad")().status_code == 409
    status, uploaded = race(first, lambda: post("me/quota/samples", sample=2, content="two"))
    assert uploaded == 200
    if status == 409:
        # Upload committed first. Only a new manifest may be confirmed.
        retry = confirm("onetwo")
        assert sorted(race(retry, retry)) == [200, 404]
    else:
        assert status == 200
    assert first().status_code == 404
    assert post("me/quota/export", sample=2).json()["content"] == "two"
