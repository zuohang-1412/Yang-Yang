from concurrent.futures import ThreadPoolExecutor
from uuid import uuid4

from sqlalchemy import text

from .support import bearer, request_code

LOOKUP = "/v1/partner-candidates"
INVITES = "/v1/partner-invitations"


def register(client, n):
    body = request_code(client, n) | {"nickname": f"家人{n}"}
    response = client.post("/v1/sessions", json=body)
    assert response.status_code == 200
    return response.json()


def target(user):
    return {"yangyangId": user["profile"]["yangyangId"]}


def invitation(user):
    return {**target(user), "requestId": str(uuid4()), "intent": "new_family"}


def inbox(client, user):
    response = client.get(INVITES, headers=bearer(user))
    assert response.status_code == 200
    return response.json()["items"]


def test_exact_lookup_and_privacy(client):
    a, b, c = [register(client, n) for n in (11, 12, 13)]
    assert client.post(LOOKUP, json=target(b)).status_code == 401
    assert client.post(INVITES, json=invitation(b)).status_code == 401
    assert client.get(INVITES).status_code == 401
    for key in (str(uuid4()), "10000000012", "YY", b["profile"]["yangyangId"][:-1]):
        assert client.post(LOOKUP, json={"yangyangId": key}, headers=bearer(a)).status_code == 422
    response = client.post(LOOKUP, json=target(b), headers=bearer(a))
    assert response.json() == b["profile"]
    assert inbox(client, a) == inbox(client, b) == []
    assert client.post(LOOKUP, json=target(a), headers=bearer(a)).status_code == 409
    assert client.post(INVITES, json=invitation(a), headers=bearer(a)).status_code == 409
    body = invitation(b)
    sent = client.post(INVITES, json=body, headers=bearer(a))
    assert sent.status_code == 200
    item = sent.json()
    assert item == {
        "invitationId": item["invitationId"],
        "expiresAt": item["expiresAt"],
        "intent": "new_family",
        "direction": "sent",
        "partner": b["profile"],
        "status": "pending",
    }
    assert inbox(client, a) == [item]
    assert inbox(client, b) == [item | {"direction": "received", "partner": a["profile"]}]
    assert not inbox(client, c)
    assert client.post(INVITES, json=body, headers=bearer(a)).json() == item
    assert client.post(INVITES, json=body | target(c), headers=bearer(a)).status_code == 409
    assert client.post(INVITES, json=invitation(b), headers=bearer(a)).status_code == 409
    assert not inbox(client, c)


def test_simultaneous_crossed_invitations(client):
    a, b = [register(client, n) for n in (14, 15)]

    def submit(pair):
        actor, recipient = pair
        return client.post(INVITES, json=invitation(recipient), headers=bearer(actor))

    with ThreadPoolExecutor(max_workers=2) as pool:
        results = list(pool.map(submit, [(a, b), (b, a)]))
    assert all(r.status_code == 200 for r in results)
    assert len({r.json()["invitationId"] for r in results}) == 1
    assert {r.json()["direction"] for r in results} == {"sent", "received"}
    assert len(inbox(client, a)) == len(inbox(client, b)) == 1
    assert inbox(client, a)[0]["status"] == "pending"


def test_recheck_before_sending(client, engine):
    a, b = [register(client, n) for n in (16, 17)]
    assert client.post(LOOKUP, json=target(b), headers=bearer(a)).status_code == 200
    with engine.begin() as conn:
        conn.execute(
            text("UPDATE accounts SET active=false WHERE public_id=:id"),
            {"id": b["profile"]["yangyangId"]},
        )
    assert client.post(INVITES, json=invitation(b), headers=bearer(a)).status_code == 404
    assert inbox(client, a) == []
