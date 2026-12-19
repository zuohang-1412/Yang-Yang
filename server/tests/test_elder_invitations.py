from concurrent.futures import ThreadPoolExecutor
from uuid import uuid4

import pytest
from sqlalchemy import text

from .support import bearer
from .test_child_registration import CREATE, context, form
from .test_child_roles import actor_id, roles
from .test_families import families
from .test_invitations import register
from .test_parent_invitations import home, post, public, setup

ELDERS = "/v1/elder-invitations"
LOOKUP = "/v1/elder-candidates"
DECIDE = ELDERS + "/decisions"
KINDS = [
    "maternal_grandmother",
    "maternal_grandfather",
    "paternal_grandfather",
    "paternal_grandmother",
]


def draft(client, sender, recipient, role=KINDS[0], index=0):
    family = home(client, sender)
    return context(family) | {
        "childRef": family["children"][index]["childRef"],
        "role": role,
        "yangyangId": public(recipient),
    }


def send_elder(client, sender, body, status=200):
    return post(client, sender, ELDERS, body | {"requestId": str(uuid4())}, status)


def respond(client, viewer, invite, decision="accept", status=200):
    return post(
        client,
        viewer,
        DECIDE,
        {"invitationId": invite["invitationId"], "decision": decision},
        status,
    )


def inbox(client, user):
    res = client.get(ELDERS, headers=bearer(user))
    assert res.status_code == 200
    return res.json()["items"]


def counts(engine, family):
    with engine.connect() as conn:
        return conn.execute(
            text("""SELECT count(*), count(p.account_id), count(*) FILTER(WHERE m.manages_roster)
            FROM memberships m JOIN people p USING(person_id) WHERE family_id=:id"""),
            {"id": family["familyId"]},
        ).one()


def test_four_recipients_each_get_only_their_own_invitation(client, engine):
    a, b, _ = setup(client, engine, 401, combined=False)
    relatives = [register(client, n) for n in range(403, 407)]
    initial = home(client, a)
    assert client.get(ELDERS).status_code == 401
    for role, person in zip(KINDS, relatives, strict=True):
        body = draft(client, a, person, role)
        assert post(client, a, LOOKUP, body) == person["profile"]
        request = body | {"requestId": str(uuid4())}
        with ThreadPoolExecutor(max_workers=2) as pool:
            results = list(
                pool.map(lambda _, data=request: post(client, a, ELDERS, data), range(2))
            )
        assert results[0] == results[1]
        item = results[0]
        assert item["status"] == "pending" and item["direction"] == "sent"
        assert item["other"] == person["profile"] and item["role"] == role
        assert inbox(client, person) == [item | {"other": a["profile"], "direction": "received"}]
        assert item["childName"] == "豆豆" and item["familyName"] == "我们的小家"
        assert set(item) == {
            "invitationId",
            "status",
            "direction",
            "other",
            "role",
            "childName",
            "familyName",
            "expiresAt",
        }
        assert not families(client, person) and not roles(client, person)
        respond(client, a, item, status=404)
        respond(client, b, item, status=404)
        send_elder(client, a, body, 409)
    assert len(inbox(client, a)) == 4 and not inbox(client, b)
    assert counts(engine, initial) == (3, 2, 2)
    respond(client, relatives[1], inbox(client, relatives[0])[0], status=404)
    assert counts(engine, initial) == (3, 2, 2)


def test_two_children_share_one_relative_membership_and_no_other_rights(client, engine):
    a, b, _ = setup(client, engine, 407, combined=False)
    grandma = register(client, 409)
    initial = home(client, a)
    post(client, a, CREATE, form(client, engine, a, initial) | {"nickname": "暖暖"})
    invites = [send_elder(client, a, draft(client, a, grandma, index=i)) for i in (0, 1)]
    assert {i["childName"] for i in invites} == {"豆豆", "暖暖"}
    with ThreadPoolExecutor(max_workers=4) as pool:
        results = list(pool.map(lambda i: respond(client, grandma, i), invites * 2))
    assert all(r["status"] == "accepted" for r in results)
    assert counts(engine, initial) == (5, 3, 2)
    assert not roles(client, grandma)
    assert len(home(client, b)["members"]) == 3
    assert len(home(client, b)["children"]) == 2
    with engine.connect() as conn:
        assert (
            conn.scalar(
                text("SELECT count(*) FROM elder_links WHERE family_id=:id"),
                {"id": initial["familyId"]},
            )
            == 2
        )
    send_elder(client, a, draft(client, a, grandma), 409)
    assert all(r["status"] == "accepted" for r in inbox(client, grandma))


