from sqlalchemy import text

from .support import bearer, request_code
from .test_primary import URL, setup_family


def test_closure(client, engine):
    (kid, a, b, _), values = setup_family(client, engine, 8391)

    def post(path, data, user=a):
        return client.post("/v1/me/closure/" + path, json=data, headers=bearer(user))

    def preview():
        with engine.begin() as c:
            c.execute(text("update sms_challenges set retry_at=now()"))
        r = post("code", {"phone": "10000008392"}).json()
        proof = {"challengeId": r["challengeId"], "code": r["developmentCode"]}
        assert post("preview", proof, b).status_code == 401
        return post("preview", proof).json()

    with engine.begin() as c:
        c.execute(text("update sms_challenges set retry_at=now()"))
    second = client.post("/v1/sessions", json=request_code(client, 8392)).json()
    original = client.get(URL, headers=bearer(a)).json()
    assert post("code", {"phone": "10000008393"}).status_code == 409
    p = preview()
    assert not p["ready"]
    assert post("export", {"ticket": p["ticket"]}, second).status_code == 401
    assert post("decision", {"ticket": p["ticket"], "confirmed": True}).status_code == 409
    assert post("decision", {"ticket": p["ticket"], "confirmed": False}).status_code == 200
    assert post("decision", {"ticket": p["ticket"], "confirmed": True}).status_code == 401
    assert original == client.get(URL, headers=bearer(a)).json()
    assert client.get("/v1/me", headers=bearer(second)).status_code == 200
    with engine.begin() as c:
        c.execute(text("delete from child_managers where child_id=:p and account_id=:b"), values)
    ref = client.get(URL, headers=bearer(a)).json()["items"][0]["ref"]
    assert (
        client.post(URL, headers=bearer(a), json={"ref": ref, "action": "protect"}).status_code
        == 200
    )
    p = preview()
    assert p["ready"]
    data = {"ticket": p["ticket"], "confirmed": True}
    assert post("decision", data, b).status_code == 401
    assert post("decision", data).status_code == 200
    assert client.get("/v1/me", headers=bearer(a)).status_code == 401
    assert client.get("/v1/me", headers=bearer(second)).status_code == 401
    assert client.get("/v1/me", headers=bearer(kid)).status_code == 200


def test_export_and_cancel(client, engine):
    import json

    from .test_admin import seed
    from .test_families import families

    a, b, *_ = seed(client, engine, 8310)

    def rows(user):
        return client.get("/v1/content", headers=bearer(user)).json()["items"]

    row = next(
        r
        for r in rows(a)
        if r["outgoing"] and r["name"] == b["profile"]["nickname"] and r["asset"] == "spring"
    )
    pair = {k: row[k] for k in ("familyId", "creator", "recipient")}

    def grant(mode):
        assert (
            client.post(
                "/v1/content", headers=bearer(a), json=pair | {"key": "export", "mode": mode}
            ).status_code
            == 200
        )

    def post(path, data):
        return client.post("/v1/me/closure/" + path, json=data, headers=bearer(b))

    def preview():
        r = post("code", {"phone": "10000008311"}).json()
        p = post("preview", {"challengeId": r["challengeId"], "code": r["developmentCode"]}).json()
        assert p["ready"]
        return {"ticket": p["ticket"]}

    def state():
        return (
            families(client, b),
            rows(b),
            client.get(URL, headers=bearer(a)).json(),
            client.get("/v1/me", headers=bearer(b)).json(),
        )

    grant("allow")
    before = state()
    ticket = preview()
    assert post("decision", ticket | {"confirmed": False}).status_code == 200
    assert before == state()
    assert post("export", ticket).status_code == 401
    ticket = preview()

    def exported():
        data = post("export", ticket).json()["data"]
        assert "湖边野餐" not in data and "甲乙合影" not in data
        return [r["来源"] for r in json.loads(data)["内容"]]

    def own_titles():
        content = json.loads(post("export", ticket).json()["data"])["内容"]
        return {r["标题"] for r in content if r["来源"] == "本人"}

    assert own_titles() == {"春游", "居家阅读"}
    spring = next(r for r in rows(b) if r["outgoing"] and r["asset"] == "spring")
    deletion = {k: spring[k] for k in ("familyId", "creator", "recipient", "asset", "scope")}
    assert (
        client.post(
            "/v1/content/delete",
            headers=bearer(b),
            json=deletion
            | {"localOnly": False, "version": spring["recordVersion"], "viewRevision": 0},
        ).status_code
        == 200
    )
    assert own_titles() == {"居家阅读"}
    assert exported().count("获准导出") == 1
    grant("deny")
    assert "获准导出" not in exported()
    assert post("decision", ticket | {"confirmed": True}).status_code == 409
    grant("allow")
    assert post("decision", ticket | {"confirmed": True}).status_code == 409


def test_transfer_before_closure(client, engine):
    (kid, a, b, g), values = setup_family(client, engine, 8320)

    def act(user, action):
        ref = client.get(URL, headers=bearer(user)).json()["items"][0]["ref"]
        assert (
            client.post(URL, headers=bearer(user), json={"ref": ref, "action": action}).status_code
            == 200
        )

    def post(path, data, user=a):
        return client.post("/v1/me/closure/" + path, json=data, headers=bearer(user))

    def preview(user, phone):
        r = post("code", {"phone": phone}, user).json()
        p = post(
            "preview", {"challengeId": r["challengeId"], "code": r["developmentCode"]}, user
        ).json()
        assert p["ready"]
        return {"ticket": p["ticket"], "confirmed": True}

    stale = preview(b, "10000008322")
    act(a, "apply")
    for user in (b, g, kid):
        act(user, "agree")
    assert post("decision", stale, b).status_code == 409
    assert post("decision", preview(a, "10000008321")).status_code == 200
    with engine.begin() as c:
        assert (
            c.scalar(
                text("select role from child_managers where child_id=:p and account_id=:b"), values
            )
            == "primary"
        )
        assert c.scalar(
            text("select closure_requested_at from accounts where account_id=:a"), values
        )
