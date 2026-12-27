import pytest
from sqlalchemy import text

from mock_review import approve

from .support import bearer
from .test_child_roles import actor_id, verify
from .test_invitations import register
from .test_parent_invitations import post


@pytest.mark.parametrize("age", [13, 14, 17, 18])
def test_transfer(client, engine, age):
    kid, a, b = [register(client, i + age * 3) for i in (8911, 8912, 8913)]
    with engine.begin() as c:
        p = c.scalar(
            text("select person_id from people where account_id=:k"), {"k": actor_id(c, kid)}
        )
        params = {"p": p, "a": actor_id(c, a), "age": age}
        c.execute(
            text(
                "insert into child_origins(child_id,created_by,birth_date) values(:p,:a,current_date-make_interval(years=>:age))"
            ),
            params,
        )
        c.execute(
            text("insert into child_managers(child_id,account_id,role) values(:p,:a,'primary')"),
            params,
        )
        for u in (a, b):
            verify(c, p, actor_id(c, u))
    url = "/v1/bindings/independent"

    def preview(u):
        return next(iter(client.get(url, headers=bearer(u)).json()["items"]), {})

    def act(u, action, ref="", receipt="", status=200, token=None):
        token = preview(u).get("preview", "") if token is None else token
        return post(
            client,
            u,
            url,
            {"preview": token, "action": action, "ref": ref, "receipt": receipt},
            status,
        )

    act(a, "apply", status=409)
    if age < 14:
        act(kid, "apply", status=409)
        return
    if age == 17:
        ref = act(kid, "apply")["ref"]
        act(a, "agree", ref)
        with engine.begin() as c:
            c.execute(
                text(
                    "update child_origins set birth_date=current_date-interval '18 years' where child_id=:p"
                ),
                params,
            )
        act(b, "agree", ref, status=409)
        act(kid, "apply", ref, status=409)
        with engine.begin() as c:
            assert not c.scalar(
                text("select ends_at from child_managers where child_id=:p"), params
            )
        result = act(
            kid, "apply", ref, approve(client.app, kid["profile"]["yangyangId"], "independent")
        )
    elif age == 18:
        act(kid, "apply", status=409)
        old = preview(kid)["preview"]
        proof = approve(client.app, kid["profile"]["yangyangId"], "independent")
        with engine.begin() as c:
            c.execute(
                text(
                    "update child_managers set role='joint', suspended_at=now() where child_id=:p"
                ),
                params,
            )
        act(kid, "apply", receipt=proof, status=409, token=old)
        assert "暂停" in preview(kid)["management"][0]["label"]
        result = act(
            kid, "apply", receipt=approve(client.app, kid["profile"]["yangyangId"], "independent")
        )
    else:
        ref = act(kid, "apply")["ref"]
        assert act(kid, "appeal", ref)["state"] == "appealed"
        act(a, "agree", ref, status=409)
        ref = act(kid, "apply", ref)["ref"]
        act(b, "deny", ref)
        act(a, "agree", ref, status=409)
        assert client.get("/v1/me", headers=bearer(kid)).status_code == 200
        ref = act(kid, "apply", ref)["ref"]
        act(a, "agree", ref)
        with engine.begin() as c:
            c.execute(
                text("update guardian_verifications set version=version+1 where child_id=:p"),
                params,
            )
        act(b, "agree", ref, status=409)
        ref = act(kid, "apply", ref)["ref"]
        with engine.begin() as c:
            c.execute(
                text(
                    "update child_managers set authorization_ref=gen_random_uuid() where child_id=:p"
                ),
                params,
            )
        act(a, "agree", ref, status=409)
        ref = act(kid, "apply", ref)["ref"]
        assert act(a, "agree", ref)["state"] == "waiting"
        result = act(b, "agree", ref)
    assert result["state"] == "done"
    assert preview(kid)["state"] == "done"
    act(kid, "apply", result["ref"], status=409)
    with engine.begin() as c:
        assert c.scalar(text("select ends_at from child_managers where child_id=:p"), params)


