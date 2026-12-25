from concurrent.futures import ThreadPoolExecutor
from datetime import UTC, datetime, timedelta
from uuid import uuid4

import pytest

from .conftest import isolated_database
from .test_care_grants import GRANTS, answer, bootstrap, items, request_for
from .test_feeding import target
from .test_parent_invitations import post
from .test_stop_care import stop

WRITE = "/v1/sleep-start"
READ = "/v1/sleep-current"


@pytest.fixture(scope="module")
def engine():
    # 独立库隔离其他套件按年龄等参数动态生成的虚构账号。
    with isolated_database() as db:
        yield db


def sleep(key, days=0):
    return {
        "target": key,
        "occurred": (datetime.now(UTC) - timedelta(days=days)).isoformat(),
        "requestId": str(uuid4()),
    }


def test_sleep_concurrent(client, engine):
    owner, partner, gran = bootstrap(client, engine, 8671)
    key = target(items(client, owner, "/v1/managed-children")[0])
    post(client, partner, READ, {"target": key}, 404)
    grant = post(client, owner, GRANTS, request_for(client, owner, gran))
    token = grant["grantId"]
    post(client, gran, WRITE, sleep(token), 409)
    answer(client, gran, grant)
    post(client, gran, WRITE, sleep(token, 1), 409)
    post(client, gran, WRITE, sleep(token) | {"author": "代签"}, 422)
    pairs = [(gran, sleep(token)), (owner, sleep(key))]
    with ThreadPoolExecutor(2) as pool:
        replies = list(pool.map(lambda p: post(client, p[0], WRITE, p[1]), pairs))
    assert sorted(r["conflict"] for r in replies) == [False, True]
    i = next(i for i, r in enumerate(replies) if not r["conflict"])
    user, body = pairs[i]
    assert replies[0]["items"] == replies[1]["items"]
    assert replies[i]["items"][0]["author"] == user["profile"]["nickname"]
    assert post(client, user, WRITE, body) == replies[i]
    post(client, user, WRITE, body | {"occurred": sleep(key)["occurred"]}, 409)
    stop(client, owner, grant)
    post(client, gran, WRITE, pairs[0][1], 409)
    post(client, gran, READ, {"target": token}, 409)


def test_overnight(client, engine):
    owner, _, gran = bootstrap(client, engine, 8675)
    key = target(items(client, owner, "/v1/managed-children")[0])
    body = sleep(key, 1)
    row = post(client, owner, WRITE, body)
    assert datetime.fromisoformat(row["items"][0]["occurred"]) == datetime.fromisoformat(
        body["occurred"]
    )
    for category in ("food", "sleep"):
        grant = post(client, owner, GRANTS, request_for(client, owner, gran, "view", category))
        answer(client, gran, grant)
        token = grant["grantId"]
        if category == "food":
            post(client, gran, READ, {"target": token}, 404)
        else:
            assert not post(client, gran, READ, {"target": token})["items"]
            post(client, gran, WRITE, sleep(token), 403)
        stop(client, owner, grant)


def test_expiry_while_waiting(client, engine):
    from time import monotonic
    from time import sleep as pause

    from sqlalchemy import text

    owner, _, gran = bootstrap(client, engine, 8950)
    grant = post(client, owner, GRANTS, request_for(client, owner, gran))
    answer(client, gran, grant)
    pending = sleep(grant["grantId"])
    with engine.begin() as conn:
        child = conn.scalar(
            text(
                "update care_grants set ends_at=clock_timestamp()+interval '2 seconds' where grant_id=:id returning child_id"
            ),
            {"id": grant["grantId"]},
        )
    with ThreadPoolExecutor(1) as pool:
        with engine.begin() as conn:
            conn.execute(
                text("select pg_advisory_xact_lock(hashtextextended(:key,0))"),
                {"key": f"sleep:{child}"},
            )
            future = pool.submit(post, client, gran, WRITE, pending, 409)
            deadline = monotonic() + 2
            while not conn.scalar(
                text("select count(*) from pg_locks where locktype='advisory' and not granted")
            ):
                assert monotonic() < deadline
                pause(0.02)
            pause(2.1)
        future.result()
    with engine.begin() as conn:
        assert not conn.scalar(
            text("select count(*) from sleep_starts where child_id=:c"), {"c": child}
        )


def test_same_names_and_manager_expiry(client, engine):
    from sqlalchemy import text

    from .test_care_grants import SAMPLE
    from .test_child_registration import CREATE, form
    from .test_parent_invitations import home

    owner, _, gran = bootstrap(client, engine, 8684)
    grant = post(client, owner, GRANTS, request_for(client, owner, gran))
    answer(client, gran, grant)
    token = grant["grantId"]
    post(client, gran, SAMPLE, {"grantId": token, "category": "sleep", "requestId": str(uuid4())})
    assert post(client, gran, READ, {"target": token})["items"] == []
    first = post(client, gran, WRITE, sleep(token))
    assert first["items"][0]["author"] == gran["profile"]["nickname"]
    post(client, owner, CREATE, form(client, engine, owner, home(client, owner)))
    a, b = items(client, owner, "/v1/managed-children")
    assert a["childName"] == b["childName"]
    keys = [target(a), target(b)]
    rows = [post(client, owner, READ, {"target": key}) for key in keys]
    assert rows.count(first) == 1
    key = keys[1 - rows.index(first)]
    body = sleep(key)
    assert not post(client, owner, WRITE, body)["conflict"]
    with engine.begin() as c:
        c.execute(
            text("update child_managers set ends_at=now() where authorization_ref=:auth"),
            {"auth": key.split("/")[-1]},
        )
    post(client, owner, READ, {"target": key}, 404)
    post(client, owner, WRITE, body, 404)
