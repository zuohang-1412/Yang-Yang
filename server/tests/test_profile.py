from concurrent.futures import ThreadPoolExecutor
from uuid import UUID

from sqlalchemy import text

from .support import bearer, credentials
from .test_child_registration import pair
from .test_families import families
from .test_invitations import register


def test_profile(client):
    a, b, _ = pair(client, 9650)

    def post(path, data, user=a):
        return client.post("/v1/me/" + path, json=data, headers=bearer(user))

    assert post("nickname", {"nickname": " "}).status_code == 422
    assert (
        post("nickname", {"nickname": "甲", "publicId": b["profile"]["yangyangId"]}).status_code
        == 422
    )
    assert post("nickname", {"nickname": " 新禾 "}).json()["nickname"] == "新禾"
    before = families(client, a)
    login = credentials(9650)
    second = client.post("/v1/sessions", json=login).json()
    new = login | {"phone": credentials(9652)["phone"]}
    data = {"phone": new["phone"], "password": login["password"]}
    assert post("phone", data | {"phone": credentials(9651)["phone"]}).status_code == 409
    assert post("phone", data, b).status_code == 401
    assert post("phone", data | {"password": "wrong-password"}).status_code == 401
    assert post("phone", data).status_code == 200
    assert post("phone", data).status_code == 409
    assert client.get("/v1/me", headers=bearer(second)).status_code == 401
    assert client.post("/v1/sessions", json=login).status_code == 401
    other = client.post("/v1/registrations", json=login | {"nickname": "新人"}).json()
    assert other["created"] and not families(client, other)
    result = client.post("/v1/sessions", json=new).json()
    assert result["profile"] == dict(a["profile"], nickname="新禾")
    assert families(client, result) == before


PASSWORD = "/v1/me/password"


def test_change_password_preserves_self_and_revokes_other_sessions(client, engine):
    user, family, _ = pair(client, 9653)
    before = families(client, user)
    login = credentials(9653)
    headers = bearer(user)
    proof = {"password": login["password"]}
    new = " 新的测试密码-保留两端空格 "
    body = proof | {"newPassword": new}
    trusted = client.post("/v1/sessions", json=login).json()
    pending = client.post("/v1/sessions", json=login).json()
    here = client.get("/v1/devices", headers=bearer(trusted)).json()["here"]
    approval = proof | {"code": here["code"], "recover": False}
    assert client.post("/v1/devices", headers=headers, json=approval).status_code == 200
    preview = client.post("/v1/me/closure/preview", headers=headers, json=proof).json()

    # In-flight work on the other device must prevent a partial credentials change.
    with engine.begin() as connection:
        key = int.from_bytes(UUID(here["sessionId"]).bytes[:8], "big", signed=True)
        connection.execute(text("select pg_advisory_xact_lock_shared(:key)"), {"key": key})
        busy = client.post(PASSWORD, headers=headers, json=body)
        assert busy.status_code == 409 and busy.json() == {"code": "device_busy"}
        assert client.get("/v1/me", headers=bearer(pending)).status_code == 200

    response = client.post(PASSWORD, headers=headers, json=body)
    assert response.status_code == 200 and response.json() == user["profile"]
    assert response.headers["cache-control"] == "no-store"
    assert families(client, user) == before
    assert client.get("/v1/me", headers=bearer(family)).json() == family["profile"]
    board = client.get("/v1/devices", headers=headers).json()
    assert board["here"]["trusted"] and board["others"] == []
    for revoked in (trusted, pending):
        assert client.get("/v1/me", headers=bearer(revoked)).status_code == 401
        assert client.post(PASSWORD, headers=bearer(revoked), json=body).status_code == 401
    export = client.post(
        "/v1/me/closure/export", headers=headers, json={"ticket": preview["ticket"]}
    )
    assert export.status_code == 401 and export.json() == {"code": "code_expired"}
    assert client.post("/v1/sessions", json=login).status_code == 401
    assert client.post("/v1/sessions", json=login | {"password": new.strip()}).status_code == 401
    assert (
        client.post("/v1/sessions", json=login | {"password": new}).json()["profile"]
        == user["profile"]
    )


def test_change_password_checks_both_passwords_and_account(client):
    owner, other = register(client, 9655), register(client, 9656)
    login = credentials(9655)
    body = {"password": login["password"], "newPassword": "new-password"}
    headers = bearer(owner)
    assert client.post(PASSWORD, json=body).status_code == 401
    for invalid in (
        {"newPassword": body["newPassword"]},
        {"password": body["password"]},
        body | {"publicId": other["profile"]["yangyangId"]},
        body | {"newPassword": "123456789"},
        body | {"newPassword": "   123456789   "},
        body | {"newPassword": "a" * 129},
    ):
        result = client.post(PASSWORD, headers=headers, json=invalid)
        assert result.status_code == 422 and result.json() == {"code": "invalid_input"}
    same = client.post(PASSWORD, headers=headers, json=body | {"newPassword": body["password"]})
    assert same.status_code == 409 and same.json() == {"code": "password_unchanged"}
    wrong = client.post(PASSWORD, headers=bearer(other), json=body)
    assert wrong.status_code == 409 and wrong.json() == {"code": "verification_failed"}
    for account in (login, credentials(9656)):
        assert client.post("/v1/sessions", json=account).status_code == 200


def test_change_password_shares_login_throttle(client):
    headers = bearer(register(client, 9657))
    login = credentials(9657)
    body = {"password": login["password"], "newPassword": "new-password"}
    wrong = {"password": "incorrect-password"}
    for _ in range(4):
        assert client.post(PASSWORD, headers=headers, json=body | wrong).status_code == 409
    assert client.post("/v1/sessions", json=login | wrong).status_code == 401
    limited = client.post(PASSWORD, headers=headers, json=body)
    assert limited.status_code == 429 and limited.json() == {"code": "login_limited"}
    assert client.post("/v1/sessions", json=login).status_code == 429
    assert client.get("/v1/me", headers=headers).status_code == 200


def test_concurrent_password_changes_recheck_current_password(client):
    headers = bearer(register(client, 9658))
    login = credentials(9658)

    def change(password):
        body = {"password": login["password"], "newPassword": password}
        return client.post(PASSWORD, headers=headers, json=body).status_code

    choices = ["new-password-one", "new-password-two"]
    with ThreadPoolExecutor(max_workers=2) as pool:
        statuses = list(pool.map(change, choices))
    assert sorted(statuses) == [200, 409]
    winner = choices[statuses.index(200)]
    assert client.post("/v1/sessions", json=login | {"password": winner}).status_code == 200
