from sqlalchemy import text

from .support import bearer
from .test_child_roles import actor_id, verify
from .test_invitations import register
from .test_parent_invitations import post

URL = "/v1/bindings/primary"


def setup_family(client, engine, n):
    users = [register(client, n + i) for i in range(4)]
    with engine.begin() as c:
        k, a, b, g = [actor_id(c, u) for u in users]
        p = c.scalar(text("select person_id from people where account_id=:k"), {"k": k})
        values = {"p": p, "a": a, "b": b}
        c.execute(
            text(
                "insert into child_origins(child_id,created_by,birth_date) values(:p,:a,current_date-5000)"
            ),
            values,
        )
        c.execute(
            text(
                "insert into child_managers(child_id,account_id,role) values(:p,:a,'primary'),(:p,:b,'joint')"
            ),
            values,
        )
        for u in (a, g):
            verify(c, p, u)
    return users, values


def test_primary(client, engine):
    (kid, a, b, g), values = setup_family(client, engine, 7561)

    def rows(u):
        return client.get(URL, headers=bearer(u)).json()["items"]

    def act(u, action, status=200):
        return post(client, u, URL, {"action": action, "ref": ref}, status)

    ref = rows(a)[0]["ref"]
    act(b, "apply", 409)
    act(a, "apply")
    ref = rows(b)[0]["ref"]
    act(b, "deny")
    act(g, "agree", 409)
    ref = rows(a)[0]["ref"]
    act(a, "apply")
    ref = rows(g)[0]["ref"]
    with engine.begin() as c:
        c.execute(text("update guardian_verifications set version=2 where child_id=:p"), values)
    act(g, "agree", 409)
    ref = rows(a)[0]["ref"]
    act(a, "apply")
    ref = rows(b)[0]["ref"]
    act(b, "agree")
    act(b, "agree", 409)
    assert act(g, "agree")["state"] == "waiting"
    credential = text(
        "select authorization_ref from child_managers where child_id=:p and account_id=:b"
    )
    with engine.begin() as c:
        old = c.scalar(credential, values)
    assert act(kid, "agree")["state"] == "done"
    with engine.begin() as c:
        new = c.scalar(credential, values)
        assert old and new and old != new
    assert not rows(a)
    act(b, "protect", 409)
    ref = rows(b)[0]["ref"]
    assert act(b, "protect")["state"] == "protected"
    with engine.begin() as c:
        assert (
            c.scalar(
                text("select account_id from child_managers where child_id=:p and ends_at is null"),
                values,
            )
            == values["b"]
        )


def test_unbound_cancel_and_race(client, engine):
    from concurrent.futures import ThreadPoolExecutor

    (_, a, b, g), v = setup_family(client, engine, 7571)
    with engine.begin() as c:
        c.execute(text("update people set account_id=null where person_id=:p"), v)

    def apply():
        ref = client.get(URL, headers=bearer(a)).json()["items"][0]["ref"]
        return post(client, a, URL, {"action": "apply", "ref": ref})["ref"]

    ref = apply()
    post(client, a, URL, {"action": "cancel", "ref": ref})
    post(client, b, URL, {"action": "agree", "ref": ref}, 409)
    ref = apply()

    def agree(u):
        return post(client, u, URL, {"action": "agree", "ref": ref})["state"]

    with ThreadPoolExecutor(2) as pool:
        assert sorted(pool.map(agree, [b, g])) == ["done", "waiting"]
