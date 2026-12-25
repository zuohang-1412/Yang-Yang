from concurrent.futures import ThreadPoolExecutor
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
from .test_sleep import sleep as event
from .test_stop_care import stop

READ = "/v1/bowel-history"
WRITE = "/v1/bowel-record"


@pytest.fixture(scope="module")
def engine():
    with isolated_database() as db:
        yield db


def test_private_history_and_replay(client, engine):
    owner, partner, elder = bootstrap(client, engine, 8231)
    key = target(items(client, owner, "/v1/managed-children")[0])
    body = event(key) | {"note": "仅代管人"}
    post(client, owner, WRITE, body | {"author": "替签"}, 422)
    post(client, owner, WRITE, body | {"note": "字" * 201}, 422)
    post(client, owner, WRITE, event(key, -1) | {"note": ""}, 409)
    with ThreadPoolExecutor(2) as pool:
        results = list(pool.map(lambda _: post(client, owner, WRITE, body), range(2)))
    assert results[0] == results[1]
    (row,) = results[0]["items"]
    assert row["author"] == owner["profile"]["nickname"]
    assert row["note"] == body["note"]
    post(client, owner, WRITE, body | {"note": ""}, 409)
    post(client, owner, WRITE, body | {"target": "self"}, 409)
    for who in (partner, elder, owner):
        assert not post(client, who, READ, {"target": "self"})["items"]
    private = post(client, owner, WRITE, event("self") | {"note": "私人"})
    assert private != results[0]
    assert not post(client, partner, READ, {"target": "self"})["items"]
    assert post(client, owner, READ, {"target": key}) == results[0]
    for category in ("sleep", "food"):
        grant = post(client, owner, GRANTS, request_for(client, owner, elder, category=category))
        answer(client, elder, grant)
        # The local medication page checks this roster, even after a care invitation.
        for actor in (partner, elder):
            assert not items(client, actor, "/v1/managed-children")
        for who, k in (
            (elder, grant["grantId"]),
            (partner, key),
            (elder, key),
            (owner, str(uuid4()) + key[36:]),
        ):
            post(client, who, READ, {"target": k}, 404)
            post(client, who, WRITE, body | {"target": k}, 404)
        stop(client, owner, grant)
    with engine.begin() as c:
        c.execute(
            text("update child_managers set ends_at=now() where authorization_ref=:auth"),
            {"auth": key.split("/")[-1]},
        )
    assert not items(client, owner, "/v1/managed-children")
    post(client, owner, READ, {"target": key}, 404)
    post(client, owner, WRITE, body, 404)
    assert post(client, owner, READ, {"target": "self"}) == private
    with pytest.raises(RuntimeError, match="拒绝降级"), engine.begin() as c:
        cfg = Config("alembic.ini")
        cfg.attributes["connection"] = c
        command.downgrade(cfg, "0076")


@pytest.mark.parametrize("kind", ["self", "manager", "session"])
def test_expiry_behind_lock(client, engine, kind):
    owner, _, _ = bootstrap(client, engine, 8270 + 10 * ["self", "manager", "session"].index(kind))
    target_id = (
        "self" if kind == "self" else target(items(client, owner, "/v1/managed-children")[0])
    )
    body = event(target_id) | {"note": ""}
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
                {"k": f"bowel:{actor}:{body['requestId']}"},
            )
            f = pool.submit(post, client, owner, WRITE, body, 404 if kind == "manager" else 401)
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
            text("select count(*) from bowel_records where author_id=:a"), {"a": actor}
        )


def test_concurrent_conflicting_payloads(client, engine):
    from .support import bearer

    owner, _, _ = bootstrap(client, engine, 8310)
    body = event("self")

    def submit(note):
        return client.post(WRITE, json=body | {"note": note}, headers=bearer(owner))

    with ThreadPoolExecutor(2) as pool:
        replies = list(pool.map(submit, ["备注甲", "备注乙"]))
    assert sorted(reply.status_code for reply in replies) == [200, 409]
    (row,) = post(client, owner, READ, {"target": "self"})["items"]
    assert row["note"] == ("备注甲" if replies[0].status_code == 200 else "备注乙")
