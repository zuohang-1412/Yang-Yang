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
        db.rollback()
        body = {
            "family": str(family),
            "subject": str(owner),
            "expected": a["profile"]["nickname"] + " · " + a["profile"]["yangyangId"],
            "revision": 5,
        }

        def fetch(**extra):
            return client.post("/v1/legacy-copy", headers=bearer(b), json=body | extra)

        result = fetch()
        assert result.status_code == 200
        assert result.json()["items"][0]["missing"]
        assert len(result.json()["items"]) == 1
        assert fetch(item=str(clips[0])).status_code == 409
        assert fetch(item=str(clips[1])).status_code == 409
        post(0, "object", 6)
        assert fetch().status_code == 409
        save(first.ref, read(first.ref), {})
        # Resolving another case must not resurrect an old claim.
        assert fetch().status_code == 409
        post(1, "appeal", 5)
        assert fetch().status_code == 409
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
        assert fetch().status_code == 401


@pytest.mark.parametrize("kind,number", [("身高体重变化", 9781), ("家书", 9795)])
def test_grant_changed(client, engine, monkeypatch, kind, number):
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
    a, b, _ = bootstrap(client, engine, number)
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
    base = {"recipient": target["ref"], "digest": hashlib.sha256(kind.encode()).hexdigest()}
    item = post(
        a,
        "gifts",
        **base,
        action="register",
        occurred="2025-01-01",
        kind=kind,
        subject=owner["ref"] if kind != "家书" else "",
    )
    if kind == "家书":
        item = post(a, "gifts", **base, action="allow", creator=owner["ref"], stamp=item["stamp"])
        post(
            a,
            "gifts/invite",
            action="send",
            recipient=target["ref"],
            event="毕业",
            entries=[{"digest": base["digest"], "stamp": item["stamp"], "value": kind}],
        )
    else:
        item = post(
            a, "gifts", **base, action="healthAllow", creator=owner["ref"], stamp=item["stamp"]
        )
    post(
        a,
        "legacy",
        action="policy",
        recipient=target["ref"],
        expected=target["name"],
        policy="selected",
    )
    post(
        a,
        "legacy",
        recipient=target["ref"],
        expected=target["name"],
        action="save",
        revision=1,
        entries=[
            {
                "source": "gift",
                "digest": base["digest"],
                "stamp": item["stamp"],
                "condition": "review",
                "health": kind != "家书",
            },
            {"source": "diary", "condition": "review", "digest": "a" * 64},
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
        checks = dict.fromkeys(FIELDS, True)
        findings = {k: dict.fromkeys(ITEM_FIELDS, True) for k, *_ in before["items"]}
        decide(db, secret, ref, before["stamp"], checks, findings)
        who = {"subject": owner["ref"], "expected": owner["name"], "revision": 3}
        result = post(b, "legacy-copy", **who)
        assert len(result["items"]) == 2 and sum(e["missing"] for e in result["items"]) == (
            1 if kind == "家书" else 2
        )
        if kind == "家书":
            assert post(b, "legacy-copy", **who, item=base["digest"])["value"] == kind
        assert not result["value"] and "a" * 64 not in str(result)
        post(a, "gifts", **base, action="revoke", creator=owner["ref"], stamp=item["stamp"])
        assert (
            client.post(
                "/v1/legacy-copy", headers=bearer(b), json=dict(family=family, **who)
            ).status_code
            == 409
        )
        post(b, "legacy-review", **who, action="appeal", nonce=str(uuid4()))
        secret = secrets.token_hex(32)
        monkeypatch.setenv("YY_DRILL_DESK_HASH", hashlib.sha256(secret.encode()).hexdigest())
        checks = dict.fromkeys(FIELDS, True)
        with pytest.raises(HTTPException):
            decide(db, secret, ref, before["stamp"], checks, findings)
        db.rollback()
        after = inspect_case(db, secret, ref)
        assert not after["items"][0][2]
        decide(db, secret, ref, after["stamp"], checks | {"disputeCleared": False}, findings)
        assert unresolved(db.get(ReviewCase, ref))


def test_single_copy(client, engine, monkeypatch):
    import base64
    import hashlib
    import io
    import secrets
    import wave
    from concurrent.futures import ThreadPoolExecutor

    from sqlalchemy import select
    from sqlalchemy.orm import Session

    from yangyang.family.legacy_review import LegacyCopy, ReviewCase
    from yangyang.family.oral_history import OralHistory
    from yangyang.family.review_desk import FIELDS, ITEM_FIELDS, decide, inspect_case

    secret = secrets.token_hex(32)
    monkeypatch.setenv("YY_REVIEW_DRILL", "1")
    monkeypatch.setenv("YY_DRILL_DESK_HASH", hashlib.sha256(secret.encode()).hexdigest())
    a, b, _ = bootstrap(client, engine, 9791)
    family = client.get("/v1/rosters", headers=bearer(a)).json()["items"][0]["familyId"]

    def send(user, path, status=200, **data):
        r = client.post("/v1/" + path, headers=bearer(user), json=dict(family=family, **data))
        assert r.status_code == status
        return r.json()

    def peer(user, target):
        return next(
            p
            for p in send(user, "oral-history", action="list")["peers"]
            if p["name"].startswith(target["profile"]["nickname"] + " · ")
        )

    owner, target = peer(b, a), peer(a, b)
    ref = str(uuid4())
    buf = io.BytesIO()
    with wave.open(buf, "wb") as wav:
        wav.setparams((1, 2, 16000, 0, "NONE", ""))
        wav.writeframes(bytes(3200))
    audio = base64.b64encode(buf.getvalue()).decode()
    send(b, "oral-history", action="invite", recipient=owner["ref"], ref=ref)
    send(a, "oral-history", action="save", ref=ref, solo=True, audio=audio, transcript="我的故事")
    plan = {
        "action": "plan",
        "recipient": target["ref"],
        "expected": target["name"],
        "ref": ref,
        "condition": "review",
    }
    send(a, "oral-history", **plan)
    who = {"subject": owner["ref"], "expected": owner["name"]}

    def apply(op, v):
        send(b, "legacy-review", action=op, revision=v, nonce=str(uuid4()), **who)

    def claim(v=3, status=200):
        return send(b, "legacy-copy", status, revision=v, item=ref, **who)

    claim(0, 409)
    apply("apply", 0)
    claim(1, 409)
    apply("correct", 1)
    with Session(engine) as db:
        key = db.scalar(select(ReviewCase.ref).filter_by(family=family))

        def approve():
            snap = inspect_case(db, secret, key)
            decide(
                db,
                secret,
                key,
                snap["stamp"],
                dict.fromkeys(FIELDS, True),
                {ref: dict.fromkeys(ITEM_FIELDS, True)},
            )

        approve()
        with ThreadPoolExecutor(2) as pool:
            left, right = pool.map(lambda _: claim(), range(2))
        assert left == right == claim()
        assert left["value"] == audio and "我的故事" not in str(left)
        assert left["receipt"]
        assert send(b, "museum", action="memorial")["items"] == []
        entry = str(uuid4())
        board = send(
            a, "museum", action="create", ref=entry, title="纪念", story="故事", day="1999-01-01"
        )
        viewer = next(p for p in board["peers"] if p["name"] == target["name"])
        permission = {"ref": entry, "peer": viewer["ref"], "expected": viewer["name"]}
        send(a, "museum", action="dedicate", version=1, **permission)
        from uuid import UUID

        from yangyang.family.museum import review_memorial

        review_memorial(
            db,
            secret,
            key,
            db.get(ReviewCase, key).history[-1]["stamp"],
            UUID(entry),
            2,
            death_verified=True,
        )
        assert send(b, "museum", action="memorial")["items"][0]["title"] == "纪念"
        send(a, "museum", action="undedicate", version=2, **permission)
        assert send(b, "museum", action="memorial")["items"] == []
        assert claim() == left
        clip = db.scalar(select(OralHistory).filter_by(ref=ref))
        old = clip.payload
        clip.payload = b"changed"
        db.commit()
        claim(3, 409)
        clip.payload = old
        db.commit()
        send(a, "oral-history", action="withdraw", ref=ref, revision=1)
        claim(3, 409)
        send(a, "oral-history", revision=2, **plan)
        claim(3, 409)
        apply("object", 3)
        claim(4, 409)
        apply("appeal", 4)
        secret = secrets.token_hex(32)
        monkeypatch.setenv("YY_DRILL_DESK_HASH", hashlib.sha256(secret.encode()).hexdigest())
        approve()
        assert claim(6) == left
        from datetime import UTC, datetime, timedelta

        case = db.get(ReviewCase, key)
        case.history = [
            case.history[0] | {"at": (datetime.now(UTC) - timedelta(days=8)).isoformat()},
            *case.history[1:],
        ]
        db.commit()
        claim(6, 409)
        apply("apply", 6)
        apply("correct", 7)
        approve()
        assert claim(9) == left
        assert len(db.scalars(select(LegacyCopy).filter_by(item=ref)).all()) == 1
        # Even a newly reviewed, valid replacement must not rewrite the first copy.
        import hmac
        import json

        from cryptography.hazmat.primitives.ciphers.aead import AESGCM

        saved = db.scalar(select(LegacyCopy).filter_by(item=ref))
        original = saved.payload
        assert original != old and audio.encode() not in original
        cipher = AESGCM(hmac.digest(client.app.state.key, b"oral-history-v1", "sha256"))
        aad = b"".join(
            x.bytes
            for x in (clip.family, clip.ref, clip.speaker, clip.editor, clip.owner, clip.organizer)
        )
        values = json.loads(cipher.decrypt(old[:12], old[12:], aad))
        values["audio"] = base64.b64encode(buf.getvalue()[:-1] + b"x").decode()
        nonce = secrets.token_bytes(12)
        clip.payload = nonce + cipher.encrypt(nonce, json.dumps(values).encode(), aad)
        db.commit()
        claim(9, 409)
        apply("appeal", 9)
        secret = secrets.token_hex(32)
        monkeypatch.setenv("YY_DRILL_DESK_HASH", hashlib.sha256(secret.encode()).hexdigest())
        approve()
        claim(11, 409)
        db.refresh(saved)
        assert saved.payload == original and str(saved.receipt) == left["receipt"]
