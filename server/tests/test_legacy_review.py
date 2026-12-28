from uuid import uuid4

import pytest

from .conftest import isolated_database
from .support import bearer
from .test_care_grants import bootstrap


@pytest.fixture(scope="module")
def engine():
    with isolated_database() as db:
        yield db


def test_review(client, engine, monkeypatch):
    a, b, _ = bootstrap(client, engine, 9867)
    home = client.get("/v1/rosters", headers=bearer(a)).json()["items"][0]
    family = home["familyId"]
    peer = next(
        p
        for p in client.post(
            "/v1/oral-history", headers=bearer(a), json={"family": family, "action": "list"}
        ).json()["peers"]
        if p["name"].startswith(b["profile"]["nickname"] + " · ")
    )
    nonce = str(uuid4())

    def call(action, revision=0, status=200, user=a, **extra):
        data = {
            "family": family,
            "subject": peer["ref"],
            "expected": peer["name"],
            "action": action,
            "revision": revision,
            "nonce": nonce,
        }
        r = client.post("/v1/legacy-review", headers=bearer(user), json=data | extra)
        assert r.status_code == status, r.status_code
        return r.json()

    call("apply", status=403)
    monkeypatch.setenv("YY_REVIEW_DRILL", "1")
    call("approve", status=422)
    call("missing", status=422)
    call("apply", status=409, user=b)
    first = call("apply")
    assert first == call("apply")
    assert first["state"] == "incomplete"
    call("correct", 1, nonce=str(uuid4()))
    call("object", 2, nonce=str(uuid4()))
    call("correct", 3, status=409, nonce=str(uuid4()))
    call("appeal", 3, nonce=str(uuid4()))
    call("apply", status=409)
    assert call("list")["state"] == "appealed"


def test_desk(client, engine, monkeypatch):
    import hashlib
    import secrets
    from concurrent.futures import ThreadPoolExecutor
    from datetime import UTC, datetime, timedelta

    from fastapi import HTTPException
    from sqlalchemy import select
    from sqlalchemy.orm import Session

    from yangyang.family.legacy_review import ReviewCase
    from yangyang.family.models import Family, Membership
    from yangyang.family.oral_history import OralHistory
    from yangyang.family.review_desk import FIELDS, ITEM_FIELDS, decide, inspect_case, unresolved
    from yangyang.identity.models import Person

    from .test_child_roles import actor_id
    from .test_new_home import register

    secret = secrets.token_hex(32)
    monkeypatch.setenv("YY_REVIEW_DRILL", "1")
    second = secrets.token_hex(32)
    monkeypatch.setenv(
        "YY_DRILL_DESK_HASH",
        ",".join(hashlib.sha256(v.encode()).hexdigest() for v in (secret, second)),
    )
    a, b, c = [register(client, n) for n in (9761, 9762, 9763)]
    homes = []
    with Session(engine) as db:
        ids = [actor_id(db, x) for x in (a, b, c)]
        for _ in range(2):
            f = Family()
            db.add(f)
            db.flush()
            pair = [
                Membership(
                    family_id=f.family_id,
                    person_id=db.scalar(select(Person.person_id).filter_by(account_id=k)),
                )
                for k in ids
            ]
            db.add_all(pair)
            db.flush()
            homes.append((f.family_id, *[m.member_ref for m in pair]))
        family, owner, target, _ = homes[1]
        clips = [uuid4(), uuid4()]
        for key, condition in zip(clips, ("review", "anniversary")):
            db.add(
                OralHistory(
                    ref=key,
                    family=family,
                    speaker=owner,
                    editor=target,
                    owner=ids[0],
                    organizer=ids[1],
                    state="saved",
                    revision=2,
                    transfer=False,
                    museum=False,
                    payload=b"fixture",
                    beneficiary=target,
                    beneficiary_account=ids[1],
                    requirement=condition,
                )
            )
        db.commit()

    def post(i, action, rev, user=b, status=200):
        family, owner, *_ = homes[i]
        r = client.post(
            "/v1/legacy-review",
            headers=bearer(user),
            json={
                "family": str(family),
                "subject": str(owner),
                "expected": a["profile"]["nickname"] + " · " + a["profile"]["yangyangId"],
                "action": action,
                "revision": rev,
                "nonce": str(uuid4()),
            },
        )
        if status:
            assert r.status_code == status
            return r.json()
        return r.status_code

    with ThreadPoolExecutor(2) as pool:
        assert sorted(pool.map(lambda _: post(0, "apply", 0, status=None), range(2))) == [200, 409]
    post(0, "object", 1)
    for u in (b, c):
        post(1, "apply", 0, u)
        assert post(1, "correct", 1, u) == {"state": "pending", "revision": 2}
    checks = dict.fromkeys(FIELDS, True)
    findings = {str(k): dict.fromkeys(ITEM_FIELDS, True) for k in clips}
    findings[str(clips[1])]["condition"] = False
    with Session(engine) as db:

        def case(i, account):
            return db.scalar(select(ReviewCase).filter_by(family=homes[i][0], account=ids[account]))

        first = case(0, 1)
        ref = case(1, 1).ref
        other = case(1, 2).ref
        with pytest.raises(PermissionError):
            inspect_case(db, "invalid", ref)

        def read(key):
            return inspect_case(db, secret, key)

        def save(key, snapshot, details):
            decide(db, secret, key, snapshot["stamp"], checks, details)

        first.history = [
            first.history[0] | {"at": (datetime.now(UTC) - timedelta(days=8)).isoformat()},
            first.history[1],
        ]
        db.commit()
        assert post(0, "list", 0)["state"] == "expired"
        post(0, "correct", 2, status=409)
        assert read(first.ref)["expired"]
        db.rollback()
        post(0, "apply", 2)
        held = read(ref)
        assert held["held"]
        save(ref, held, findings)
        assert not any(i["eligible"] for i in case(1, 1).history[-1]["items"])
        blank = read(other)
        assert not blank["items"] and not blank["held"]
        save(other, blank, {})
        assert post(1, "list", 0, c) == post(1, "list", 0, b)
        assert unresolved(first)
        save(first.ref, read(first.ref), {})
        assert unresolved(first)
        assert first.history[-1]["state"] == "supplement"
        db.rollback()
        post(0, "correct", 4)
        first_stamp = read(first.ref)["stamp"]
        decide(db, second, first.ref, first_stamp, checks, {})
        assert not unresolved(first)
        post(1, "appeal", 3)
        snap = read(ref)
        assert not snap["held"]
        db.rollback()
        with pytest.raises(HTTPException):
            save(ref, snap, {})
        db.rollback()
        with pytest.raises(PermissionError):
            save(ref, snap, findings)
        db.rollback()
        decide(db, second, ref, snap["stamp"], checks, findings)
        results = case(1, 1).history[-1]["items"]
        assert {i["condition"]: i["eligible"] for i in results} == {
            "review": True,
            "anniversary": False,
        }
        post(1, "appeal", 5)
        assert unresolved(case(1, 1))
        snap = read(ref)
        missing = findings | {str(clips[0]): findings[str(clips[0])] | {"original": False}}
        save(ref, snap, missing)
        assert not any(i["eligible"] for i in case(1, 1).history[-1]["items"])
        post(1, "appeal", 7)
        snap = read(ref)
        db.rollback()
        clip = db.get(OralHistory, (clips[0], family))
        clip.beneficiary = None
        clip.revision += 1
        db.commit()
        with pytest.raises(HTTPException):
            save(ref, snap, findings)
        db.rollback()
        p = db.scalar(select(Person).filter_by(account_id=ids[1]))
        p.account_id = None
        db.commit()
        with pytest.raises(HTTPException):
            read(ref)
        db.rollback()
        post(1, "list", 0, status=401)


