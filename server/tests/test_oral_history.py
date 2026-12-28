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


def test_oral_history(client, engine):
    editor, speaker, stranger = users = [register(client, n) for n in range(9831, 9834)]
    with Session(engine) as db:
        people = [db.scalar(select(Person).filter_by(account_id=actor_id(db, u))) for u in users]
        f = Family()
        db.add(f)
        db.flush()
        family = str(f.family_id)
        members = [Membership(family_id=f.family_id, person_id=p.person_id) for p in people]
        db.add_all(members)
        db.flush()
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
    call(speaker, "save", 409, **(clip | {"transcript": "家人9833也在场"}))
    call(speaker, "save", 409, **(clip | {"transcript": stranger["profile"]["yangyangId"]}))
    with ThreadPoolExecutor(2) as pool:
        assert all(len(x) == 1 for x in pool.map(lambda _: call(speaker, "save", **clip), range(2)))
    assert not call(stranger)
    call(editor, "preview", 409, selection=[{"ref": ref}])

    def museum(user, action, status=200, **kw):
        response = client.post(
            "/v1/museum", headers=bearer(user), json=dict(family=family, action=action, **kw)
        )
        assert response.status_code == status
        return response.json()

    assert not museum(speaker, "manage")["sources"]
    call(speaker, "museum")
    (source,) = museum(speaker, "manage")["sources"]
    assert not museum(editor, "manage")["sources"]
    entry = str(uuid4())
    museum(editor, "link", 409, ref=entry, source=source["ref"])
    museum(speaker, "link", ref=entry, source=source["ref"])
    assert museum(speaker, "original", ref=entry, version=1)["audio"] == clip["audio"]
    assert not museum(editor, "list")["items"]
    call(editor, "preview", 409, selection=[{"ref": ref}])
    call(editor, "allow", 409)
    call(speaker, "allow", revision=1)
    assert not museum(speaker, "manage")["items"]
    museum(speaker, "original", 409, ref=entry, version=1)
    call(stranger, "preview", 409, selection=[{"ref": ref}])
    assert call(editor, "preview", selection=[{"ref": ref}])[0]["audio"] == clip["audio"]
    call(speaker, "deny", revision=2)
    call(editor, "preview", 409, selection=[{"ref": ref}])
    call(editor, "delete", 409)
    call(editor, "cancel", 409)
    call(speaker, "allow", 409, revision=1)
    assert call(speaker, "play")[0]["audio"] == clip["audio"]
    first = ref
    ref = str(uuid4())
    call(editor, "invite", recipient=recipient)
    call(speaker, "save", **(clip | {"transcript": "第二段"}))
    call(speaker, "allow")
    call(editor, "preview", 409, selection=[{"ref": ref}, {"ref": first}])
    assert call(editor, "preview", selection=[{"ref": ref}])[0]["transcript"] == "第二段"
    call(speaker, "delete")
    ref = first
    call(speaker, "delete")
    assert not call(speaker)
    call(speaker, "save", 409, **clip)
    ref = str(uuid4())
    call(editor, "invite", recipient=recipient)
    call(speaker, "reject")
    call(speaker, "save", 409, **clip)
