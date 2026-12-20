from sqlalchemy import text

from .support import bearer
from .test_child_roles import actor_id, verify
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
        "challenge": "",
        "sms": "",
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
    for change in ({"ref": trial["ref"]}, {"password": "short"}, {"sms": "123456"}):
        assert client.post(URL + "/accept", json=body | change).status_code == 409
    target = client.post(URL + "/accept", json=body)
    assert target.status_code == 200, target.text
    assert client.post(URL + "/accept", json=body).status_code == 409
    vote = {"ref": start["ref"], "target": target.json()["target"], "approve": True}
    assert client.get(URL, headers=bearer(family[-1])).json()["items"] == []
    post(client, family[-1], URL + "/review", vote, 409)
    post(client, parent, URL + "/review", vote | {"target": "YY0000000000"}, 409)
    assert post(client, parent, URL + "/review", vote)["status"] == "waiting"
    assert (
        client.post(
            URL + "/login",
            json={"publicId": vote["target"], "password": body["password"], "device": "ios"},
        ).status_code
        == 401
    )
    assert post(client, other, URL + "/review", vote)["status"] == "bound"
    assert (
        client.post(
            URL + "/login",
            json={"publicId": vote["target"], "password": "fictional-wrong", "device": "android"},
        ).status_code
        == 401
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
    assert (
        client.post(
            URL + "/login",
            json={"publicId": vote["target"], "password": body["password"], "device": "ios"},
        ).status_code
        == 200
    )
    with engine.begin() as c:
        assert (
            c.scalar(
                text(
                    "select public_id from accounts join people using(account_id) where person_id=:k and phone_key is null"
                ),
                {"k": kid},
            )
            == vote["target"]
        )

    from .support import request_code

    login = {"publicId": vote["target"], "password": body["password"], "device": "ios"}
    child = client.post(URL + "/login", json=login).json()
    monkeypatch.delenv("YY_MOCK_ADULT_IDS", raising=False)
    assert not client.get("/v1/preference-policy", headers=bearer(parent)).json()["allowed"]
    ids = [u["profile"]["yangyangId"] for u in (parent, child)]
    monkeypatch.setenv("YY_MOCK_ADULT_IDS", ",".join(ids))
    for user, allowed in ((child, False), (parent, True)):
        policy = client.get("/v1/preference-policy", headers=bearer(user)).json()
        assert policy == {"owner": user["profile"]["yangyangId"], "allowed": allowed}
    from mock_review import approve

    recovery = {"publicId": vote["target"], "device": "android", "confirmed": True}
    route = "/v1/recover/review"
    assert (
        client.post(
            route, headers=bearer(parent), json=recovery | {"receipt": "0" * 24}
        ).status_code
        == 401
    )
    recovery["receipt"] = approve(client.app, vote["target"], "android")
    recovered = client.post(route, json=recovery).json()
    assert set(recovered) == {"profile", "token", "created"}
    assert recovered["profile"] == child["profile"]
    assert client.get("/v1/me", headers=bearer(child)).status_code == 401
    assert client.get("/v1/me", headers=bearer(parent)).json() == parent["profile"]
    child = client.post(URL + "/login", json=login).json()
    path = URL + "/phone"

    def proof(n):
        sms = request_code(client, n)
        return {
            "password": body["password"],
            "challengeId": sms["challengeId"],
            "code": sms["code"],
        }

    with engine.begin() as c:
        c.execute(
            text(
                "update sms_challenges set retry_at=now() where phone_key in (select phone_key from accounts where public_id in (:p,:kid))"
            ),
            {"p": parent["profile"]["yangyangId"], "kid": vote["target"]},
        )
        c.execute(
            text(
                "insert into growth_entries(entry_id,member_ref,author,activity) select gen_random_uuid(),member_ref,:a,'reading' from memberships where person_id=:k"
            ),
            {"a": a, "k": kid},
        )
        entries = text(
            "select g.* from growth_entries g join memberships using(member_ref) where person_id=:k"
        )
        original = c.execute(entries, {"k": kid}).one()
        before = c.execute(text("select * from child_managers where child_id=:k"), {"k": kid}).all()
    assert post(client, child, path, proof(7311), 409)["code"] == "phone_review"
    from mock_reassign import reassign

    risky = proof(7397)
    reassign(client.app, "10000007397")
    assert post(client, child, path, risky, 401)["code"] == "phone_reassigned"
    data = proof(7399)
    post(client, parent, path, data, 409)
    post(client, child, path, data | {"password": "wrong-password"}, 401)
    post(client, child, path, data | {"code": str((int(data["code"]) + 1) % 1000000).zfill(6)}, 401)
    post(client, child, path, data)
    post(client, child, path, proof(7398), 409)
    assert client.post(URL + "/login", json=login).json()["profile"] == child["profile"]
    with engine.begin() as c:
        assert (
            c.execute(text("select * from child_managers where child_id=:k"), {"k": kid}).all()
            == before
        )
        assert c.execute(entries, {"k": kid}).one() == original
        assert tuple(c.execute(counts, {"f": f}).one()) == (7, 7)
        c.execute(
            text(
                "update sms_challenges set retry_at=now() where phone_key in (select phone_key from accounts where public_id in (:p,:kid))"
            ),
            {"p": parent["profile"]["yangyangId"], "kid": vote["target"]},
        )
    for n, user in [(7399, child), (7311, parent)]:
        result = client.post("/v1/sessions", json=request_code(client, n)).json()
        assert not result["created"] and result["profile"] == user["profile"]


def test_phone_paths_and_stale_authority(client, engine):
    from .support import request_code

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
                c.execute(
                    text(
                        "update sms_challenges set retry_at=now() where phone_key=(select phone_key from accounts where account_id=:a)"
                    ),
                    {"a": target},
                )
                if mode == "existing":
                    c.execute(
                        text("update people set account_id=null where account_id=:a"),
                        {"a": target},
                    )
        proof = request_code(client, n + 1)
        body = {
            "ref": issued["ref"],
            "code": issued["code"],
            "password": "",
            "challenge": proof["challengeId"],
            "sms": proof["code"],
            "existing": existing,
            "consent": True,
        }
        assert client.post(URL + "/accept", json=body | {"consent": False}).status_code == 409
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
