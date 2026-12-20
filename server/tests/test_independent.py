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

    def act(u, action, ref="", receipt="", status=200):
        return post(client, u, url, {"action": action, "ref": ref, "receipt": receipt}, status)

    act(a, "apply", status=409)
    if age < 14:
        act(kid, "apply", status=409)
        return
    if age == 18:
        act(kid, "apply", status=409)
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
        receipt = approve(client.app, user["profile"]["yangyangId"], "independent")
        post(
            client,
            user,
            "/v1/bindings/independent",
            {"action": "apply", "ref": "", "receipt": receipt},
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