def test_grant_changed(client, engine, monkeypatch):
    import hashlib
    import secrets

    from fastapi import HTTPException
    from sqlalchemy import select
    from sqlalchemy.orm import Session

    from yangyang.family.legacy_review import ReviewCase
    from yangyang.family.review_desk import FIELDS, ITEM_FIELDS, decide, inspect_case, unresolved

    secret = secrets.token_hex(32)
    monkeypatch.setenv("YY_REVIEW_DRILL", "1")
    monkeypatch.setenv("YY_DRILL_DESK_HASH", hashlib.sha256(secret.encode()).hexdigest())
    a, b, _ = bootstrap(client, engine, 9781)
    family = client.get("/v1/rosters", headers=bearer(a)).json()["items"][0]["familyId"]

    def post(user, path, **data):
        r = client.post("/v1/" + path, headers=bearer(user), json=dict(family=family, **data))
        assert r.status_code == 200
        return r.json()

    def peer(user, target):
        return next(
            p
            for p in post(user, "oral-history", action="list")["peers"]
            if p["name"].startswith(target["profile"]["nickname"] + " · ")
        )

    owner = peer(b, a)
    target = peer(a, b)
    base = {"recipient": target["ref"], "digest": "b" * 64}
    item = post(
        a,
        "gifts",
        **base,
        action="register",
        occurred="2025-01-01",
        kind="身高体重变化",
        subject=owner["ref"],
    )
    item = post(a, "gifts", **base, action="healthAllow", creator=owner["ref"], stamp=item["stamp"])
    post(
        a,
        "legacy",
        recipient=target["ref"],
        expected=target["name"],
        action="save",
        entries=[
            {
                "source": "gift",
                "digest": base["digest"],
                "stamp": item["stamp"],
                "condition": "review",
                "health": True,
            }
        ],
    )
    for i, op in enumerate(("apply", "correct")):
        post(
            b,
            "legacy-review",
            action=op,
            revision=i,
            expected=owner["name"],
            subject=owner["ref"],
            nonce=str(uuid4()),
        )
    with Session(engine) as db:
        ref = db.scalar(select(ReviewCase.ref).filter_by(family=family))
        before = inspect_case(db, secret, ref)
        assert before["items"][0][2]
        db.rollback()
        post(a, "gifts", **base, action="revoke", creator=owner["ref"], stamp=item["stamp"])
        findings = {base["digest"]: dict.fromkeys(ITEM_FIELDS, True)}
        checks = dict.fromkeys(FIELDS, True)
        with pytest.raises(HTTPException):
            decide(db, secret, ref, before["stamp"], checks, findings)
        db.rollback()
        after = inspect_case(db, secret, ref)
        assert not after["items"][0][2]
        decide(db, secret, ref, after["stamp"], checks | {"disputeCleared": False}, findings)
        assert unresolved(db.get(ReviewCase, ref))
