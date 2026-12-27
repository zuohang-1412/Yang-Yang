from sqlalchemy import text

from .support import bearer, credentials
from .test_primary import URL, setup_family


def test_closure(client, engine):
    (kid, a, b, _), values = setup_family(client, engine, 8391)

    def post(path, data, user=a):
        return client.post("/v1/me/closure/" + path, json=data, headers=bearer(user))

    def preview():
        proof = {"password": credentials(8392)["password"]}
        assert post("preview", proof, b).status_code == 401
        return post("preview", proof).json()

    second = client.post("/v1/sessions", json=credentials(8392)).json()
    original = client.get(URL, headers=bearer(a)).json()
    assert post("preview", {"password": "wrong-password"}).status_code == 401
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
    with engine.begin() as c:
        c.execute(
            text("""insert into child_works(owner,record,revision,version,reader)
        select account_id,gen_random_uuid(),1,1,json_build_object('publicId',cast(:recipient as text))
        from accounts where public_id in (:recipient,:kid)"""),
            {"recipient": a["profile"]["yangyangId"], "kid": kid["profile"]["yangyangId"]},
        )
        c.execute(
            text("""insert into annual_selections(kind,key,child,parent,revision,state)
            values ('专注',gen_random_uuid(),:p,:a,2,'shared'),
                   ('专注',gen_random_uuid(),:p,:b,2,'shared')"""),
            values,
        )
    report = post("decision", data).json()["report"]
    with engine.begin() as c:
        assert c.scalars(
            text("select parent from annual_selections where child=:p"), values
        ).all() == [values["b"]]
        assert not c.scalar(text("select count(*) from child_works where owner=:a"), values)
        assert tuple(
            c.execute(
                text("""select reader,revision from child_works join accounts on owner=account_id
        where public_id=:kid"""),
                {"kid": kid["profile"]["yangyangId"]},
            ).one()
        ) == ({}, 2)
    assert "密码摘要已删除" in report and "待处理" in report
    assert "已登记保护" in report
    with engine.begin() as c:
        assert c.scalar(
            text(
                "select password_hash is null and phone_key is null and not active from accounts where account_id=:a"
            ),
            values,
        )
    assert client.post("/v1/sessions", json=credentials(8392)).status_code == 401
    assert client.get("/v1/me", headers=bearer(a)).status_code == 401
    assert client.get("/v1/me", headers=bearer(second)).status_code == 401
    assert client.get("/v1/me", headers=bearer(kid)).json() == kid["profile"]
    with engine.begin() as c:
        assert (
            c.scalar(text("select handover->>'state' from child_origins where child_id=:p"), values)
            == "protected"
        )
    child_ticket = post("preview", {"password": credentials(8391)["password"]}, kid).json()[
        "ticket"
    ]
    assert post("decision", {"ticket": child_ticket, "confirmed": True}, kid).status_code == 200
    with engine.begin() as c:
        assert (
            c.scalar(
                text(
                    "select nickname from people join child_origins on person_id=child_id where person_id=:p"
                ),
                values,
            )
            == kid["profile"]["nickname"]
        )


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
        p = post("preview", {"password": credentials(8311)["password"]}).json()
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

    def preview(user, n):
        p = post("preview", {"password": credentials(n)["password"]}, user).json()
        assert p["ready"]
        return {"ticket": p["ticket"], "confirmed": True}

    stale = preview(b, 8322)
    act(a, "apply")
    for user in (b, g, kid):
        act(user, "agree")
    assert post("decision", stale, b).status_code == 409
    assert post("decision", preview(a, 8321)).status_code == 200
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


def test_closed_owner_isolated_but_recipient_keeps_copy(client, engine):
    from .test_admin import seed
    from .test_parent_invitations import post

    b, a, *_ = seed(client, engine, 9360)
    url = "/v1/content"

    def rows():
        return client.get(url, headers=bearer(b)).json()["items"]

    row = next(
        r
        for r in client.get(url, headers=bearer(a)).json()["items"]
        if r["outgoing"] and r["name"] == b["profile"]["nickname"] and r["asset"] == "spring"
    )
    pair = {k: row[k] for k in ("familyId", "creator", "recipient")}
    prefix = url + "/{familyId}/{creator}/{recipient}/".format(**pair)
    keys = ["download", "export", "transfer", "view"]
    for key in keys:
        post(client, a, url, pair | {"key": key, "mode": "allow"})
        post(client, b, url, pair | {"key": key, "mode": "use"})
    paths = ["original", "album/item", "export"]
    for path in paths:
        assert client.get(prefix + path, headers=bearer(b)).status_code == 200
    root = "/v1/me/closure/"
    ticket = post(client, a, root + "preview", {"password": credentials(9361)["password"]})[
        "ticket"
    ]
    result = post(client, a, root + "decision", {"ticket": ticket, "confirmed": True})
    assert "原家庭保留" in result["report"]
    assert rows() and all(r["creator"] != pair["creator"] for r in rows())
    for key in keys:
        post(client, b, url, pair | {"key": key, "mode": "use"}, 404)
    for path in paths:
        assert client.get(prefix + path, headers=bearer(b)).status_code == 404
    with engine.begin() as c:
        assert (
            c.scalar(
                text("select sample->>'transfer' from memberships where member_ref=:recipient"),
                pair,
            )
            == "原件 · 春游 · 湖边野餐"
        )