@pytest.mark.parametrize("primary", [False, True])
def test_care_is_scoped(client, engine, primary):
    from uuid import uuid4

    from .test_care_grants import GRANTS, SAMPLE, VIEW, answer, bootstrap, request_for
    from .test_child_registration import CREATE, context, form
    from .test_elder_invitations import draft, respond, send_elder
    from .test_parent_invitations import home

    parent, _, gran = bootstrap(client, engine, 7600 if primary else 8540)
    other, _, elder = bootstrap(client, engine, 7610 if primary else 8550)

    def grant(a, b):
        invitation = post(client, a, GRANTS, request_for(client, a, b))
        answer(client, b, invitation)
        return {"grantId": invitation["grantId"], "category": "sleep"}

    first = grant(parent, gran)
    pending = post(client, parent, GRANTS, request_for(client, parent, gran, category="food"))
    sibling_request = request_for(client, parent, gran)
    post(client, parent, CREATE, form(client, engine, parent, home(client, parent)))
    respond(client, gran, send_elder(client, parent, draft(client, parent, gran, index=1)))
    family = home(client, parent)
    sibling = post(
        client,
        parent,
        GRANTS,
        sibling_request | context(family) | {"childRef": family["children"][1]["childRef"]},
    )
    answer(client, gran, sibling)
    second = grant(other, elder)
    post(client, gran, SAMPLE, first | {"requestId": str(uuid4())})
    user = register(client, 7620 if primary else 8560)
    successor = register(client, 7621) if primary else None

    def preserved(c):
        return [
            c.execute(text("select * from " + table + " order by 1,2")).all()
            for table in ("parent_links", "elder_links", "care_samples", "memberships", "accounts")
        ]

    with engine.begin() as c:
        params = {"a": actor_id(c, user), "g": first["grantId"]}
        c.execute(text("update people set account_id=null where account_id=:a"), params)
        c.execute(
            text(
                "update people set account_id=:a where person_id=(select child_id from care_grants where grant_id=:g)"
            ),
            params,
        )
        c.execute(
            text(
                "update child_origins set birth_date=current_date-interval '18 years' where child_id=(select child_id from care_grants where grant_id=:g)"
            ),
            params,
        )
        if primary:
            c.execute(
                text(
                    "insert into child_managers(child_id,account_id,role) select child_id,:b,'joint' from care_grants where grant_id=:g"
                ),
                params | {"b": actor_id(c, successor)},
            )
        before = preserved(c)
    if primary:
        url = "/v1/bindings/primary"
        rows = client.get(url, headers=bearer(parent)).json()["items"]
        ref = next(r["ref"] for r in rows if r["target"] == successor["profile"]["yangyangId"])
        ref = post(client, parent, url, {"ref": ref, "action": "apply"})["ref"]
        for voter in (successor, user):
            post(client, voter, url, {"ref": ref, "action": "agree"})
    else:
        view = client.get("/v1/bindings/independent", headers=bearer(user)).json()["items"][0]
        assert len(view["care"]) == 2
        assert all("绑定后已失效" in row["label"] for row in view["care"])
        receipt = approve(client.app, user["profile"]["yangyangId"], "independent")
        url = "/v1/bindings/independent"
        body = {"action": "apply", "ref": "", "receipt": receipt, "preview": view["preview"]}
        with engine.begin() as c:
            c.execute(
                text("update care_grants set ends_at=ends_at+interval '1 hour' where grant_id=:g"),
                params,
            )
        post(client, user, url, body, 409)
        fresh = client.get(url, headers=bearer(user)).json()["items"][0]
        assert fresh["state"] == "ready"
        post(client, user, url, body | {"preview": fresh["preview"]})
        assert client.get(url, headers=bearer(user)).json()["items"][0]["care"] == []
        with engine.begin() as c:
            assert (
                c.scalar(text("select status from care_grants where grant_id=:g"), params)
                == "stale"
            )
    answer(client, gran, pending, status=409)
    post(client, gran, VIEW, first, 409)
    post(client, gran, SAMPLE, first | {"requestId": str(uuid4())}, 409)
    post(client, elder, VIEW, second)
    with engine.begin() as c:
        assert before == preserved(c)
    sibling_scope = {"grantId": sibling["grantId"], "category": "sleep"}
    post(client, gran, SAMPLE, sibling_scope | {"requestId": str(uuid4())})
    assert len(post(client, gran, VIEW, sibling_scope)["samples"]) == 1


@pytest.mark.parametrize(
    "years,mode",
    [
        (0, "shared"),
        (6, "shared"),
        (7, "school"),
        (13, "school"),
        (14, "teen"),
        (17, "teen"),
        (18, "ordinary"),
        (None, "unknown"),
    ],
)
def test_age_mode(years, mode):
    from yangyang.children.age_mode import age_mode

    assert age_mode(years) == mode


