from concurrent.futures import ThreadPoolExecutor
from datetime import UTC, datetime
from time import monotonic, sleep
from uuid import uuid4

import pytest
from alembic import command
from alembic.config import Config
from sqlalchemy import text

from .conftest import isolated_database
from .test_care_grants import GRANTS, answer, bootstrap, items, request_for
from .test_child_roles import actor_id
from .test_feeding import target
from .test_parent_invitations import post


@pytest.fixture(scope="module")
def engine():
    with isolated_database() as db:
        yield db


def refuse_downgrade(engine):
    with pytest.raises(RuntimeError, match="已有同步用药或撤销编号"), engine.begin() as c:
        cfg = Config("alembic.ini")
        cfg.attributes["connection"] = c
        command.downgrade(cfg, "0082")


def test_tombstone_blocks_downgrade(client, engine):
    owner, _, _ = bootstrap(client, engine, 9671)
    key = target(items(client, owner, "/v1/managed-children")[0])
    post(client, owner, "/v1/medication-withdraw", {"target": key, "id": str(uuid4())})
    with engine.begin() as c:
        assert c.scalar(text("select count(*) from medication_shares where name is null")) == 1
    refuse_downgrade(engine)


def test_medication_sync(client, engine):
    owner, partner, gran = bootstrap(client, engine, 9187)
    scope = {"target": target(items(client, owner, "/v1/managed-children")[0])}
    read = "/v1/medication-history"
    write = "/v1/medication-share"
    undo = "/v1/medication-withdraw"
    key = scope | {"id": str(uuid4())}
    now = datetime.now(UTC).isoformat()
    body = key | {"occurred": now, "confirmed": now, "name": "虚构甲"}
    post(client, owner, write, body | {"name": "甲\x00"}, 409)
    post(client, partner, read, scope, 404)
    post(client, partner, write, body, 404)
    grant = post(client, owner, GRANTS, request_for(client, owner, gran, category="food"))
    answer(client, gran, grant)
    post(client, gran, read, {"target": grant["grantId"]}, 404)
    with ThreadPoolExecutor(2) as pool:
        a, b = pool.map(lambda _: post(client, owner, write, body), range(2))
    assert a == b and len(a["items"]) == 1
    post(client, owner, write, body | {"name": "改写"}, 409)
    withdrawn = post(client, owner, undo, key)
    assert withdrawn["items"][0]["withdrawn"]
    assert post(client, owner, undo, key) == withdrawn
    post(client, owner, write, body, 409)
    early = key | {"id": str(uuid4())}
    post(client, owner, undo, early)
    post(client, owner, write, body | early, 409)
    assert post(client, owner, read, scope) == withdrawn
    refuse_downgrade(engine)


@pytest.mark.parametrize("kind", ["manager", "session"])
def test_expiry_behind_lock(client, engine, kind):
    owner, _, _ = bootstrap(client, engine, 9230 + 10 * ["manager", "session"].index(kind))
    target_id = target(items(client, owner, "/v1/managed-children")[0])
    body = {
        "target": target_id,
        "id": str(uuid4()),
        "name": "测试甲",
        "occurred": "2025-01-01T00:00:00Z",
        "confirmed": "2025-01-01T00:00:00Z",
    }
    with engine.begin() as c:
        actor = actor_id(c, owner)
        if kind == "manager":
            c.execute(
                text(
                    "update child_managers set ends_at=clock_timestamp()+interval '2 seconds' where account_id=:a"
                ),
                {"a": actor},
            )
        else:
            c.execute(
                text(
                    "update device_sessions set expires_at=clock_timestamp()+interval '2 seconds' where account_id=:a"
                ),
                {"a": actor},
            )
    with ThreadPoolExecutor(1) as pool:
        with engine.begin() as c:
            c.execute(
                text("select pg_advisory_xact_lock(hashtextextended(:k,0))"),
                {"k": f"med:{actor}:{body['id']}"},
            )
            f = pool.submit(
                post, client, owner, "/v1/medication-share", body, 404 if kind == "manager" else 401
            )
            deadline = monotonic() + 2
            while not c.scalar(
                text("select count(*) from pg_locks where locktype='advisory' and not granted")
            ):
                assert monotonic() < deadline
                sleep(0.02)
            sleep(2.1)
        f.result()
    with engine.begin() as c:
        assert not c.scalar(
            text("select count(*) from medication_shares where author_id=:a"), {"a": actor}
        )


def test_joint_same_id_distinct_authors(client, engine):
    from .test_parent_invitations import decide, joint

    a, b, ref, _ = joint(client, engine, 9631)
    decide(client, b, ref, "accept_joint")
    decide(client, b, ref, "approve")
    assert decide(client, a, ref, "approve")["status"] == "accepted"
    scopes = [{"target": target(items(client, u, "/v1/managed-children")[0])} for u in (a, b)]
    now = datetime.now(UTC).isoformat()
    fact = {"occurred": now, "confirmed": now, "name": "虚构乙", "id": str(uuid4())}
    write = "/v1/medication-share"
    read = "/v1/medication-history"
    post(client, b, write, fact | scopes[0], 404)
    with ThreadPoolExecutor(2) as pool:
        list(pool.map(lambda u, scope: post(client, u, write, fact | scope), (a, b), scopes))
    rows = post(client, a, read, scopes[0])["items"]
    assert sorted(r["mine"] for r in rows) == [False, True]
    post(client, a, "/v1/medication-withdraw", scopes[0] | {"id": fact["id"]})
    rows = post(client, b, read, scopes[1])["items"]
    assert len(rows) == 2 and all(bool(r["withdrawn"]) != r["mine"] for r in rows)
    with engine.begin() as conn:
        conn.execute(
            text("update child_managers set suspended_at=now() where account_id=:a"),
            {"a": actor_id(conn, b)},
        )
    post(client, b, read, scopes[1], 404)
    post(client, b, write, fact | scopes[1], 404)
