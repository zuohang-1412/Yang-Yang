from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta
from threading import Barrier

import pytest
from sqlalchemy import text

from .support import bearer
from .test_families import ACCEPT, families, send
from .test_invitations import INVITES, inbox, invitation, register

DECLINE = f"{INVITES}/decline"
WITHDRAW = f"{INVITES}/withdraw"


def history(client, user):
    response = client.get(INVITES, headers=bearer(user))
    assert response.status_code == 200
    return response.json()["history"]


@pytest.mark.parametrize(
    ("action", "result", "n"), [(DECLINE, "declined", 41), (WITHDRAW, "withdrawn", 44)]
)
def test_final_decision_and_reinvite(client, action, result, n):
    a, b, third = [register(client, i) for i in range(n, n + 3)]
    actor, wrong = (b, a) if action == DECLINE else (a, b)
    request = invitation(b)
    sent = client.post(INVITES, json=request, headers=bearer(a)).json()
    body = {"invitationId": sent["invitationId"]}
    assert client.post(action, json=body).status_code == 401
    for user in (third, wrong):
        assert client.post(action, json=body, headers=bearer(user)).status_code == 404
    for _ in range(2):
        response = client.post(action, json=body, headers=bearer(actor))
        assert response.status_code == 200
        assert response.json()["status"] == result
    assert inbox(client, a) == inbox(client, b) == []
    assert history(client, a) == [sent | {"status": result}]
    assert history(client, b)[0]["status"] == result
    assert history(client, third) == []
    for path, user in [(ACCEPT, b), (WITHDRAW if actor == b else DECLINE, wrong)]:
        assert client.post(path, json=body, headers=bearer(user)).status_code == 409
    assert families(client, a) == families(client, b) == []
    assert client.post(INVITES, json=request, headers=bearer(a)).json()["status"] == result
    assert inbox(client, b) == []
    fresh = send(client, a, b)
    assert fresh != body
    assert client.post(ACCEPT, json=fresh, headers=bearer(b)).status_code == 200
    assert len(families(client, b)) == 1


def test_expiry_applies_to_reads_writes_and_reversed_resend(client, engine):
    a, b = [register(client, n) for n in (47, 48)]
    body = send(client, a, b)
    expires = datetime.fromisoformat(inbox(client, b)[0]["expiresAt"])
    assert expires.tzinfo is not None
    with engine.begin() as conn:
        delta = conn.scalar(
            text("SELECT expires_at - created_at FROM partner_invitations WHERE invitation_id=:id"),
            {"id": body["invitationId"]},
        )
        assert abs(delta - timedelta(days=7)) < timedelta(seconds=5)
        conn.execute(
            text(
                "UPDATE partner_invitations SET created_at=now()-interval '8 days',expires_at=now() WHERE invitation_id=:id"
            ),
            {"id": body["invitationId"]},
        )
    assert inbox(client, a) == inbox(client, b) == []
    assert history(client, b)[0]["status"] == "expired"
    for path, user in [(ACCEPT, b), (DECLINE, b), (WITHDRAW, a)]:
        response = client.post(path, json=body, headers=bearer(user))
        assert response.status_code == 409
        assert response.json()["code"] == "invitation_expired"
    assert families(client, b) == []
    fresh = send(client, b, a)
    assert fresh != body
    assert len(inbox(client, a)) == 1


def test_expired_pending_index_does_not_block_new_invite(client, engine):
    a, b = [register(client, n) for n in (49, 50)]
    body = send(client, a, b)
    with engine.begin() as conn:
        conn.execute(
            text(
                "UPDATE partner_invitations SET created_at=now()-interval '8 days',expires_at=now() WHERE invitation_id=:id"
            ),
            {"id": body["invitationId"]},
        )
    assert send(client, a, b) != body
    assert history(client, b)[0]["status"] == "expired"
    assert len(inbox(client, b)) == 1


@pytest.mark.parametrize("n", [51, 53, 55, 57])
def test_crossed_then_accept_and_withdraw_race(client, n):
    a, b = [register(client, i) for i in (n, n + 1)]
    gate = Barrier(2, timeout=5)

    def act(operation):
        path, user, payload = operation
        gate.wait()
        return client.post(path, json=payload, headers=bearer(user))

    with ThreadPoolExecutor(max_workers=2) as pool:
        first, second = pool.map(act, [(INVITES, a, invitation(b)), (INVITES, b, invitation(a))])
        assert first.status_code == second.status_code == 200
        x, y = first.json(), second.json()
        assert x["invitationId"] == y["invitationId"]
        assert {x["direction"], y["direction"]} == {"sent", "received"}
        sender, recipient = (a, b) if x["direction"] == "sent" else (b, a)
        body = {"invitationId": x["invitationId"]}
        accepted, withdrawn = pool.map(act, [(ACCEPT, recipient, body), (WITHDRAW, sender, body)])
    assert sorted((accepted.status_code, withdrawn.status_code)) == [200, 409]
    assert not inbox(client, a) and not inbox(client, b)
    for user in (a, b):
        homes = families(client, user)
        if accepted.status_code == 200:
            assert len(homes) == 1 and homes[0]["familyId"] == accepted.json()["familyId"]
            assert history(client, user)[0]["status"] == "accepted"
        else:
            assert homes == [] and history(client, user)[0]["status"] == "withdrawn"
    if withdrawn.status_code == 200:
        assert send(client, sender, recipient) != body