def test_birthday_boundaries(client, engine):
    kid, parent = register(client, 9051), register(client, 9052)
    url = "/v1/bindings/age-mode"
    headers = bearer(kid)
    with engine.begin() as c:
        a = actor_id(c, kid)
        p = c.scalar(text("select person_id from people where account_id=:a"), {"a": a})
        params = {"p": p, "a": actor_id(c, parent)}
        c.execute(text("insert into child_origins(child_id,created_by) values(:p,:a)"), params)
    assert client.get(url, headers=headers).json()["mode"] == "unknown"
    for years, before, after in [
        (7, "shared", "school"),
        (14, "school", "teen"),
        (18, "teen", "ordinary"),
    ]:
        for offset, mode in [(1, before), (0, after), (-1, after)]:
            with engine.begin() as c:
                c.execute(
                    text(
                        "update child_origins set birth_date=current_date-make_interval(years=>:years,days=>:days) where child_id=:p"
                    ),
                    params | {"years": years, "days": -offset},
                )
            response = client.get(url, headers=headers)
            assert response.json() == {
                "owner": kid["profile"]["yangyangId"],
                "mode": mode,
                "independent": False,
            }
            assert client.get(url, headers=bearer(parent)).json()["mode"] == ""
    with engine.begin() as c:
        c.execute(text("update device_sessions set trusted=false where account_id=:a"), {"a": a})
    assert client.get(url, headers=headers).status_code == 409


def test_shared_without_account(client, engine):
    from .test_solo import SOLO, families, permit

    parent = register(client, 9053)
    post(client, parent, SOLO, permit(engine, parent) | {"nickname": "小芽"})
    with engine.begin() as c:
        a = actor_id(c, parent)
        for_age = text(
            "update child_origins set birth_date=current_date-interval '6 years' where created_by=:a returning child_id"
        )
        kid = c.scalar(for_age, {"a": a})
        verify(c, kid, a)

    def child():
        return families(client, parent)[0]["children"][0]

    assert child()["ageMode"] == "shared"
    assert child()["sharedTarget"]
    ref = client.get("/v1/home-joins", headers=bearer(parent)).json()["choices"][0]["authorization"]
    post(client, parent, "/v1/bindings", {"authorization": ref}, 409)
    with engine.begin() as c:
        assert (
            c.scalar(text("select account_id from people where person_id=:p"), {"p": kid}) is None
        )
        c.execute(text("update child_managers set ends_at=now() where child_id=:p"), {"p": kid})
    assert not child()["sharedTarget"] and not child()["ageMode"]


def test_preview_lifetime(client, engine, monkeypatch):
    from datetime import timedelta

    from yangyang.children import independent

    kid, parent = register(client, 9054), register(client, 9055)
    url = "/v1/bindings/independent"

    def read():
        return client.get(url, headers=bearer(kid)).json()["items"][0]

    with engine.begin() as c:
        p = c.scalar(
            text("select person_id from people where account_id=:k"), {"k": actor_id(c, kid)}
        )
        params = {"p": p, "a": actor_id(c, parent)}
        c.execute(text("insert into child_origins(child_id,created_by) values (:p,:a)"), params)
    assert read()["state"] == "unknown"
    with engine.begin() as c:
        c.execute(
            text(
                "update child_origins set birth_date=current_date-interval '18 years' where child_id=:p"
            ),
            params,
        )
    assert read()["state"] == "empty"
    with engine.begin() as c:
        c.execute(
            text(
                "insert into child_managers(child_id,account_id,role,starts_at) values (:p,:a,'primary',now()+interval '1 day')"
            ),
            params,
        )
    clock = independent.now
    with monkeypatch.context() as past:
        past.setattr(independent, "now", lambda db: clock(db) - timedelta(minutes=11))
        view = read()
    assert "尚未生效" in view["management"][0]["label"]
    proof = approve(client.app, kid["profile"]["yangyangId"], "independent")
    body = {"action": "apply", "preview": view["preview"], "receipt": proof, "ref": ""}
    post(client, kid, url, body, 409)
    assert post(client, kid, url, body | {"preview": read()["preview"]})["state"] == "done"
    post(client, kid, url, body, 409)
