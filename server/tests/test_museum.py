import base64
import io
from uuid import UUID, uuid4

from sqlalchemy import select
from sqlalchemy.orm import Session

from yangyang.family.models import Family, Membership
from yangyang.identity.models import Person

from .support import bearer
from .test_child_roles import actor_id
from .test_new_home import register


def test_museum(client, engine, monkeypatch):
    editor, speaker, stranger = users = [register(client, n) for n in range(9911, 9914)]
    with Session(engine) as db:
        people = [db.scalar(select(Person).filter_by(account_id=actor_id(db, u))) for u in users]
        people[2].nickname = people[1].nickname
        other = Family()
        db.add(other)
        db.flush()
        other_id = str(other.family_id)
        db.add_all([Membership(family_id=other.family_id, person_id=p.person_id) for p in people])
        f = Family()
        db.add(f)
        db.flush()
        family = str(f.family_id)
        members = [Membership(family_id=f.family_id, person_id=p.person_id) for p in people]
        db.add_all(members)
        db.flush()
        recipient = str(members[1].member_ref)
        from datetime import date

        from yangyang.children.models import ChildOrigin, ParentLink

        db.add(
            ChildOrigin(
                child_id=people[1].person_id,
                created_by=people[0].account_id,
                birth_date=date(1990, 1, 1),
                transfer={"state": "done"},
            )
        )
        db.add(
            ParentLink(
                family_id=f.family_id,
                child_id=people[1].person_id,
                parent_id=people[0].person_id,
                role="mother",
            )
        )
        db.commit()

    ref = str(uuid4())

    def call(user, action="list", status=200, **kw):
        res = client.post(
            "/v1/museum",
            headers=bearer(user),
            json={"family": family, "action": action, "ref": ref, **kw},
        )
        assert res.status_code == status, res.status_code
        if status == 200:
            assert res.headers["cache-control"] == "no-store"
            return res.json()

    from PIL import Image

    buf = io.BytesIO()
    from PIL.PngImagePlugin import PngInfo

    info = PngInfo()
    info.add_text("location", "fictional-location")
    Image.new("RGB", (4, 4), "red").save(buf, "PNG", pnginfo=info)
    data = base64.b64encode(buf.getvalue()).decode()
    original = call(editor, "create", day="1990-01-01", title="火车", story="红色", photo=data)
    (peer,) = original["peers"]
    expected = peer["name"]

    def change(action, version):
        return call(editor, action, version=version, peer=peer["ref"], expected=expected)

    from hashlib import sha256
    from secrets import token_hex

    from yangyang.family.legacy_review import ReviewCase
    from yangyang.family.review_desk import FIELDS, decide, inspect_case

    story_ref, ref = ref, str(uuid4())
    call(editor, "create", day="1990-01-01", title="未来信 · 自写故事", story="红色", photo=data)
    call(editor, "dedicate", 403, version=1, peer=peer["ref"], expected=expected)
    call(speaker, "memorial", 403)
    monkeypatch.setenv("YY_REVIEW_DRILL", "1")
    assert not call(editor, "manage")["items"][-1]["privateLetter"]
    change("dedicate", 1)
    secret = token_hex(32)
    monkeypatch.setenv("YY_DRILL_DESK_HASH", sha256(secret.encode()).hexdigest())
    assert not call(speaker, "memorial")["items"]
    assert not call(speaker, "inbox")["items"]
    call(speaker, "read", 409, version=2)
    subject = next(
        p
        for p in client.post(
            "/v1/oral-history", headers=bearer(speaker), json={"family": family, "action": "list"}
        ).json()["peers"]
        if p["name"].startswith(editor["profile"]["nickname"] + " · ")
    )

    def intake(action, revision):
        r = client.post(
            "/v1/legacy-review",
            headers=bearer(speaker),
            json={
                "family": family,
                "subject": subject["ref"],
                "expected": subject["name"],
                "action": action,
                "revision": revision,
                "nonce": str(uuid4()),
            },
        )
        assert r.status_code == 200

    intake("apply", 0)
    intake("correct", 1)
    assert not call(speaker, "memorial")["items"]
    with Session(engine) as db:
        case = db.scalar(select(ReviewCase).filter_by(family=UUID(family))).ref
        snapshot = inspect_case(db, secret, case)
        decide(db, secret, case, snapshot["stamp"], dict.fromkeys(FIELDS, True), {})
    from yangyang.family.museum import review_memorial

    def verify(version, passed):
        with Session(engine) as db:
            review_memorial(
                db, secret, case, snapshot["stamp"], UUID(ref), version, death_verified=passed
            )

    assert not call(speaker, "memorial")["items"]
    verify(2, False)
    assert not call(speaker, "memorial")["items"]
    verify(2, True)
    assert call(speaker, "visit", version=2)["photo"]
    assert not call(speaker)["items"]
    assert not call(stranger, "memorial")["items"]
    call(speaker, "visit", 409, version=2, family=other_id)
    change("undedicate", 2)
    assert not call(speaker, "memorial")["items"]
    call(speaker, "visit", 409, version=3)
    change("dedicate", 3)
    assert not call(speaker, "memorial")["items"]
    verify(4, True)
    assert call(speaker, "memorial")["items"]
    intake("object", 3)
    assert not call(speaker, "memorial")["items"]
    board = call(editor, "clear_memorial", version=4)
    assert not any(i["hasMemorial"] for i in board["items"])
    call(editor, "delete", version=5)
    ref = story_ref
    change("share", 1)
    assert not call(speaker)["items"]
    assert call(speaker, "inbox")["items"]
    change("display", 2)
    assert call(speaker)["items"][0]["path"].startswith("妈妈 · ")
    assert call(speaker, family=other_id)["items"] == []
    call(speaker, "detail", 409, family=other_id, version=3)
    from yangyang.family.models import Membership as Member

    with Session(engine) as db:
        person = db.get(
            Person,
            db.scalar(select(Member.person_id).filter_by(member_ref=UUID(recipient))),
        )
        account = person.account_id
        person.account_id = None
        db.commit()
        call(speaker, "detail", 401, version=3)
        person.account_id = account
        db.commit()
    assert call(speaker)["items"][0]["title"] == "火车"
    assert not call(stranger)["items"]
    call(stranger, "detail", 409, version=3)
    call(speaker, "delete", 409, version=3)
    assert call(speaker, "detail", version=3)["photo"]
    change("include", 3)
    assert call(speaker)["items"][0]["event"]
    change("remove", 4)
    assert not call(speaker)["items"][0]["event"]
    change("revoke", 5)
    call(speaker, "detail", 409, version=3)
    change("share", 6)
    assert not call(speaker)["items"]
    change("display", 7)
    change("hide", 8)
    assert not call(speaker)["items"]
    call(speaker, "detail", 409, version=9)
    change("display", 9)
    with Session(engine) as db:
        from datetime import timedelta

        link = db.scalar(select(ParentLink).filter_by(family_id=UUID(family)))
        link.confirmed_at += timedelta(seconds=1)
        db.commit()
    assert not call(speaker)["items"]
    call(speaker, "detail", 409, version=10)
    call(editor, "share", 409, peer=peer["ref"], expected=expected, version=10)
    (peer,) = call(editor, "manage")["peers"]
    change("share", 10)
    change("display", 11)
    call(editor, "delete", version=12)
    ref = str(uuid4())
    import json
    from uuid import NAMESPACE_URL, uuid5

    from yangyang.family.models import ArchiveMark
    from yangyang.identity.records import PrivateRecord

    record = uuid4()
    with Session(engine) as db:
        owner = actor_id(db, editor)
        person = db.scalar(select(Person).filter_by(account_id=owner))
        story = uuid5(
            NAMESPACE_URL, f"yangyang/personal/{editor['profile']['yangyangId']}/{record}"
        )
        db.add(ArchiveMark(owner=person.person_id, story=story, archived=True, version=1))
        db.add(
            PrivateRecord(
                owner=owner,
                kind="diary",
                record=record,
                version=1,
                video="",
                payload=json.dumps({"subject": "自己", "body": "画展", "time": "2001-02-03"}),
            )
        )
        db.commit()
    (source,) = call(editor, "manage")["sources"]
    call(editor, "link", source=source["ref"])
    change("share", 1)
    assert not call(speaker)["items"]
    change("display", 2)
    assert call(speaker, "detail", version=3)["story"] == "画展"
    change("dedicate", 3)
    with Session(engine) as db:
        db.get(PrivateRecord, (owner, "diary", record)).version += 1
        db.commit()
    assert call(editor, "manage")["items"][0]["unavailable"]
    change("undedicate", 4)
    assert not call(editor, "manage")["items"]
    assert not call(speaker)["items"]
    call(speaker, "detail", 409, version=3)
    ref = str(uuid4())
    from yangyang.identity.personal_entries import PrivateLetter

    with Session(engine) as db:
        for number, state in enumerate(["sealed", "opened"], 1):
            db.add(
                PrivateLetter(
                    owner=owner,
                    letter=uuid4(),
                    number=number,
                    version=1,
                    body="给未来的我",
                    state=state,
                    day="2020-02-01",
                    opens_ms=1580515200000,
                )
            )
        db.commit()
    (letter,) = [x for x in call(editor, "manage")["sources"] if "未来信" in x["title"]]
    assert call(editor, "link", source=letter["ref"])["items"][0]["privateLetter"]
    call(editor, "dedicate", 409, peer=peer["ref"], expected=peer["name"], version=1)
    assert not call(speaker)["items"]
    change("share", 1)
    assert not call(speaker)["items"]
    change("display", 2)
    assert call(speaker, "detail", version=3)["story"] == "给未来的我"
    change("revoke", 3)
    call(speaker, "detail", 409, version=4)
    ref = str(uuid4())
    fields = {"day": "1982-01-02", "title": "站台", "story": "回家", "restoration": "修补折痕"}
    call(editor, "create", 409, **fields)
    call(editor, "create", photo=data, **fields)
    mine = call(editor, "original", version=1)
    assert mine["original"] == data and mine["restoration"] == "修补折痕"
    change("share", 1)
    assert not call(speaker)["items"]
    call(speaker, "original", 409, version=2)
    change("display", 2)
    shown = call(speaker, "detail", version=3)
    assert b"fictional-location" not in base64.b64decode(shown["photo"])
    assert "修复记录" in shown["items"][0]["contents"]
    assert shown["restoration"] == "修补折痕" and not shown["original"]
    assert not call(speaker)["restoration"]
    change("hide", 3)
    call(speaker, "detail", 409, version=4)
    assert not call(speaker)["items"]

    # Recreate a 0128 preview-only payload; never substitute it for an original.
    import hmac
    import os

    from cryptography.hazmat.primitives.ciphers.aead import AESGCM

    from yangyang.family.museum import Original

    with Session(engine) as db:
        r = db.get(Original, (UUID(family), UUID(ref)))
        cipher = AESGCM(hmac.digest(client.app.state.key, b"museum-v1", "sha256"))
        aad = r.family.bytes + r.ref.bytes + r.author.bytes + r.owner.bytes
        nonce = os.urandom(12)
        old = {k: fields[k] for k in ("title", "day", "story")}
        old["photo"] = shown["photo"]
        r.payload = nonce + cipher.encrypt(nonce, json.dumps(old).encode(), aad)
        db.commit()
    old = call(editor, "original", version=4)
    assert old["photo"] and not old["original"] and not old["restoration"]


