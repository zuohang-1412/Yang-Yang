from concurrent.futures import ThreadPoolExecutor
from time import time
from uuid import uuid4

from sqlalchemy import select
from sqlalchemy.orm import Session

from yangyang.children.models import ChildOrigin, ParentLink
from yangyang.family.models import Family, Membership
from yangyang.identity.models import Account, Person

from .support import bearer
from .test_child_roles import actor_id
from .test_new_home import register


def test_parent_assistance(client, engine):
    from datetime import date

    mom, kid, other = users = [register(client, n) for n in range(9811, 9814)]
    with Session(engine) as db:
        people = [db.scalar(select(Person).filter_by(account_id=actor_id(db, u))) for u in users]
        f = Family()
        db.add(f)
        db.flush()
        family = str(f.family_id)
        members = [Membership(family_id=f.family_id, person_id=p.person_id) for p in people]
        db.add_all(members)
        db.flush()
        ref = str(members[1].member_ref)
        child = people[1].person_id
        db.add(
            ChildOrigin(
                child_id=child,
                created_by=people[0].account_id,
                birth_date=date(2000, 1, 1),
                transfer={"state": "done"},
            )
        )
        db.add(
            ParentLink(
                family_id=f.family_id, child_id=child, parent_id=people[0].person_id, role="mother"
            )
        )
        db.commit()

    def call(user, action="list", status=200, **data):
        r = client.post(
            "/v1/parent-assistance",
            headers=bearer(user),
            json=dict(family=family, action=action, **data),
        )
        assert r.status_code == status, r.text
        return r.json()

    health = {"owner": mom["profile"]["yangyangId"], "category": "体检"}

    def private(action, user, status, **fields):
        r = client.post(
            "/v1/health", headers=bearer(user), json=health | {"action": action} | fields
        )
        assert r.status_code == status
        return r.json()

    private("代记", mom, 200, requestId=str(uuid4()), value="虚构旧档")
    now = int(time())
    member_ref = ref
    ref = call(mom)["children"][0]["ref"]
    assert member_ref != ref
    invite = {
        "ref": str(uuid4()),
        "recipient": ref,
        "kind": "复诊",
        "place": "门诊大厅",
        "start": now - 10,
        "end": now + 600,
    }
    call(mom, "invite", 409, **dict(invite, recipient=member_ref))
    with Session(engine) as db:
        person = db.get(Person, child)
        original = person.account_id
        replacement = Account(public_id="YY3040000001", password_hash=b"fixture")
        db.add(replacement)
        db.flush()
        person.account_id = replacement.account_id
        db.commit()
        assert call(mom)["children"][0]["ref"] != ref
        call(mom, "invite", 409, **invite)
        person.account_id = original
        db.commit()
    call(other, "invite", 409, **invite)
    call(mom, "invite", 422, **invite, notes="私密")
    with ThreadPoolExecutor(2) as pool:
        results = list(pool.map(lambda _: call(mom, "invite", **invite), range(2)))
    assert all(len(x["items"]) == 1 for x in results)
    key = {"ref": invite["ref"]}
    assert call(other)["items"] == []
    call(other, "accept", 409, **key)
    call(mom, "accept", 409, **key)
    for _ in range(2):
        assert call(kid, "accept", **key)["items"][0]["state"] == "accepted"
    assert "虚构旧档" not in str(call(kid))
    for op in ("查看", "导出", "代记", "分享", "授权"):
        private(op, kid, 403)
    assert (
        client.post(
            "/v1/health/timeline",
            headers=bearer(kid),
            json={"owner": health["owner"], "target": ""},
        ).status_code
        == 403
    )
    with Session(engine) as db:
        origin = db.get(ChildOrigin, child)
        origin.birth_date = date.today()
        db.commit()
        assert not call(kid)["items"]
        origin.birth_date = date(2000, 1, 1)
        db.commit()
    assert not call(mom, "stop", **key)["items"]
    call(kid, "accept", 409, **key)
    private("查看", kid, 403)
    assert private("查看", mom, 200)["items"][0]["value"] == "虚构旧档"
    private("代记", mom, 200, requestId=str(uuid4()), value="本人仍可管理")
    assert call(mom)["children"][0]["ref"] == ref
    for kind, action in [("采购", "reject"), ("陪伴", "withdraw")]:
        invite.update(ref=str(uuid4()), kind=kind)
        call(mom, "invite", **invite)
        call(kid if action == "reject" else mom, action, ref=invite["ref"])
        assert not call(kid)["items"]
    invite.update(ref=str(uuid4()), start=int(time()) - 10, end=int(time()) + 2)
    call(mom, "invite", **invite)
    call(kid, "accept", ref=invite["ref"])
    pending = str(uuid4())
    call(mom, "invite", **(invite | {"ref": pending}))
    future = invite | {"ref": str(uuid4()), "start": now + 3600, "end": now + 7200}
    call(mom, "invite", **future)
    board = call(kid, "accept", ref=future["ref"])
    assert board["items"][-1]["start"] > board["now"]
    call(kid, "stop", ref=future["ref"])
    from time import sleep

    sleep(2)
    call(kid, "accept", 409, ref=pending)
    call(kid, "accept", 409, ref=invite["ref"])
    assert not call(kid)["items"]
    assert not call(mom)["items"]
