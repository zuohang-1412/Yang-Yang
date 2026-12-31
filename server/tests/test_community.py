from sqlalchemy import text

from .support import bearer, credentials


def test_community(client, engine):
    path = "/v1/me/community"
    a, b = [
        client.post("/v1/registrations", json=credentials(i) | {"nickname": "小禾"}).json()
        for i in (3671, 3672)
    ]
    assert client.get(path).status_code == 401
    assert client.get(path, headers=bearer(a)).json() == {
        "publicId": "",
        "alias": "",
        "portrait": "",
        "intro": "",
    }
    draft = {"alias": "晚风", "portrait": "松树", "intro": "喜欢散步"}

    def save(data):
        return client.post(path, headers=bearer(a), json=data)

    for field in [*draft, "child", "owner", "publicId", "recording"]:
        assert save(draft | {field: "/private/孩子原话.m4a"}).status_code == 422
    preview = save(draft).json()
    key = preview["publicId"]
    assert key.startswith("cm_") and key != a["profile"]["yangyangId"]
    assert preview == draft | {"publicId": key}
    assert save(draft).json() == preview
    assert client.get(path, headers=bearer(b)).json() == {
        "publicId": "",
        "alias": "",
        "portrait": "",
        "intro": "",
    }
    assert client.post(path, headers=bearer(b), json=draft).json()["publicId"] != key
    assert client.get("/v1/me", headers=bearer(a)).json() == a["profile"]
    renamed = client.post("/v1/me/nickname", headers=bearer(a), json={"nickname": "远山"})
    assert renamed.json()["nickname"] == "远山"
    family = client.put("/v1/me/family-avatar", headers=bearer(a), json={"avatar": "dou"}).json()
    assert family["avatar"] == "dou" and family["nickname"] == "远山"
    assert client.get(path, headers=bearer(a)).json() == preview
    assert save(draft | {"alias": "晨星"}).json() == preview | {"alias": "晨星"}
    assert client.get("/v1/me", headers=bearer(a)).json() == family
    assert client.delete("/v1/session", headers=bearer(a)).is_success
    assert save(draft).status_code == 401
    with engine.begin() as conn:
        row = conn.execute(
            text("""
            select a.account_id, p.person_id, c.public_id
            from community_profiles c join accounts a on c.owner=a.account_id
            join people p on p.account_id=a.account_id where a.public_id=:invite
        """),
            {"invite": a["profile"]["yangyangId"]},
        ).one()
        assert row.public_id == key and key[3:] not in (row.account_id.hex, row.person_id.hex)
    root = "/v1/me/closure/"
    ticket = client.post(
        root + "preview", headers=bearer(b), json={"password": credentials(3672)["password"]}
    ).json()["ticket"]
    assert client.post(
        root + "decision", headers=bearer(b), json={"ticket": ticket, "confirmed": True}
    ).is_success
    with engine.begin() as conn:
        assert (
            conn.scalar(
                text(
                    "select count(*) from community_profiles where public_id!=:key and owner=(select account_id from accounts where public_id=:invite)"
                ),
                {"key": key, "invite": b["profile"]["yangyangId"]},
            )
            == 0
        )
