import base64
import io
import wave
from concurrent.futures import ThreadPoolExecutor
from uuid import uuid4

from sqlalchemy import select
from sqlalchemy.orm import Session

from yangyang.family.models import Family, Membership
from yangyang.identity.models import Person

from .support import bearer
from .test_child_roles import actor_id
from .test_new_home import register


def test_memorial(client, engine):
    editor, speaker, stranger = users = [register(client, n) for n in range(9861, 9864)]
    with Session(engine) as db:
        people = [db.scalar(select(Person).filter_by(account_id=actor_id(db, u))) for u in users]
        f = Family()
        db.add(f)
        db.flush()
        family = str(f.family_id)
        members = [Membership(family_id=f.family_id, person_id=p.person_id) for p in people]
        db.add_all(members)
        db.flush()
        editor_ref = str(members[0].member_ref)
        target = str(members[2].member_ref)
        recipient = str(members[1].member_ref)
        db.commit()

    ref = str(uuid4())

    def call(user, action="list", status=200, **data):
        r = client.post(
            "/v1/oral-history",
            headers=bearer(user),
            json=dict(family=family, action=action, ref=ref, **data),
        )
        assert r.status_code == status, r.status_code
        return r.json()["items"] if status == 200 else None

    buf = io.BytesIO()
    with wave.open(buf, "wb") as w:
        w.setparams((1, 2, 16000, 0, "NONE", ""))
        w.writeframes(bytes(3200))
    clip = {
        "audio": base64.b64encode(buf.getvalue()).decode(),
        "transcript": "第一次坐火车",
        "solo": True,
    }
    call(editor, "invite", recipient=recipient)
    call(editor, "save", 409, **clip)
    call(speaker, "save", 409, **(clip | {"solo": False}))
    call(speaker, "save", 409, **(clip | {"audio": clip["audio"] + "AAAA"}))
    call(speaker, "save", 409, **(clip | {"transcript": "家人9863也在场"}))
    call(speaker, "save", 409, **(clip | {"transcript": stranger["profile"]["yangyangId"]}))
    with ThreadPoolExecutor(2) as pool:
        assert all(len(x) == 1 for x in pool.map(lambda _: call(speaker, "save", **clip), range(2)))
    assert not call(stranger)
    call(editor, "preview", 409, selection=[{"ref": ref}])

    def peer_name(member):
        peers = client.post(
            "/v1/oral-history", headers=bearer(speaker), json={"family": family, "action": "list"}
        ).json()["peers"]
        return next(x["name"] for x in peers if x["ref"] == member)

    plan = {"recipient": target, "condition": "review", "expected": peer_name(target)}
    call(editor, "plan", 409, **plan)
    call(speaker, "plan", 409, recipient=recipient, condition="review")
    call(speaker, "plan", 409, recipient=target, condition="inactive")
    with ThreadPoolExecutor(2) as pool:

        def submit(_):
            return client.post(
                "/v1/oral-history",
                headers=bearer(speaker),
                json=dict(family=family, action="plan", ref=ref, **plan),
            ).status_code

        assert sorted(pool.map(submit, range(2))) == [200, 409]
    assert not call(stranger)
    assert not call(editor)[0]["planned"]
    assert call(speaker)[0]["planned"]
    call(editor, "withdraw", 409, revision=1)
    assert not call(speaker, "withdraw", revision=1)[0]["planned"]
    call(speaker, "plan", 409, **plan)
    call(speaker, "plan", revision=2, **plan)
    call(speaker, "withdraw", 409, revision=1)
    replacement = register(client, 9864)
    with Session(engine) as db:
        incoming = actor_id(db, replacement)
        db.scalar(select(Person).filter_by(account_id=incoming)).account_id = None
        db.flush()
        db.get(
            Person, db.scalar(select(Person.person_id).filter_by(account_id=actor_id(db, stranger)))
        ).account_id = incoming
        db.commit()
    assert not call(speaker)[0]["planned"]
    call(speaker, "withdraw", revision=3)
    call(speaker, "plan", 409, revision=4, **plan)
    plan["expected"] = call_name = peer_name(target)
    assert call(speaker, "plan", revision=4, **plan)[0]["planned"] == call_name
    assert not call(speaker, "delete")
    call(speaker, "plan", 409, revision=5, **plan)
    from yangyang.family.oral_history import OralHistory

    with Session(engine) as db:
        row = db.scalar(select(OralHistory).filter_by(ref=ref))
        assert row.beneficiary is row.beneficiary_account is row.requirement is None

    ref = str(uuid4())
    call(editor, "invite", recipient=recipient)
    call(speaker, "save", **clip)
    call(speaker, "plan", recipient=editor_ref, expected=peer_name(editor_ref), condition="review")
    with Session(engine) as db:
        db.delete(db.scalar(select(Membership).filter_by(member_ref=editor_ref)))
        db.commit()
    paused = call(speaker)[0]
    assert paused["condition"] == "paused" and not paused["transcript"]
    assert not call(replacement)
    call(speaker, "play", 409)
    assert not call(speaker, "withdraw", revision=1)
