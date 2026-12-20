from concurrent.futures import ThreadPoolExecutor

import pytest
from sqlalchemy import text

from .support import bearer
from .test_child_registration import context
from .test_child_roles import actor_id, verify
from .test_invitations import register
from .test_parent_invitations import home, post, public
from .test_solo import SOLO, permit

URL = "/v1/home-joins"


def listing(client, user):
    return client.get(URL, headers=bearer(user)).json()


def setup_join(client, engine, n, managed=True):
    admin, manager, guardian = [register(client, n + i) for i in range(3)]
    for user in [admin, manager]:
        post(client, user, SOLO, permit(engine, user))
    with engine.begin() as c:
        kid = c.scalar(
            text("select child_id from child_managers where account_id=:a"),
            {"a": actor_id(c, manager)},
        )
        verify(c, kid, actor_id(c, guardian))
        verify(c, kid, actor_id(c, manager))
        if not managed:
            c.execute(
                text("update people set account_id=null where account_id=:a"),
                {"a": actor_id(c, guardian)},
            )
            c.execute(
                text("update people set account_id=:a where person_id=:k"),
                {"a": actor_id(c, guardian), "k": kid},
            )
    body = context(home(client, admin)) | {
        "managed": managed,
        "publicId": public(manager if managed else guardian),
    }
    post(client, admin, URL, body)
    ref = listing(client, admin)["items"][0]["ref"]
    return admin, manager, guardian, kid, ref


def act(client, user, ref, action, authorization="", status=200):
    return post(
        client,
        user,
        URL + "/decision",
        {"ref": ref, "action": action, "authorization": authorization},
        status,
    ).get("status")


def test_unanimous(client, engine):
    a, m, g, k, r = setup_join(client, engine, 8100)
    assert not listing(client, g)["items"]
    act(client, m, r, "select", str(k), 409)
    act(client, m, r, "select", listing(client, a)["choices"][0]["authorization"], 409)
    assert (
        act(client, m, r, "select", listing(client, m)["choices"][0]["authorization"]) == "review"
    )
    act(client, a, r, "approve", status=409)
    assert len(home(client, a)["children"]) == 1
    with ThreadPoolExecutor(2) as pool:
        assert sorted(pool.map(lambda u: act(client, u, r, "approve"), [g, m])) == [
            "joined",
            "review",
        ]
    act(client, g, r, "approve", status=409)
    assert len(home(client, a)["children"]) == 2
    assert len(home(client, m)["children"]) == 1
    with engine.connect() as c:
        for table, count in [("memberships", 2), ("child_managers", 1), ("parent_links", 1)]:
            key = "person_id" if table == "memberships" else "child_id"
            assert c.scalar(text(f"select count(*) from {table} where {key}=:k"), {"k": k}) == count


@pytest.mark.parametrize("mode", ["oppose", "version", "suspended", "ended", "missing", "expired"])
def test_stop(client, engine, mode):
    a, m, g, k, r = setup_join(
        client,
        engine,
        8200 + 10 * ["oppose", "version", "suspended", "ended", "missing", "expired"].index(mode),
    )
    auth = listing(client, m)["choices"][0]["authorization"]
    if mode == "missing":
        with engine.begin() as c:
            c.execute(text("delete from guardian_verifications where child_id=:k"), {"k": k})
        assert act(client, m, r, "select", auth) == "stale"
        return
    assert act(client, m, r, "select", auth) == "review"
    assert act(client, m, r, "approve") == "review"
    act(client, m, r, "approve", status=409)
    if mode == "oppose":
        assert act(client, g, r, "oppose") == "stopped"
    else:
        stmt = {
            "version": "update guardian_verifications set version=2 where child_id=:k",
            "suspended": "update guardian_verifications set state='suspended' where child_id=:k",
            "ended": "update child_managers set ends_at=now() where child_id=:k",
            "expired": "update child_home_joins set expires=now() where child_id=:k",
        }[mode]
        with engine.begin() as c:
            c.execute(text(stmt), {"k": k})
        assert act(client, g, r, "approve") == "stale"
    assert len(home(client, a)["children"]) == 1
    assert len(home(client, m)["children"]) == 1


def test_self(client, engine):
    a, m, g, _k, r = setup_join(client, engine, 8300, False)
    act(client, m, r, "accept", status=409)
    assert not listing(client, m)["choices"]
    assert act(client, g, r, "accept") == "joined"
    assert len(home(client, a)["children"]) == 2


def test_account_conflict_preserves_original(client, engine):
    a, m, g, k, r = setup_join(client, engine, 8400, False)
    with engine.begin() as c:
        identity = actor_id(c, g)
        c.execute(text("update people set account_id=null where person_id=:k"), {"k": k})
        c.execute(
            text("update people set account_id=:a where nickname='家人8402'"), {"a": identity}
        )
    item = listing(client, g)["items"][0]
    assert item["status"] == "stale" and "小满" not in item["title"]
    assert act(client, g, r, "accept") == "stale"
    assert len(home(client, m)["children"]) == len(home(client, a)["children"]) == 1


def test_invitation_replay_and_cancel(client, engine):
    a, m, g, k, r = setup_join(client, engine, 8410)
    body = context(home(client, a)) | {"managed": True, "publicId": public(m)}
    post(client, a, URL, body, 409)
    post(client, g, URL, body, 404)
    post(client, a, URL, body | {"childId": str(k)}, 422)
    act(client, g, r, "cancel", status=409)
    assert act(client, m, r, "cancel") == "stopped"
    act(client, m, r, "select", listing(client, m)["choices"][0]["authorization"], 409)
    post(client, a, URL, body)
    assert listing(client, m)["items"][0]["ref"] != r


def test_qualification_change_on_refresh(client, engine):
    a, m, g, k, r = setup_join(client, engine, 8420)
    act(client, m, r, "select", listing(client, m)["choices"][0]["authorization"])
    with engine.begin() as c:
        c.execute(
            text(
                "update guardian_verifications set version=version+1 where child_id=:k and account_id=:a"
            ),
            {"k": k, "a": actor_id(c, g)},
        )
    assert not listing(client, g)["items"]
    assert listing(client, m)["items"][0]["status"] == "stale"
    assert act(client, m, r, "approve") == "stale"
    assert len(home(client, a)["children"]) == 1
