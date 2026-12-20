from uuid import uuid4

from sqlalchemy import text

from .support import bearer
from .test_admin import change, lists
from .test_care_grants import GRANTS, SAMPLE, answer, bootstrap, request_for
from .test_child_registration import pair
from .test_elder_invitations import draft, respond, send_elder
from .test_families import families
from .test_parent_invitations import decide, home, joint, post


def preview(c, u):
    return c.get("/v1/departures", headers=bearer(u)).json()["items"][0]


def test_remove_care(client, engine):
    a, _, x = bootstrap(client, engine, 9150)
    g = answer(client, x, post(client, a, GRANTS, request_for(client, a, x)))
    sample = {"grantId": g["grantId"], "category": "sleep", "requestId": str(uuid4())}
    post(client, x, SAMPLE, sample)
    ref = preview(client, x)["target"]
    change(client, a, "remove", ref)
    respond(client, x, send_elder(client, a, draft(client, a, x)))
    assert preview(client, x)["target"] != ref
    assert not lists(client, x)
    assert client.post(
        SAMPLE, json=sample | {"requestId": str(uuid4())}, headers=bearer(x)
    ).status_code in (404, 409)
    with engine.begin() as conn:
        assert (
            conn.scalar(
                text(
                    "select count(*) from care_samples join care_grants using(grant_id) where status='revoked' and author_id=recipient_id and grant_id=:g"
                ),
                {"g": g["grantId"]},
            )
            == 1
        )


def end(c, a):
    h = home(c, a)
    post(
        c,
        a,
        "/v1/partnership",
        {"action": "end", "familyId": h["familyId"], "rosterVersion": h["rosterVersion"]},
    )


def test_leave(client):
    a, b, _ = pair(client, 9160)
    assert preview(client, a)["block"]
    end(client, a)
    change(client, a, "leave", preview(client, a)["target"])
    assert not families(client, a)
    assert len(home(client, b)["members"]) == 1


def test_protect(client, engine):
    a, b, r, _ = joint(client, engine, 9170, False)
    decide(client, b, r, "accept_joint")
    decide(client, a, r, "approve")
    end(client, a)
    for u in (a, b):
        card = client.get("/v1/growth", headers=bearer(u)).json()["items"][0]
        post(client, u, "/v1/growth", {"ticket": card["ticket"], "activity": "walk"})
        assert preview(client, u)["block"]
        change(client, u, "leave", preview(client, u)["target"], 409)


def test_delegate_leave(client, engine):
    from .test_admin import seed

    a, _, x, y, z = seed(client, engine, 9180)
    ref = preview(client, x)["target"]
    change(client, a, "assign", ref)
    pending = send_elder(client, x, draft(client, a, z))
    change(client, x, "leave", preview(client, y)["target"], 409, a)
    change(client, x, "leave", ref, owner=a)
    assert not lists(client, x)
    respond(client, z, pending, status=409)
    inbox = client.get("/v1/elder-invitations", headers=bearer(x)).json()["items"]
    assert inbox and all(not i["childName"] for i in inbox)
    respond(client, x, send_elder(client, a, draft(client, a, x)))
    assert not lists(client, x)


def test_only_one_home(client, engine):
    from .test_parent_invitations import setup

    a, _, x = bootstrap(client, engine, 9190)
    ref = preview(client, x)["target"]
    other, _, _ = setup(client, engine, 9195, combined=False)
    respond(client, x, send_elder(client, other, draft(client, other, x)))
    change(client, x, "leave", ref, owner=a)
    assert preview(client, x)["familyId"] == home(client, other)["familyId"]
    assert len(home(client, other)["members"]) == 3
    change(client, x, "leave", ref, 404, a)
