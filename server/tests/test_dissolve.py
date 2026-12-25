from concurrent.futures import ThreadPoolExecutor
from hashlib import sha256
from uuid import uuid4

from sqlalchemy import text

from .support import bearer
from .test_admin import change, lists
from .test_child_registration import pair, permit
from .test_families import ACCEPT, families, send
from .test_invitations import register
from .test_leave import end, preview
from .test_parent_invitations import post, setup

PLAN = "/v1/departures/preview"
COMMIT = "/v1/rosters"


def request_for(d):
    return {k: d[k] for k in ("familyId", "target", "rosterVersion")} | {"action": "dissolve"}


def solo(c, n):
    a, b, _ = pair(c, n)
    assert not preview(c, b)["canDissolve"]
    end(c, a)
    assert not preview(c, b)["canDissolve"]
    post(c, b, PLAN, request_for(preview(c, b)), 409)
    change(c, a, "leave", preview(c, a)["target"])
    d = preview(c, b)
    assert d["canDissolve"] and d["block"]
    return a, b, request_for(d)


def confirmed(c, b, body, content=""):
    plan = post(c, b, PLAN, body)
    proof = sha256((plan["stamp"] + content).encode()).hexdigest()
    return body | {"proof": int(proof[:15], 16) + 1}


def test_only_last_member_can_explicitly_dissolve(client, engine):
    a, b, body = solo(client, 9230)
    post(client, b, PLAN, body | {"action": "leave"}, 409)
    post(client, b, COMMIT, body | {"action": "leave"}, 409)
    post(client, b, COMMIT, body, 409)
    post(client, a, PLAN, body, 409)
    post(client, b, PLAN, body | {"target": str(uuid4())}, 409)
    post(client, b, PLAN, body | {"rosterVersion": 1}, 409)
    c = register(client, 9232)
    post(client, c, ACCEPT, send(client, b, c))
    other = families(client, c)[0]["familyId"]
    choice = confirmed(client, b, body)
    post(client, a, COMMIT, choice, 404)
    post(client, b, COMMIT, choice | {"proof": 1}, 409)
    assert len(families(client, b)) == 2
    post(client, b, COMMIT, choice)
    assert [h["familyId"] for h in lists(client, b)] == [other]
    assert [h["familyId"] for h in families(client, b)] == [other]
    post(client, b, COMMIT, choice, 404)
    with engine.begin() as db:
        assert not db.scalar(
            text("select count(*) from families where family_id=:id"), {"id": body["familyId"]}
        )


def test_old_confirmation_cannot_dissolve_changed_family(client, engine):
    _, b, body = solo(client, 9240)
    choice = confirmed(client, b, body)
    with engine.begin() as db:
        db.execute(
            text("update families set roster_version=roster_version+1 where family_id=:id"),
            {"id": body["familyId"]},
        )
    post(client, b, COMMIT, choice, 409)
    assert preview(client, b)["canDissolve"]


def test_dissolve_does_not_bypass_child_membership(client, engine):
    a, b, _ = setup(client, engine, 9250, combined=False)
    end(client, b)
    change(client, b, "leave", preview(client, b)["target"])
    d = preview(client, a)
    assert not d["canDissolve"]
    post(client, a, PLAN, request_for(d), 409)
    post(client, a, COMMIT, request_for(d), 409)
    assert families(client, a)[0]["children"]


def test_double_confirmation_preserves_consent_history(client, engine):
    _, b, body = solo(client, 9260)
    permit(engine, b, body)
    choice = confirmed(client, b, body)

    def submit(_):
        return client.post(COMMIT, headers=bearer(b), json=choice).status_code

    with ThreadPoolExecutor(2) as threads:
        assert sorted(threads.map(submit, range(2))) == [200, 404]
    assert not families(client, b)
    assert not lists(client, b)
    assert not client.get("/v1/departures", headers=bearer(b)).json()["items"]
    with engine.begin() as db:
        assert (
            db.scalar(
                text("select count(*) from child_registration_consents where family_id=:id"),
                {"id": body["familyId"]},
            )
            == 1
        )
        assert not db.scalar(
            text("select count(*) from memberships where family_id=:id"), {"id": body["familyId"]}
        )
