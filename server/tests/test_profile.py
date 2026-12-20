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
