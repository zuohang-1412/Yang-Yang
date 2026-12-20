from sqlalchemy import text

from .support import bearer, request_code
from .test_child_registration import pair
from .test_families import families


def test_profile(client, engine):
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
    with engine.begin() as conn:
        conn.execute(text("update sms_challenges set retry_at=now()"))

    def code(n):
        d = post("challenge", {"phone": f"1000000{n}"}).json()
        return {"challengeId": d["challengeId"], "code": d["developmentCode"]}

    assert post("phone", code(9651)).status_code == 409
    second = client.post("/v1/sessions", json=request_code(client, 9650)).json()
    with engine.begin() as conn:
        conn.execute(text("update sms_challenges set retry_at=now()"))
    stale = code(9653)
    data = code(9652)
    assert post("phone", data, second).status_code == 401
    assert (
        client.post("/v1/sessions", json=dict(data, nickname="禾", device="ios")).status_code == 401
    )
    assert post("phone", data, b).status_code == 401
    assert post("phone", data).status_code == 200
    assert post("phone", data).status_code == 401
    assert post("phone", stale).status_code == 401
    assert client.get("/v1/me", headers=bearer(second)).status_code == 401
    old = request_code(client, 9650)
    recovery = dict(old, publicId=a["profile"]["yangyangId"], confirmed=True)
    del recovery["nickname"]
    assert client.post("/v1/recover/phone", json=recovery).status_code == 401
    other = client.post("/v1/sessions", json=old).json()
    assert other["created"] and not families(client, other)
    with engine.begin() as conn:
        conn.execute(text("update sms_challenges set retry_at=now()"))
    new = client.post("/v1/sessions", json=request_code(client, 9652)).json()
    assert new["profile"] == dict(a["profile"], nickname="新禾")
    assert families(client, new) == before


def test_reassigned(client, engine):
    from mock_reassign import reassign
    from mock_review import approve

    a, b, _ = pair(client, 9660)
    before = families(client, a)
    uid = a["profile"]["yangyangId"]
    with engine.begin() as conn:
        conn.execute(text("update sms_challenges set retry_at=now()"))
    proof = request_code(client, 9660)
    reassign(client.app, "10000009660")
    assert client.get("/v1/me", headers=bearer(a)).status_code == 401
    assert client.post("/v1/sessions", json=proof).status_code == 401
    with engine.begin() as conn:
        conn.execute(text("update sms_challenges set retry_at=now()"))
    fresh = request_code(client, 9660)
    assert client.post("/v1/sessions", json=fresh).status_code == 401
    base = {"publicId": uid, "confirmed": True, "device": "ios"}
    assert (
        client.post(
            "/v1/recover/phone",
            json=dict(base, challengeId=fresh["challengeId"], code=fresh["code"]),
        ).status_code
        == 401
    )
    restored = client.post(
        "/v1/recover/review", json=dict(base, receipt=approve(client.app, uid, "ios"))
    ).json()
    assert restored["profile"] == a["profile"]

    def swap(user, n):
        d = client.post("/v1/me/challenge", headers=bearer(user), json={"phone": n}).json()
        return client.post(
            "/v1/me/phone",
            headers=bearer(user),
            json={"challengeId": d["challengeId"], "code": d["developmentCode"]},
        )

    assert swap(restored, "10000009662").status_code == 200
    assert families(client, restored) == before
    with engine.begin() as conn:
        conn.execute(text("update sms_challenges set retry_at=now()"))
    assert swap(b, "10000009660").status_code == 401
