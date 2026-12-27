import json
from concurrent.futures import ThreadPoolExecutor
from uuid import uuid4

from sqlalchemy import text

from .support import bearer, credentials
from .test_child_roles import actor_id, manage, verify
from .test_invitations import register
from .test_parent_invitations import post
from .test_solo import SOLO, permit

URL = "/v1/bindings"


def test_binding(client, engine, monkeypatch):
    parent, other = [register(client, i) for i in (7311, 7312)]
    post(client, parent, SOLO, permit(engine, parent) | {"nickname": "豆豆"})
    with engine.begin() as c:
        a = actor_id(c, parent)
        kid = c.scalar(text("select child_id from child_managers where account_id=:a"), {"a": a})
        verify(c, kid, a)
        verify(c, kid, actor_id(c, other))
        manage(c, kid, actor_id(c, other), "joint")
        c.execute(
            text(
                "update child_origins set birth_date=current_date-interval '7 years' where child_id=:k"
            ),
            {"k": kid},
        )
    family = [other] + [register(client, i) for i in range(7313, 7317)]
    counts = text(
        "select count(*),count(account_id) from memberships join people using(person_id) where family_id=:f"
    )
    with engine.begin() as c:
        f = c.scalar(text("select family_id from memberships where person_id=:k"), {"k": kid})
        for user in family:
            c.execute(
                text(
                    "insert into memberships(family_id,person_id,manages_roster) select :f,person_id,false from people where account_id=:a"
                ),
                {"f": f, "a": actor_id(c, user)},
            )
        assert tuple(c.execute(counts, {"f": f}).one()) == (7, 6)
    ref = client.get("/v1/home-joins", headers=bearer(parent)).json()["choices"][0]["authorization"]
    start = post(client, parent, URL, {"authorization": ref})
    body = {
        "ref": start["ref"],
        "code": start["code"],
        "password": "fictional-123",
        "phone": credentials(7399)["phone"],
        "existing": False,
        "consent": True,
    }
    for outcome in ("expired", "denied"):
        trial = post(client, parent, URL, {"authorization": ref})
        data = body | {"ref": trial["ref"], "code": trial["code"]}
        if outcome == "expired":
            with engine.begin() as c:
                c.execute(
                    text("update child_bindings set expires=now() where ref=:r"),
                    {"r": trial["ref"]},
                )
            assert client.post(URL + "/accept", json=data).status_code == 409
        else:
            got = client.post(URL + "/accept", json=data).json()
            deny = {"ref": trial["ref"], "target": got["target"], "approve": False}
            assert post(client, other, URL + "/review", deny)["status"] == "denied"
            post(client, parent, URL + "/review", deny | {"approve": True}, 409)
    lookup = {"code": start["code"], "nickname": "小满"}
    assert client.post(URL + "/preview", json=lookup).status_code == 409
    assert (
        client.post(URL + "/preview", json=lookup | {"nickname": "豆豆"}).json()["ref"]
        == start["ref"]
    )
    for change in ({"ref": trial["ref"]},):
        assert client.post(URL + "/accept", json=body | change).status_code == 409
    for change in ({"password": "short"}, {"sms": "123456"}, {"phone": "123"}, {"phone": ""}):
        assert client.post(URL + "/accept", json=body | change).status_code == 422
    target = client.post(URL + "/accept", json=body)
    assert target.status_code == 200, target.text
    assert client.post(URL + "/accept", json=body).status_code == 409
    vote = {"ref": start["ref"], "target": target.json()["target"], "approve": True}
    assert client.get(URL, headers=bearer(family[-1])).json()["items"] == []
    post(client, family[-1], URL + "/review", vote, 409)
    post(client, parent, URL + "/review", vote | {"target": "YY0000000000"}, 409)
    assert post(client, parent, URL + "/review", vote)["status"] == "waiting"

    def growth():
        return client.get("/v1/growth", headers=bearer(parent)).json()["items"][0]

    post(
        client,
        parent,
        "/v1/growth/tooth",
        {
            "ticket": growth()["ticket"],
            "requestId": str(uuid4()),
            "revision": 0,
            "position": "LL4",
            "source": "",
            "day": "2025-01-01",
        },
    )
    teeth = [{"position": "LL4", "day": "2025-01-01"}]
    login = credentials(7399) | {"password": body["password"]}
    assert client.post("/v1/sessions", json=login).status_code == 401
    with engine.begin() as c:
        c.execute(
            text(
                "insert into growth_entries(entry_id,member_ref,author,activity) select gen_random_uuid(),member_ref,:a,'read' from memberships where person_id=:k"
            ),
            {"a": a, "k": kid},
        )
        entries = text(
            "select g.* from growth_entries g join memberships using(member_ref) where person_id=:k"
        )
        original = c.execute(entries, {"k": kid}).one()
        before = c.execute(text("select * from child_managers where child_id=:k"), {"k": kid}).all()
    assert post(client, other, URL + "/review", vote)["status"] == "bound"
    assert (
        client.post(
            URL + "/login",
            json={"publicId": vote["target"], "password": body["password"], "device": "ios"},
        ).status_code
        == 404
    )
    with engine.begin() as c:
        assert tuple(c.execute(counts, {"f": f}).one()) == (7, 7)
        assert (
            c.scalar(
                text("select count(*) from child_managers where child_id=:k and account_id=:a"),
                {"k": kid, "a": a},
            )
            == 1
        )
    post(client, parent, URL + "/review", vote, 409)
    assert growth()["teeth"] == teeth
    child = client.post("/v1/sessions", json=login).json()
    assert child["profile"]["yangyangId"] == vote["target"]
    # Replaying a lost response must not create a second first entry.
    root = "/v1/me/records"
    key = {"kind": "diary", "record": str(uuid4())}
    payload = json.dumps(
        {
            "author": vote["target"],
            "body": "我的第一条",
            "time": "2026-12-23T09:00:00",
            "subject": "自己",
            "date": False,
        }
    )
    change = {"importing": False, "items": [key | {"version": 0, "payload": payload}]}

    def save(user):
        return client.put(root, headers=bearer(user), json=change)

    guardians = [bearer(parent), bearer(other)]
    window = {"startMs": 1797984000000, "endMs": 1798070400000}

    def surfaces(headers):
        index = client.get(root, headers=headers)
        overview = client.post(root + "/overview", headers=headers, json=window)
        assert index.status_code == overview.status_code == 200
        return index.json(), overview.json()

    before_private = [surfaces(h) for h in guardians]
    assert save(parent).status_code == save(other).status_code == 422
    with ThreadPoolExecutor(2) as pool:
        for response in pool.map(save, [child, child]):
            assert response.status_code == 200
            assert response.json()["items"][0]["version"] == 1
    assert len(surfaces(bearer(child))[1]["recent"]) == 1
    assert [surfaces(h) for h in guardians] == before_private
    for h in guardians:
        known = client.post(root + "/read", headers=h, json=key)
        absent = client.post(root + "/read", headers=h, json=key | {"record": str(uuid4())})
        assert known.status_code == absent.status_code == 404
        assert known.json() == absent.json()
    assert client.post(root + "/read", headers=bearer(child), json=key).json()["payload"] == payload
    monkeypatch.delenv("YY_MOCK_ADULT_IDS", raising=False)
    assert not client.get("/v1/preference-policy", headers=bearer(parent)).json()["allowed"]
    ids = [u["profile"]["yangyangId"] for u in (parent, child)]
    monkeypatch.setenv("YY_MOCK_ADULT_IDS", ",".join(ids))
    for user, allowed in ((child, False), (parent, True)):
        policy = client.get("/v1/preference-policy", headers=bearer(user)).json()
        assert policy == {"owner": user["profile"]["yangyangId"], "allowed": allowed}
    # Chat eligibility is independent of the old preference test allowlist.
    monkeypatch.delenv("YY_MOCK_ADULT_IDS")
    for user, eligible in ((child, False), (parent, True)):
        chat = client.get("/v1/me/chat-eligibility", headers=bearer(user))
        assert chat.json() == {"owner": user["profile"]["yangyangId"], "eligible": eligible}
    assert client.get("/v1/me/chat-eligibility").status_code == 401
    assert client.post("/v1/recover/review", json={"publicId": vote["target"]}).status_code == 404
    assert client.get("/v1/me", headers=bearer(parent)).json() == parent["profile"]
    # 模拟升级前已绑定原档案但没有手机号的儿童账号。
    with engine.begin() as c:
        c.execute(
            text("update accounts set phone_key=null where public_id=:id"), {"id": vote["target"]}
        )
    assert client.get("/v1/me", headers=bearer(child)).status_code == 401
    assert client.get(URL, headers=bearer(parent)).json()["legacy"][0]["authorization"] == ref
    issued = post(client, parent, URL, {"authorization": ref})
    form = body | {"ref": issued["ref"], "code": issued["code"]}
    assert (
        client.post(URL + "/accept", json=form | {"password": "wrong-password"}).status_code == 401
    )
    assert (
        client.post(URL + "/accept", json=form | {"phone": credentials(7311)["phone"]}).status_code
        == 409
    )
    assert client.post(URL + "/accept", json=form).json()["target"] == vote["target"]
    vote["ref"] = issued["ref"]
    assert post(client, parent, URL + "/review", vote)["status"] == "waiting"
    assert post(client, other, URL + "/review", vote)["status"] == "bound"
    assert client.get("/v1/me", headers=bearer(child)).status_code == 401
    with engine.begin() as c:
        assert (
            c.execute(text("select * from child_managers where child_id=:k"), {"k": kid}).all()
            == before
        )
        assert c.execute(entries, {"k": kid}).one() == original
        assert tuple(c.execute(counts, {"f": f}).one()) == (7, 7)
    for n, user in [(7399, child), (7311, parent)]:
        result = client.post("/v1/sessions", json=login if n == 7399 else credentials(n)).json()
        assert not result["created"] and result["profile"] == user["profile"]

    assert growth()["teeth"] == teeth
    new_phone = credentials(7398)["phone"]
    assert (
        post(
            client,
            client.post("/v1/sessions", json=login).json(),
            "/v1/me/phone",
            {"phone": new_phone, "password": body["password"]},
        )
        == child["profile"]
    )
    assert (
        client.post("/v1/sessions", json=login | {"phone": new_phone}).json()["profile"]
        == child["profile"]
    )
    assert growth()["teeth"] == teeth


