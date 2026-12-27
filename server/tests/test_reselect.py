import json
from uuid import uuid4

from sqlalchemy import text

from .support import bearer
from .test_care_grants import GRANTS, answer, bootstrap, request_for
from .test_child_roles import actor_id, verify
from .test_invitations import register
from .test_parent_invitations import post, public


def test_reselect(client, engine):
    a, b, g = bootstrap(client, engine, 9135)
    inv = post(client, a, GRANTS, request_for(client, a, g))
    answer(client, g, inv)
    kid = register(client, 9138)
    url = "/v1/assistance"

    def rows(u):
        return client.get(url, headers=bearer(u)).json()["items"]

    def action(row, value=True):
        return {
            "token": row["token"],
            "revision": row["revision"],
            "operation": ("grant" if value else "revoke") if row["mine"] else "record",
        }

    with engine.begin() as c:
        p = {"a": actor_id(c, a), "b": actor_id(c, b), "k": actor_id(c, kid), "g": inv["grantId"]}
        p["p"] = c.scalar(text("select child_id from care_grants where grant_id=:g"), p)
        c.execute(text("update people set account_id=null where account_id=:k"), p)
        c.execute(text("update people set account_id=:k where person_id=:p"), p)
        c.execute(
            text(
                "update child_origins set birth_date=current_date-interval '15 years' where child_id=:p"
            ),
            p,
        )
        for v in ("a", "b"):
            if not c.scalar(
                text(
                    "select count(*) from guardian_verifications where child_id=:p and account_id=:"
                    + v
                ),
                p,
            ):
                verify(c, p["p"], p[v])
        links = text("select * from parent_links where child_id=:p order by parent_id")
        before = c.execute(links, p).all()
        assert before
    profile = client.get("/v1/me", headers=bearer(kid)).json()
    health = "/v1/health"
    base = {"owner": public(kid), "category": "慢病"}
    post(
        client,
        kid,
        health,
        base | {"action": "代记", "value": "虚构随访", "requestId": str(uuid4())},
    )
    post(
        client,
        kid,
        health,
        base | {"action": "授权", "recipient": public(a), "minutes": 30, "right": "查看"},
    )

    def board():
        return post(client, a, health + "/timeline", {"owner": public(kid), "target": ""})

    shared = board()["items"]
    assert [x["value"] for x in shared] == ["虚构随访"]
    record_id = str(uuid4())
    payload = json.dumps(
        {
            "author": public(kid),
            "body": "周末露营",
            "time": "2026-12-23T09:00:00",
            "subject": "自己",
            "date": False,
        }
    )
    diary = {"kind": "diary", "record": record_id, "version": 0, "payload": payload}
    assert (
        client.put(
            "/v1/me/records", headers=bearer(kid), json={"importing": False, "items": [diary]}
        ).status_code
        == 200
    )
    readers = client.get("/v1/child-works", headers=bearer(kid)).json()["readers"]
    target = next(r for r in readers if r["publicId"] == public(a))
    ticket = {"ticket": str(uuid4())}
    post(
        client,
        kid,
        "/v1/excerpts/send",
        ticket
        | {"record": record_id, "version": 1, "paragraph": 0, "text": "周末露营", "reader": target},
    )
    assert post(client, a, "/v1/excerpts/open", ticket)["text"] == "周末露营"
    interests = "/v1/interests"

    def picks(user):
        return client.get(interests, headers=bearer(user)).json()["received"]

    item = {"ticket": str(uuid4()), "text": "虚构精选", "reader": target}
    post(client, kid, interests, item)
    post(client, kid, interests, item)
    assert [r["text"] for r in picks(a)] == ["虚构精选"]
    assert not picks(b)
    key = {"ticket": item["ticket"]}
    post(client, b, interests + "/revoke", key, 404)

    def impact():
        return client.get("/v1/bindings/independent", headers=bearer(kid)).json()["items"][0]

    pick_preview = impact()
    assert "家庭精选" in str(pick_preview["management"]) and item["text"] not in str(pick_preview)
    perms = "/v1/family-permissions"
    choices = client.get("/v1/assistance", headers=bearer(kid)).json()["items"]
    choice = next(x for x in choices if x["kind"] == "家庭精选")
    assert choice["family"] == target["family"] and item["text"] in choice["scope"]
    withdraw_pick = {"token": choice["token"], "revision": 0, "adjust": True}
    post(client, kid, perms, withdraw_pick)
    post(client, kid, perms, withdraw_pick, 409)
    assert "家庭精选" not in str(impact()["management"])
    post(client, kid, interests + "/revoke", key)
    assert not picks(a)
    post(client, kid, interests, item, 409)
    post(client, kid, interests, item | {"ticket": str(uuid4())})
    old = {
        "ticket": client.get("/v1/growth", headers=bearer(a)).json()["items"][0]["ticket"],
        "activity": "read",
    }
    post(client, a, "/v1/growth", old)
    assert not any(x["kind"].startswith("单项") for x in rows(kid))
    transfer = "/v1/bindings/independent"
    ref = ""
    for u, verb in ((kid, "apply"), (a, "agree"), (b, "agree")):
        preview = client.get(transfer, headers=bearer(u)).json()["items"][0]["preview"]
        ref = post(
            client, u, transfer, {"preview": preview, "ref": ref, "receipt": "", "action": verb}
        )["ref"]

    def pick(u):
        return next(
            x
            for x in rows(u)
            if x["kind"] == "单项协助 · 散步"
            and (u != kid or x["name"] == a["profile"]["nickname"])
        )

    grant = action(pick(kid))
    post(
        client,
        kid,
        "/v1/family-permissions",
        {"token": grant["token"], "revision": 0, "adjust": True},
        409,
    )
    post(client, b, url, grant, 409)
    post(client, kid, url, grant)
    post(client, kid, url, grant, 409)
    post(client, a, "/v1/growth", old, 409)
    post(client, a, "/v1/growth", old | {"activity": "walk"}, 409)
    assert not picks(a)
    post(client, a, "/v1/excerpts/open", ticket, 404)
    assert board()["items"] == shared
    assert not rows(b)
    assert len(rows(a)) == 1
    record = action(pick(a))
    post(client, a, url, record | {"operation": "grant"}, 409)
    post(client, b, url, record, 409)
    post(client, a, url, record)
    post(client, a, url, record, 409)
    stale = action(pick(a))
    post(client, kid, url, action(pick(kid), False))
    post(client, a, url, stale, 409)
    post(client, kid, url, grant, 409)
    assert not rows(a)
    post(client, kid, url, action(pick(kid)))
    post(client, a, url, stale, 409)
    assert not picks(a)
    post(client, a, "/v1/excerpts/open", ticket, 404)
    assert board()["items"] == shared
    assert client.get("/v1/me", headers=bearer(kid)).json() == profile
    with engine.begin() as c:
        assert c.execute(links, p).all() == before
        assert c.scalar(text("select status from care_grants where grant_id=:g"), p) == "stale"
        assert c.execute(
            text(
                "select author,activity from growth_entries join memberships using(member_ref) where person_id=:p order by created_at"
            ),
            p,
        ).all() == [(p["a"], "read"), (p["a"], "walk")]
    # A new choice supersedes the previous one across activities.
    previous = action(pick(a))
    reading = next(
        x
        for x in rows(kid)
        if x["name"] == a["profile"]["nickname"] and x["kind"] == "单项协助 · 共读"
    )
    post(client, kid, url, action(reading))
    post(client, a, url, previous, 409)
    (only,) = rows(a)
    assert only["kind"] == "单项协助 · 共读"
    with engine.begin() as c:
        c.execute(
            text("update families set roster_version=roster_version+1 where family_id=:f"),
            {"f": only["family"]},
        )
    post(client, a, url, action(only), 409)
    assert not rows(a)
