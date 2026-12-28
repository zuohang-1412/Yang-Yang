from concurrent.futures import ThreadPoolExecutor
from uuid import UUID, uuid4

import pytest
from sqlalchemy import text
from sqlalchemy.exc import IntegrityError

from .support import bearer
from .test_invitations import INVITES, inbox, invitation, register

FAMILIES = "/v1/families"
ACCEPT = f"{INVITES}/accept"


def families(client, user):
    reply = client.get(FAMILIES, headers=bearer(user))
    assert reply.status_code == 200
    return reply.json()["items"]


def send(client, sender, recipient):
    reply = client.post(INVITES, json=invitation(recipient), headers=bearer(sender))
    assert reply.status_code == 200
    return {"invitationId": reply.json()["invitationId"]}


def members(me, partner):
    return [
        {"profile": me["profile"], "relation": "me"},
        {"profile": partner["profile"], "relation": "partner"},
    ]


def test_only_recipient_can_create_family(client):
    a, b, stranger = [register(client, n) for n in (21, 22, 23)]
    body = send(client, a, b)
    assert client.get(FAMILIES).status_code == 401
    assert client.post(ACCEPT, json=body).status_code == 401
    for actor in (a, stranger):
        denied = client.post(ACCEPT, json=body, headers=bearer(actor))
        unknown = client.post(ACCEPT, json={"invitationId": str(uuid4())}, headers=bearer(actor))
        assert denied.status_code == unknown.status_code == 404
        assert denied.json() == unknown.json()
    assert families(client, a) == families(client, b) == []
    assert len(inbox(client, b)) == 1
    result = client.post(ACCEPT, json=body, headers=bearer(b))
    assert result.status_code == 200
    home = result.json()
    assert UUID(home["familyId"])
    assert home == {
        "familyId": home["familyId"],
        "name": "我们的小家",
        "members": members(b, a),
        "children": [],
        "rosterVersion": 1,
        "boundChildren": 0,
    }
    assert families(client, b) == [home]
    assert families(client, a) == [home | {"members": members(a, b)}]
    assert families(client, stranger) == []
    assert inbox(client, a) == inbox(client, b) == []
    assert client.post(ACCEPT, json=body, headers=bearer(a)).status_code == 404
    assert client.post(INVITES, json=invitation(b), headers=bearer(a)).status_code == 409
    assert client.post(INVITES, json=invitation(a), headers=bearer(b)).status_code == 409


def test_concurrent_accept_is_atomic_and_repeatable(client, engine):
    a, b = [register(client, n) for n in (24, 25)]
    body = send(client, a, b)

    def accept(_):
        reply = client.post(ACCEPT, json=body, headers=bearer(b))
        assert reply.status_code == 200
        return reply.json()

    with ThreadPoolExecutor(max_workers=4) as pool:
        results = list(pool.map(accept, range(4)))
    home = accept(None)
    assert results == [home] * 4
    assert len(families(client, a)) == len(families(client, b)) == 1
    with engine.connect() as conn:
        assert conn.execute(
            text("""SELECT i.status, count(m.person_id), count(distinct p.family_id)
                 FROM partner_invitations i JOIN partnerships p USING (invitation_id)
                 JOIN memberships m USING (family_id)
                 WHERE invitation_id = :id GROUP BY i.status"""),
            {"id": body["invitationId"]},
        ).one() == ("accepted", 2, 1)


def test_deactivated_sender_cannot_be_accepted(client, engine):
    a, b = [register(client, n) for n in (26, 27)]
    body = send(client, a, b)
    with engine.begin() as conn:
        conn.execute(
            text("UPDATE accounts SET active=false WHERE public_id=:id"),
            {"id": a["profile"]["yangyangId"]},
        )
    assert client.post(ACCEPT, json=body, headers=bearer(b)).status_code == 409
    assert families(client, b) == []


def test_failed_relationship_write_rolls_back_entire_acceptance(client, engine):
    a, b = [register(client, n) for n in (28, 29)]
    body = send(client, a, b)

    def counts():
        with engine.connect() as conn:
            return conn.execute(
                text("""SELECT (SELECT count(*) FROM families),
                               (SELECT count(*) FROM memberships),
                               (SELECT count(*) FROM partnerships)""")
            ).one()

    before = counts()
    with engine.begin() as conn:
        conn.execute(
            text(
                "ALTER TABLE partnerships ADD CONSTRAINT simulate_failure "
                "CHECK (invitation_id IS NULL) NOT VALID"
            )
        )
    try:
        with pytest.raises(IntegrityError, match="simulate_failure"):
            client.post(ACCEPT, json=body, headers=bearer(b))
    finally:
        with engine.begin() as conn:
            conn.execute(text("ALTER TABLE partnerships DROP CONSTRAINT simulate_failure"))
    assert counts() == before
    assert inbox(client, b)[0]["status"] == "pending"
    assert client.post(ACCEPT, json=body, headers=bearer(b)).status_code == 200
    assert counts() == (before[0] + 1, before[1] + 2, before[2] + 1)


def test_new_family_does_not_merge_existing_memberships(client, engine):
    sender, recipient, relative = [register(client, n) for n in (31, 32, 33)]
    previous = uuid4()
    with engine.begin() as conn:
        conn.execute(
            text("INSERT INTO families(family_id, name) VALUES (:id, '原家庭')"), {"id": previous}
        )
        conn.execute(
            text("""
            INSERT INTO memberships(family_id,person_id,manages_roster)
            SELECT :id,p.person_id,a.public_id=:relative FROM people p JOIN accounts a USING(account_id)
            WHERE a.public_id IN (:sender,:relative)
        """),
            {
                "id": previous,
                "sender": sender["profile"]["yangyangId"],
                "relative": relative["profile"]["yangyangId"],
            },
        )

    def original_roster():
        with engine.connect() as conn:
            return conn.execute(
                text("""
                SELECT person_id, manages_roster FROM memberships WHERE family_id=:id ORDER BY person_id
            """),
                {"id": previous},
            ).all()

    before = original_roster()
    assert len(before) == 2
    body = send(client, sender, recipient)
    home = client.post(ACCEPT, json=body, headers=bearer(recipient)).json()
    assert home["familyId"] != str(previous)
    assert home["members"] == members(recipient, sender)
    assert families(client, recipient) == [home]
    assert all(f["familyId"] != home["familyId"] for f in families(client, relative))
    assert original_roster() == before


def test_presets_are_visible_to_family_members_only(client):
    a, b, other = [register(client, n) for n in (3211, 3212, 3213)]
    endpoint = "/v1/me/family-avatar"
    assert client.put(endpoint, json={"avatar": "he"}).status_code == 401
    assert client.put(endpoint, headers=bearer(a), json={"avatar": "external"}).status_code == 422
    response = client.put(endpoint, headers=bearer(a), json={"avatar": "yuan"})
    assert response.status_code == 200
    assert response.json() == a["profile"] | {"avatar": "yuan"}
    assert families(client, other) == []
    assert (
        client.post(
            "/v1/partner-candidates",
            headers=bearer(other),
            json={"yangyangId": a["profile"]["yangyangId"]},
        ).json()
        == a["profile"]
    )

    body = send(client, a, b)
    assert client.post(ACCEPT, headers=bearer(b), json=body).status_code == 200
    assert families(client, b)[0]["members"] == [
        {"profile": b["profile"], "relation": "me"},
        {"profile": a["profile"], "relation": "partner", "avatar": "yuan"},
    ]
    assert families(client, a)[0]["members"][0]["avatar"] == "yuan"
    assert families(client, other) == []