def test_phone_paths_and_stale_authority(client, engine):

    for index, mode in enumerate(["new", "existing", "conflict", "changed"]):
        n = 8600 + index * 10
        parent = register(client, n)
        post(client, parent, SOLO, permit(engine, parent))
        ref = client.get("/v1/home-joins", headers=bearer(parent)).json()["choices"][0][
            "authorization"
        ]
        form = {"authorization": ref}
        post(client, parent, URL, form, 409)
        with engine.begin() as c:
            a = actor_id(c, parent)
            kid = c.scalar(
                text("select child_id from child_managers where account_id=:a"), {"a": a}
            )
            verify(c, kid, a)
            c.execute(
                text(
                    "update child_origins set birth_date=current_date-interval '6 years' where child_id=:k"
                ),
                {"k": kid},
            )
        post(client, parent, URL, form, 409)
        with engine.begin() as c:
            c.execute(
                text(
                    "update child_origins set birth_date=current_date-interval '14 years' where child_id=:k"
                ),
                {"k": kid},
            )
        issued = post(client, parent, URL, form)
        existing = mode in ("existing", "conflict")
        if existing:
            account = register(client, n + 1)
            with engine.begin() as c:
                target = actor_id(c, account)
                if mode == "existing":
                    c.execute(
                        text("update people set account_id=null where account_id=:a"),
                        {"a": target},
                    )
        proof = credentials(n + 1)
        body = {
            "ref": issued["ref"],
            "code": issued["code"],
            "password": proof["password"],
            "phone": proof["phone"],
            "existing": existing,
            "consent": True,
        }
        assert client.post(URL + "/accept", json=body | {"consent": False}).status_code == 409
        if existing:
            assert (
                client.post(URL + "/accept", json=body | {"password": "wrong-password"}).status_code
                == 401
            )
        result = client.post(URL + "/accept", json=body)
        if mode == "conflict":
            assert result.json()["code"] == "profile_conflict"
            continue
        assert result.status_code == 200, result.text
        vote = {"ref": issued["ref"], "target": result.json()["target"], "approve": True}
        if existing:
            assert vote["target"] == account["profile"]["yangyangId"]
        if mode == "changed":
            with engine.begin() as c:
                c.execute(
                    text("update guardian_verifications set version=version+1 where child_id=:k"),
                    {"k": kid},
                )
            post(client, parent, URL + "/review", vote, 409)
        else:
            assert post(client, parent, URL + "/review", vote)["status"] == "bound"
            result = client.post("/v1/sessions", json=proof).json()
            assert result["profile"]["yangyangId"] == vote["target"]
