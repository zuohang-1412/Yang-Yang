from .support import bearer, credentials
from .test_child_registration import pair
from .test_families import families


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
