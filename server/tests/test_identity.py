from concurrent.futures import ThreadPoolExecutor

import pytest
from sqlalchemy import text

from yangyang.main import create_app

from .support import bearer, request_code


def test_registration_and_returning_on_another_device(client, engine):
    body = request_code(client, 1)
    result = client.post("/v1/sessions", json=body)
    assert result.status_code == 200
    first = result.json()
    assert set(first) == {"token", "profile", "created"}
    assert first["created"] is True
    assert set(first["profile"]) == {"nickname", "yangyangId"}
    assert first["profile"]["yangyangId"].startswith("YY")
    assert first["profile"]["nickname"] == "小禾"
    assert client.post("/v1/sessions", json=body).status_code == 401
    assert client.get("/v1/me").status_code == 401
    assert client.get("/v1/me", headers=bearer(first)).json() == first["profile"]
    with engine.begin() as conn:
        original = conn.scalar(
            text(
                "SELECT person_id FROM people JOIN accounts USING (account_id) WHERE public_id=:id"
            ),
            {"id": first["profile"]["yangyangId"]},
        )
        assert original is not None and str(original) not in result.text
        conn.execute(
            text("UPDATE sms_challenges SET retry_at=now() WHERE challenge_id=:id"),
            {"id": body["challengeId"]},
        )
    retry = request_code(client, 1) | {"nickname": "不能覆盖", "device": "android"}
    second = client.post("/v1/sessions", json=retry).json()
    assert second["created"] is False and second["profile"] == first["profile"]
    assert second["token"] != first["token"]
    with engine.connect() as conn:
        assert (
            conn.scalar(
                text(
                    "SELECT person_id FROM people JOIN accounts USING (account_id) WHERE public_id=:id"
                ),
                {"id": second["profile"]["yangyangId"]},
            )
            == original
        )
    assert client.delete("/v1/session", headers=bearer(first)).status_code == 204
    assert client.get("/v1/me", headers=bearer(first)).status_code == 401
    assert client.get("/v1/me", headers=bearer(second)).status_code == 200


def test_resend_and_expiry(client, engine):
    first = request_code(client, 2)
    assert client.post("/v1/challenges", json={"phone": "10000000002"}).status_code == 429
    with engine.begin() as conn:
        conn.execute(
            text("UPDATE sms_challenges SET retry_at=now() WHERE challenge_id=:id"),
            {"id": first["challengeId"]},
        )
    second = request_code(client, 2)
    assert client.post("/v1/sessions", json=first).status_code == 401
    with engine.begin() as conn:
        conn.execute(
            text("UPDATE sms_challenges SET expires_at=now() WHERE challenge_id=:id"),
            {"id": second["challengeId"]},
        )
    assert client.post("/v1/sessions", json=second).status_code == 401


def test_invalid_attempt_limit_and_missing_nickname(client):
    valid = request_code(client, 3)
    assert client.post("/v1/sessions", json=valid | {"nickname": " "}).status_code == 422
    bad = valid | {"code": "000000" if valid["code"] != "000000" else "111111"}
    for _ in range(5):
        assert client.post("/v1/sessions", json=bad).status_code == 401
    assert client.post("/v1/sessions", json=valid).status_code == 401


def test_concurrent_verify_consumes_once(client):
    body = request_code(client, 4)
    with ThreadPoolExecutor(max_workers=4) as pool:
        codes = list(
            pool.map(lambda _: client.post("/v1/sessions", json=body).status_code, range(4))
        )
    assert sorted(codes) == [200, 401, 401, 401]


def test_no_echo_and_authentication_boundary(client):
    for phone in ["bad", "10000000000 ", "19900000000"]:
        result = client.post("/v1/challenges", json={"phone": phone})
        assert result.status_code == 422 and phone not in result.text
    assert client.get("/v1/me", headers={"Authorization": "Bearer invalid"}).status_code == 401
    assert client.get("/v1/people").status_code == 404


@pytest.mark.parametrize("name,value", [("YY_ENV", "production"), ("YY_ENV", ""), ("YY_SMS", "")])
def test_mock_disabled_by_default_and_in_production(monkeypatch, name, value):
    monkeypatch.setenv(name, value)
    with pytest.raises(RuntimeError):
        create_app()


def test_simultaneous_send_only_returns_one_challenge(client):
    def request(_):
        return client.post("/v1/challenges", json={"phone": "10000000005"})

    with ThreadPoolExecutor(max_workers=4) as pool:
        responses = list(pool.map(request, range(4)))
    assert sorted(r.status_code for r in responses) == [200, 429, 429, 429]
    for response in responses:
        assert response.headers["Cache-Control"] == "no-store"
        if response.status_code == 429:
            assert set(response.json()) == {"code"}


def test_sessions_isolated_and_expired(client, engine):
    a = client.post("/v1/sessions", json=request_code(client, 6)).json()
    b = client.post("/v1/sessions", json=request_code(client, 7) | {"nickname": "阿远"}).json()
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


def test_new_user_can_retry_with_nickname_without_new_code(client):
    body = request_code(client, 8)
    response = client.post("/v1/sessions", json=body | {"nickname": ""})
    assert response.status_code == 422 and response.json() == {"code": "nickname_required"}
    assert client.post("/v1/sessions", json=body).json()["created"] is True


def test_recovery(client, engine):
    from mock_review import approve

    original = request_code(client, 8151)
    old = client.post("/v1/sessions", json=original).json()
    uid = old["profile"]["yangyangId"]
    base = {"publicId": uid, "device": "android", "confirmed": True}
    review = base | {"receipt": approve(client.app, uid, "android")}
    assert client.post("/v1/recover/review", json=review | {"device": "ios"}).status_code == 401
    other = request_code(client, 8152)
    assert (
        client.post(
            "/v1/recover/phone",
            json=base | {"challengeId": other["challengeId"], "code": other["code"]},
        ).status_code
        == 401
    )
    with engine.begin() as conn:
        conn.execute(
            text("UPDATE sms_challenges SET retry_at=now() WHERE challenge_id=:id"),
            {"id": original["challengeId"]},
        )
    sms = request_code(client, 8151)
    phone = base | {"challengeId": sms["challengeId"], "code": sms["code"]}
    assert client.post("/v1/recover/phone", json=phone | {"confirmed": False}).status_code == 401
    assert client.get("/v1/me", headers=bearer(old)).status_code == 200
    new = client.post("/v1/recover/phone", json=phone).json()
    assert new["profile"] == old["profile"]
    assert client.get("/v1/me", headers=bearer(old)).status_code == 401
    assert client.post("/v1/recover/phone", json=phone).status_code == 401
    assert client.post("/v1/recover/review", json=review).status_code == 401
    review.update(receipt=approve(client.app, uid, "android"))
    with ThreadPoolExecutor(max_workers=2) as pool:
        responses = list(
            pool.map(lambda _: client.post("/v1/recover/review", json=review), range(2))
        )
    assert sorted(r.status_code for r in responses) == [200, 401]
    result = next(r.json() for r in responses if r.status_code == 200)
    assert result["profile"] == old["profile"]
    assert client.get("/v1/me", headers=bearer(new)).status_code == 401
    assert client.post("/v1/recover/review", json=review).status_code == 401