def test_elder_invite_validates_roster_and_eligible_recipient(client, engine):
    a, b, _ = setup(client, engine, 410, combined=False)
    guest, other = register(client, 412), register(client, 413)
    body = draft(client, a, guest)
    for extra in (
        {"role": "admin"},
        {"yangyangId": "YY000"},
        {"childRef": "豆豆"},
        {"manage": True},
    ):
        post(client, a, LOOKUP, body | extra, 422)
        send_elder(client, a, body | extra, 422)
    for old in (a, b):
        send_elder(client, a, body | {"yangyangId": public(old)}, 409)
    send_elder(client, a, body | {"rosterVersion": 1}, 409)
    send_elder(client, other, body, 404)
    send_elder(client, a, body | {"childRef": str(uuid4())}, 404)
    post(client, other, LOOKUP, body, 404)
    assert not inbox(client, guest)
    req = body | {"requestId": str(uuid4())}
    item = post(client, a, ELDERS, req)
    post(client, a, ELDERS, req | {"role": KINDS[1]}, 409)
    post(client, a, ELDERS, req | {"yangyangId": public(other)}, 409)
    with engine.begin() as conn:
        conn.execute(
            text("""UPDATE memberships SET manages_roster=false
            WHERE person_id=(SELECT person_id FROM people WHERE account_id=:a)"""),
            {"a": actor_id(conn, a)},
        )
    respond(client, guest, item, status=409)
    assert not families(client, guest)
    assert counts(engine, home(client, a)) == (3, 2, 1)


@pytest.mark.parametrize("state,n", [("withdraw", 414), ("decline", 417), ("expire", 420)])
def test_closed_elder_invite_does_not_add_a_member(client, engine, state, n):
    a, b, _ = setup(client, engine, n, combined=False)
    guest = register(client, n + 2)
    body = draft(client, a, guest)
    item = send_elder(client, a, body)
    if state == "expire":
        with engine.begin() as conn:
            conn.execute(
                text("UPDATE elder_invitations SET expires_at=now() WHERE invitation_id=:i"),
                {"i": item["invitationId"]},
            )
        assert inbox(client, guest)[0]["status"] == "expired"
    else:
        user, wrong = (a, guest) if state == "withdraw" else (guest, a)
        respond(client, wrong, item, state, 404)
        result = respond(client, user, item, state)
        assert respond(client, user, item, state) == result
    respond(client, guest, item, status=409)
    assert counts(engine, home(client, b)) == (3, 2, 2)
    assert not families(client, guest)
    closed = inbox(client, guest)[0]
    assert not closed["childName"] and not closed["familyName"]
    assert send_elder(client, a, body)["invitationId"] != item["invitationId"]


def test_accepted_elder_cannot_be_mistaken_for_partner_or_manage_roster(client, engine):
    from .test_parent_invitations import COMBINED, payload
    from .test_parent_invitations import INVITE as PARENT

    a, _b, _ = setup(client, engine, 423, combined=False)
    grandma = register(client, 425)
    third = register(client, 426)
    item = send_elder(client, a, draft(client, a, grandma))
    respond(client, grandma, item)
    fresh = home(client, a)
    assert fresh["members"][-1] == {"profile": grandma["profile"], "relation": "elder"}
    post(client, a, PARENT, payload(client, a, grandma), 404)
    post(
        client, a, COMBINED, form(client, engine, a, fresh) | {"recipientId": public(grandma)}, 404
    )
    post(client, grandma, LOOKUP, draft(client, a, third), 404)
    send_elder(client, grandma, draft(client, a, third), 404)
    assert not roles(client, grandma)
    assert counts(engine, fresh) == (4, 3, 2)


def test_acceptance_and_withdrawal_serialize_for_grandparent(client, engine):
    a, b, _ = setup(client, engine, 427, combined=False)
    guest = register(client, 429)
    invitation = send_elder(client, a, draft(client, a, guest))

    def action(actor, decision):
        return client.post(
            DECIDE,
            json={"invitationId": invitation["invitationId"], "decision": decision},
            headers=bearer(actor),
        )

    with ThreadPoolExecutor(max_workers=2) as pool:
        replies = list(pool.map(action, (a, guest), ("withdraw", "accept")))
    assert sorted(r.status_code for r in replies) == [200, 409]
    assert inbox(client, a)[0]["status"] == inbox(client, guest)[0]["status"]
    joined = int(replies[1].status_code == 200)
    assert counts(engine, home(client, b)) == (3 + joined, 2 + joined, 2)