def test_direct_elder_without_intermediate_or_other_family(client, engine):
    from datetime import UTC, datetime, timedelta

    from yangyang.children.models import ParentLink
    from yangyang.family.elder_models import ElderInvitation, ElderLink

    elder, _hidden, viewer = users = [register(client, n) for n in range(9914, 9917)]
    with Session(engine) as db:
        people = [db.scalar(select(Person).filter_by(account_id=actor_id(db, u))) for u in users]
        f = Family()
        db.add(f)
        db.flush()
        family = str(f.family_id)
        db.add_all([Membership(family_id=f.family_id, person_id=p.person_id) for p in people])
        db.flush()
        now = datetime.now(UTC)
        invite = ElderInvitation(
            family_id=f.family_id,
            child_id=people[2].person_id,
            sender_id=people[1].account_id,
            recipient_id=people[0].account_id,
            role="maternal_grandmother",
            request_id=uuid4(),
            status="accepted",
            created_at=now,
            expires_at=now + timedelta(days=1),
        )
        db.add(invite)
        db.flush()
        db.add(
            ElderLink(
                family_id=f.family_id,
                child_id=people[2].person_id,
                elder_id=people[0].person_id,
                invitation_id=invite.invitation_id,
            )
        )
        db.add(
            ParentLink(
                family_id=f.family_id,
                child_id=people[1].person_id,
                parent_id=people[0].person_id,
                role="mother",
            )
        )
        db.commit()

    def send(user, action, **kw):
        res = client.post(
            "/v1/museum", headers=bearer(user), json={"family": family, "action": action, **kw}
        )
        assert res.status_code == 200
        return res.json()

    for year in [1995, 1970]:
        ref = str(uuid4())
        board = send(
            elder, "create", ref=ref, title=str(year), day=f"{year}-05-01", story="我的童年"
        )
        (peer,) = board["peers"]
        for version, action in enumerate(["share", "display", "include"], 1):
            send(elder, action, ref=ref, version=version, peer=peer["ref"], expected=peer["name"])
    board = send(viewer, "list")
    assert [x["title"] for x in board["items"]] == ["1970", "1995"]
    assert all(x["path"].startswith("祖辈 · ") and x["event"] for x in board["items"])
    assert "家人9915" not in str(board)
    assert not board["peers"] and not board["photo"] and not board["story"]
