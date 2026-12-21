from uuid import UUID, uuid4

from sqlalchemy import text

from .support import bearer, credentials
from .test_child_registration import pair
from .test_parent_invitations import home


def test_devices(client, engine):
    a, b, initial = pair(client, 8732)
    login = credentials(8732)
    new = client.post("/v1/sessions", json=login | {"device": "android"}).json()
    assert new["profile"] == a["profile"] and new["token"] != a["token"]
    url = "/v1/devices"

    def board(user):
        return client.get(url, headers=bearer(user)).json()

    def approve(user, status, **changes):
        result = client.post(url, headers=bearer(user), json=proof | changes)
        assert result.status_code == status

    target = board(new)["here"]
    assert board(a)["pending"] == [target] and board(b)["pending"] == []
    assert not board(new)["canRecover"]
    proof = {"password": login["password"], "code": target["code"], "recover": False}
    approve(new, 409)
    approve(new, 409, recover=True)
    approve(b, 409)
    approve(a, 409, password="wrong-password")
    assert board(new)["here"] == target
    assert client.get("/v1/life", headers=bearer(new)).status_code == 409
    stop = {"record": str(uuid4()), "author": a["profile"]["yangyangId"]}
    assert client.post("/v1/life/stop", headers=bearer(new), json=stop).status_code == 409
    approve(a, 200)
    approve(a, 409)
    assert client.get("/v1/life", headers=bearer(new)).status_code == 200
    assert home(client, new) == initial
    assert board(a)["pending"] == []
    client.delete("/v1/session", headers=bearer(a))
    third = client.post("/v1/sessions", json=login).json()
    with engine.begin() as conn:
        conn.execute(
            text(
                "update device_sessions set expires_at=now() where trusted and account_id=(select account_id from device_sessions where pair_code=:code)"
            ),
            {"code": board(third)["here"]["code"]},
        )
    assert board(third)["canRecover"]
    proof.update(code=board(third)["here"]["code"], recover=True)
    approve(third, 409, password="wrong-password")
    assert not board(third)["here"]["trusted"]
    approve(third, 200)
    assert board(third)["here"]["trusted"]


def test_revoke_device(client, engine):
    a, b, initial = pair(client, 8742)
    login = credentials(8742)
    old, other = [client.post("/v1/sessions", json=login).json() for _ in range(2)]
    url = "/v1/devices"

    def here(user):
        return client.get(url, headers=bearer(user)).json()["here"]

    proof = {"password": login["password"], "sessionId": here(old)["sessionId"]}

    def revoke(user, status, **changes):
        response = client.post(url + "/revoke", headers=bearer(user), json=proof | changes)
        assert response.status_code == status

    revoke(b, 409)
    revoke(other, 409)
    revoke(a, 409, sessionId=here(a)["sessionId"])
    revoke(a, 409, password="invalid-password")
    approval = {"password": login["password"], "code": here(old)["code"], "recover": False}
    assert client.post(url, headers=bearer(a), json=approval).status_code == 200
    assert client.get("/v1/life", headers=bearer(old)).status_code == 200
    queued = {"record": str(uuid4()), "author": a["profile"]["yangyangId"]}
    # Simulate a request that has passed authentication but has not committed.
    with engine.begin() as conn:
        key = int.from_bytes(UUID(proof["sessionId"]).bytes[:8], "big", signed=True)
        conn.execute(text("select pg_advisory_xact_lock_shared(:key)"), {"key": key})
        revoke(a, 409)
        assert here(old)["trusted"]
    revoke(a, 200)
    for path in ["/v1/me", url, "/v1/life", "/v1/families"]:
        assert client.get(path, headers=bearer(old)).status_code == 401
    assert client.post("/v1/life/stop", headers=bearer(old), json=queued).status_code == 401
    assert client.post(url, headers=bearer(old), json=approval).status_code == 401
    replacement = client.post("/v1/sessions", json=login).json()
    revoke(a, 409)
    assert not here(replacement)["trusted"]
    assert home(client, other) == home(client, a) == initial
    assert here(b)["trusted"]
    revoke(a, 200, sessionId=here(other)["sessionId"])
    assert client.get(url, headers=bearer(other)).status_code == 401
