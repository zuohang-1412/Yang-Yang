from concurrent.futures import ThreadPoolExecutor
from datetime import timedelta
from uuid import uuid4

from sqlalchemy import select
from sqlalchemy.orm import Session

from yangyang.family.models import Family, Membership
from yangyang.identity import capacity
from yangyang.identity.models import Account, Person

from .support import bearer
from .test_invitations import register


def test_shared_pool(client, engine, monkeypatch):
    users = [register(client, i) for i in range(8931, 8935)]
    ids = [u["profile"]["yangyangId"] for u in users]
    a, b, c, x = range(4)
    with Session(engine) as db:
        home = Family()
        db.add(home)
        db.flush()
        people = [
            db.scalar(select(Person.person_id).join(Account).where(Account.public_id == i))
            for i in ids[:3]
        ]
        family = home.family_id
        db.add_all([Membership(family_id=family, person_id=p) for p in people])
        db.commit()

    url = "/v1/me/quota/"

    def get(i, path="pool"):
        return client.get(url + path, headers=bearer(users[i])).json()

    def post(i, path, **body):
        return client.post(url + path, headers=bearer(users[i]), json=body)

    def request(i, j, action, gb=0):
        slot = next(s for s in get(i)["slots"] if ids[j] in s["label"])
        return {
            "owner": ids[i],
            "key": slot["key"],
            "version": slot["version"],
            "action": action,
            "gb": gb,
        }

    def act(i, j, action, gb=0):
        assert post(i, "pool", **request(i, j, action, gb)).status_code == 200

    def upload(i, n, content):
        return post(i, "samples", sample=n, content=content).json()

    assert (
        post(
            a,
            "capacity",
            owner=ids[a],
            receipt=str(uuid4()),
            number=1,
            extra=200,
            months=1,
            cents=900,
        ).status_code
        == 200
    )
    assert all(get(i, "")["freeGb"] == 5 for i in (a, b, c))
    act(a, b, "offer", 2)
    stale = request(b, a, "accept")
    assert post(x, "pool", **(stale | {"owner": ids[x]})).status_code == 409
    assert post(b, "pool", **(stale | {"action": "offer", "gb": 200})).status_code == 409
    act(b, a, "decline")
    act(a, b, "offer", 2)
    assert post(b, "pool", **stale).status_code == 409
    act(b, a, "accept")
    secret = '{"filename":"hidden.jpg","thumbnail":"private-preview","body":"private-story"}'.ljust(
        5000
    )
    assert upload(b, 77, secret)["created"]

    def race(jobs):
        with ThreadPoolExecutor(2) as threads:
            return list(threads.map(lambda args: upload(*args), jobs))

    assert sum(r["created"] for r in race([(b, n, "x" * 2000) for n in (78, 79)])) == 1
    assert not upload(b, 77, secret)["created"]
    assert get(b)["personal"] == 5000 and get(b)["shared"] == 2000
    assert get(a)["remaining"] == 198000 and get(a, "usage")["limitBytes"] == 203000
    assert get(a, "usage")["files"] == []
    assert set(get(a)["slots"][0]) == {"key", "version", "label", "status", "gb", "used", "manager"}
    assert post(a, "export", sample=77).status_code == 404
    assert post(a, "export", sample=77, owner=ids[b]).status_code == 422
    act(a, b, "offer", 1)
    assert post(b, "export", sample=77).json()["content"] == secret
    with Session(engine) as db:
        second = Family()
        db.add(second)
        db.flush()
        outsider = db.scalar(
            select(Person.person_id).join(Account).where(Account.public_id == ids[x])
        )
        db.add_all(
            [Membership(family_id=second.family_id, person_id=p) for p in (people[b], outsider)]
        )
        db.commit()
    assert (
        post(
            x,
            "capacity",
            owner=ids[x],
            receipt=str(uuid4()),
            number=1,
            extra=200,
            months=1,
            cents=900,
        ).status_code
        == 200
    )
    act(x, b, "offer", 200)
    assert post(b, "pool", **request(b, x, "accept")).status_code == 409
    assert get(x)["remaining"] == 200000
    # An unrelated locked household must not stall A's uploads or reads.
    with ThreadPoolExecutor(1) as worker, Session(engine) as db:
        db.scalar(select(Membership).where(Membership.person_id == outsider).with_for_update())
        assert worker.submit(get, a).result(timeout=5)["remaining"] == 198000
    assert all(
        value not in str(get(a)) for value in ("hidden.jpg", "private-preview", "private-story")
    )
    assert (
        post(
            b,
            "capacity",
            owner=ids[b],
            receipt=str(uuid4()),
            number=1,
            extra=200,
            months=1,
            cents=900,
        ).status_code
        == 409
    )
    assert not upload(b, 80, "x")["accepted"]
    assert get(a)["remaining"] == 198000
    act(a, c, "offer", 200)
    act(c, a, "accept")
    for n in range(33):
        assert upload(a, n + 100, "z" * 6000)["created"]
    assert upload(c, 20, "y" * 5000)["created"]
    assert sum(r["accepted"] for r in race([(a, 1, "z" * 5000), (c, 2, "y" * 5000)])) == 1
    assert get(a)["remaining"] == 0
    act(b, a, "leave")
    assert get(b, "usage")["limitBytes"] == 5000 and get(a)["remaining"] == 2000
    act(a, b, "offer", 2)
    act(b, a, "accept")
    act(a, b, "revoke")
    assert not get(b)["enabled"]
    with Session(engine) as db:
        db.delete(db.get(Membership, (family, people[c])))
        db.commit()
        db.add(Membership(family_id=family, person_id=people[c]))
        db.commit()
    assert get(c, "usage")["limitBytes"] == 5000 and not get(c)["slots"]
    act(a, b, "offer", 2)
    act(b, a, "accept")
    later = capacity.clock() + timedelta(days=33)
    monkeypatch.setattr(capacity, "clock", lambda: later)
    assert all(get(i, "usage")["limitBytes"] == 5000 for i in (a, b, c))
    assert post(b, "export", sample=77).json()["content"] == secret
