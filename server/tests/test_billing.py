from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta
from uuid import uuid4

from sqlalchemy import select
from sqlalchemy.orm import Session

from yangyang.family.models import Family, Membership
from yangyang.identity import capacity
from yangyang.identity.models import Account, CapacityOrder, Person

from .support import bearer
from .test_invitations import register


def test_transfer(client, engine, monkeypatch):
    users = [register(client, i) for i in range(8971, 8974)]
    ids = [u["profile"]["yangyangId"] for u in users]
    a, b, c = range(3)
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

    real = capacity.clock()
    now = real - timedelta(days=40)
    monkeypatch.setattr(capacity, "clock", lambda: now)

    def buy(number, months):
        return {
            "owner": ids[a],
            "receipt": str(uuid4()),
            "number": number,
            "extra": 200,
            "months": months,
            "cents": 900 if months == 1 else 9000,
        }

    month = buy(1, 1)
    year = buy(2, 12)
    assert post(a, "capacity", **month).status_code == 200
    assert post(a, "capacity", **year).status_code == 409
    now += timedelta(days=32)
    with ThreadPoolExecutor(2) as threads:
        assert list(threads.map(lambda _: post(a, "capacity", **year).status_code, range(2))) == [
            200,
            200,
        ]
    assert post(a, "capacity", **month).status_code == 409
    assert get(a)["remaining"] == 200000

    def change(i, action, j=None):
        choices = get(i)["bills"]
        bill = next(v for v in choices if j is None or ids[j] in v["label"])
        return {
            "owner": ids[i],
            "action": action,
            "key": bill["key"],
            "version": bill["version"],
            "gb": 0,
        }

    def act(i, action, j=None):
        assert post(i, "pool", **change(i, action, j)).status_code == 200

    def leave():
        with Session(engine) as db:
            db.delete(db.get(Membership, (family, people[b])))
            db.commit()
            db.add(Membership(family_id=family, person_id=people[b]))
            db.commit()

    act(a, "propose", b)
    secret = "私人样本".ljust(5900, "z")
    assert post(a, "samples", sample=77, content=secret).json()["created"]
    assert post(b, "export", sample=77).status_code == 404
    old = change(b, "take")
    assert not get(c)["bills"]
    assert post(c, "pool", **(old | {"owner": ids[c]})).status_code == 409
    act(b, "refuse")
    assert not get(b)["bills"]
    act(a, "propose", b)
    assert post(b, "pool", **old).status_code == 409
    now += timedelta(days=1)
    assert not get(b)["bills"]
    assert get(a)["bills"][0]["payer"] == ids[a]
    act(a, "propose", b)
    act(b, "take")
    act(a, "cancel")
    act(a, "propose", b)
    take = change(b, "take")
    with ThreadPoolExecutor(2) as threads:
        assert sorted(threads.map(lambda _: post(b, "pool", **take).status_code, range(2))) == [
            200,
            409,
        ]
    bill = get(b)["bills"][0]
    assert bill["payer"] == ids[a] and bill["status"] == "scheduled"
    assert (bill["months"], bill["cents"]) == (12, 9000)
    now = datetime.fromisoformat(bill["effective"]) - timedelta(microseconds=1)
    assert get(a)["bills"][0]["payer"] == ids[a]
    now += timedelta(microseconds=1)
    assert post(b, "export", sample=77).status_code == 404
    assert post(a, "export", sample=77).json()["content"] == secret
    assert get(b, "usage")["limitBytes"] == 5000
    assert "私人样本" not in str(get(b))
    leave()
    for i in (a, b):
        assert get(i)["bills"][0]["payer"] == ids[b]
        assert not get(i)["slots"] or i == a
    assert post(b, "pool", **take).status_code == 409
    assert post(a, "pool", **change(a, "propose")).status_code == 409
    assert get(b, "capacity")["number"] == 0
    with Session(engine) as db:
        orders = db.scalars(
            select(CapacityOrder)
            .where(CapacityOrder.receipt.in_([month["receipt"], year["receipt"]]))
            .order_by(CapacityOrder.number)
        ).all()
        assert len(orders) == 2 and orders[0].owner == orders[1].owner
        assert orders[1].billing["accepted_at"]
    now = datetime.fromisoformat(bill["expires"])
    assert not get(b)["bills"] and get(a, "usage")["limitBytes"] == 5000
    # Next voluntary term. The database records a real loss before the simulated deadline.
    assert post(a, "capacity", **buy(3, 1)).status_code == 200
    act(a, "propose", b)
    act(b, "take")
    leave()
    now += timedelta(days=2)
    assert not get(b)["bills"] and get(a)["bills"][0]["payer"] == ids[a]
    # Eligibility may disappear and return with the same membership references.
    act(a, "propose", b)
    stale = change(b, "take")
    act(b, "take")
    with Session(engine) as db:
        target = db.scalar(select(Account).where(Account.public_id == ids[b]))
        target.active = False
        db.commit()
        target.active = True
        db.commit()
    now += timedelta(days=2)
    assert not get(b)["bills"]
    assert post(b, "pool", **stale).status_code == 409
    assert get(a)["bills"][0]["payer"] == ids[a]
