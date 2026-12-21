from uuid import uuid4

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
