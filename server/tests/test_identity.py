from concurrent.futures import ThreadPoolExecutor

import pytest
from sqlalchemy import text

from yangyang.main import create_app

from .support import bearer, credentials


def test_sessions_isolated_and_expired(client, engine):
    a = client.post("/v1/registrations", json=credentials(6) | {"nickname": "小禾"}).json()
    b = client.post("/v1/registrations", json=credentials(7) | {"nickname": "阿远"}).json()
    assert a["profile"]["yangyangId"] != b["profile"]["yangyangId"]
    assert (
        client.get(
            "/v1/me", headers=bearer(a), params={"accountId": b["profile"]["yangyangId"]}
        ).json()
        == a["profile"]
    )
    with engine.begin() as conn:
        conn.execute(
            text(
                "UPDATE device_sessions SET expires_at=now() WHERE account_id=(SELECT account_id FROM accounts WHERE public_id=:id)"
            ),
            {"id": a["profile"]["yangyangId"]},
        )
    assert client.get("/v1/me", headers=bearer(a)).status_code == 401
    assert client.get("/v1/me", headers=bearer(b)).json() == b["profile"]
    with engine.begin() as conn:
        conn.execute(
            text("UPDATE accounts SET active=false WHERE public_id=:id"),
            {"id": b["profile"]["yangyangId"]},
        )
    assert client.get("/v1/me", headers=bearer(b)).status_code == 401


def test_register_login_logout_and_duplicate(client, engine):
    body = credentials(1)
    assert client.post("/v1/sessions", json=body).status_code == 401
    first = client.post("/v1/registrations", json=body | {"nickname": " 小禾 "})
    assert first.status_code == 200, first.text
    assert first.headers["cache-control"] == "no-store"
    assert body["phone"] not in first.text and body["password"] not in first.text
    a = first.json()
    assert set(a) == {"token", "profile", "created"} and a["created"]
    assert set(a["profile"]) == {"nickname", "yangyangId"}
    assert a["profile"]["nickname"] == "小禾"
    attack = body | {"password": "other-password"}
    assert client.post("/v1/registrations", json=attack | {"nickname": "远"}).status_code == 409
    bad = client.post("/v1/sessions", json=attack)
    assert bad.status_code == 401 and bad.json() == {"code": "invalid_login"}
    assert client.post("/v1/sessions", json=body | {"nickname": "远"}).status_code == 422
    second = client.post("/v1/sessions", json=body | {"device": "android"}).json()
    assert not second["created"] and second["profile"] == a["profile"]
    assert second["token"] != a["token"]
    assert client.delete("/v1/session", headers=bearer(a)).status_code == 204
    assert client.get("/v1/me", headers=bearer(a)).status_code == 401
    assert client.get("/v1/me", headers=bearer(second)).json() == a["profile"]
    with engine.begin() as c:
        c.execute(
            text("update accounts set password_hash=null where public_id=:id"),
            {"id": a["profile"]["yangyangId"]},
        )
    assert client.get("/v1/me", headers=bearer(second)).status_code == 401
    assert client.post("/v1/sessions", json=body).status_code == 401
    assert client.post("/v1/registrations", json=body | {"nickname": "冒领"}).status_code == 409


def test_no_sms_or_review_session_paths(client):
    for path in [
        "challenges",
        "recover/phone",
        "recover/review",
        "me/challenge",
        "me/closure/code",
    ]:
        assert client.post("/v1/" + path, json={"phone": "10000000001"}).status_code == 404
    assert (
        client.post(
            "/v1/sessions",
            json={
                "challengeId": "00000000-0000-0000-0000-000000000000",
                "code": "123456",
                "nickname": "禾",
                "device": "ios",
            },
        ).status_code
        == 422
    )
    assert "developmentCode" not in client.get("/openapi.json").text


def test_bad_inputs_and_no_echo(client):
    body = credentials(2) | {"nickname": "禾"}
    for override in [
        {"phone": "10000000001"},
        {"phone": "123"},
        {"phone": "1391234567 "},
        {"password": "123456"},
        {"password": " " * 16},
        {"password": "a" * 129},
        {"nickname": " "},
        {"password": None},
    ]:
        r = client.post("/v1/registrations", json=body | override)
        assert r.status_code == 422 and set(r.json()) == {"code"}
    assert client.get("/v1/me", headers={"Authorization": "Bearer invalid"}).status_code == 401
    assert client.get("/v1/people").status_code == 404


def test_hash_salt_password_exact_and_throttle(client, engine):
    password = " 有空格的测试密码-两端保留 "
    for n in (3, 4):
        body = credentials(n) | {"password": password}
        assert client.post("/v1/registrations", json=body | {"nickname": "禾"}).status_code == 200
    with engine.begin() as c:
        stored = c.scalars(
            text("select password_hash from accounts where password_hash is not null")
        ).all()
        assert len(stored) >= 2 and len(set(stored)) == len(stored)
        assert all(password.encode() not in h for h in stored)
    for _ in range(5):
        assert (
            client.post("/v1/sessions", json=body | {"password": password.strip()}).status_code
            == 401
        )
    assert client.post("/v1/sessions", json=body).status_code == 429
    with engine.begin() as c:
        c.execute(text("update accounts set locked_until=now() where locked_until is not null"))
    assert client.post("/v1/sessions", json=body).status_code == 200


def test_concurrent_registration_creates_one_account(client):
    body = credentials(5) | {"nickname": "禾"}
    with ThreadPoolExecutor(max_workers=4) as pool:
        statuses = list(
            pool.map(lambda _: client.post("/v1/registrations", json=body).status_code, range(4))
        )
    assert sorted(statuses) == [200, 409, 409, 409]


@pytest.mark.parametrize("env", ["production", ""])
def test_local_only(monkeypatch, env):
    monkeypatch.setenv("YY_ENV", env)
    with pytest.raises(RuntimeError):
        create_app()
