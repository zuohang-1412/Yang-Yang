from concurrent.futures import ThreadPoolExecutor
from datetime import UTC, datetime, timedelta
from time import sleep as wait

import pytest
from sqlalchemy import text

from .conftest import isolated_database
from .test_care_grants import GRANTS, answer, bootstrap, items, request_for
from .test_feeding import READ, WRITE, feed, target
from .test_parent_invitations import post
from .test_sleep import sleep
from .test_stop_care import stop


@pytest.fixture(scope="module")
def engine():
    with isolated_database() as db:
        yield db


def test_handoff(client, engine):
    owner, other, gran = bootstrap(client, engine, 9741)
    key = target(items(client, owner, "/v1/managed-children")[0])
    now = datetime.now(UTC)

    def ago(minutes):
        return (now - timedelta(minutes=minutes)).isoformat()

    for n in (61, 30):
        post(client, owner, WRITE, feed(key) | {"occurred": ago(n)})
    body = request_for(client, owner, gran, category="food") | {
        "historyMs": int((now.timestamp() - 3600) * 1000)
    }
    with ThreadPoolExecutor(2) as pool:
        grant, retry = pool.map(lambda _: post(client, owner, GRANTS, body), range(2))
    assert grant == retry
    post(client, owner, GRANTS, body | {"historyMs": 0}, 409)
    scope = {"target": grant["grantId"]}
    preview = {"target": "preview:" + scope["target"]}
    expected = post(client, owner, READ, preview)
    assert len(expected["items"]) == 1
    post(client, other, READ, preview, 404)
    post(client, gran, READ, preview, 404)
    post(client, owner, WRITE, feed(preview["target"]), 403)
    post(client, gran, READ, scope, 409)
    answer(client, gran, grant, take=False)
    assert post(client, gran, READ, scope) == expected
    post(client, gran, "/v1/sleep-current", scope, 404)
    post(client, gran, WRITE, feed(scope["target"]) | {"occurred": ago(5)}, 409)
    take = {"grantId": scope["target"]}
    post(client, gran, WRITE, feed(scope["target"]), 409)
    post(client, owner, GRANTS + "/take", take, 404)
    first = post(client, gran, GRANTS + "/take", take)
    assert first["takenAt"] and first == post(client, gran, GRANTS + "/take", take)
    post(client, gran, WRITE, feed(scope["target"]) | {"occurred": ago(5)}, 409)
    saved = post(client, gran, WRITE, feed(scope["target"]))
    assert len(saved["items"]) == 2 and saved == post(client, owner, READ, preview)
    stop(client, owner, grant)
    post(client, gran, READ, scope, 409)
    post(client, owner, READ, preview, 409)


def test_shift_lock(client, engine):
    owner, _, gran = bootstrap(client, engine, 9744)
    key = target(items(client, owner, "/v1/managed-children")[0])
    now = datetime.now(UTC)
    earlier = (now - timedelta(minutes=20)).isoformat()
    post(client, owner, "/v1/sleep-start", sleep(key) | {"occurred": earlier})
    body = request_for(client, owner, gran) | {"historyMs": int((now.timestamp() - 3600) * 1000)}
    grant = post(client, owner, GRANTS, body)
    answer(client, gran, grant, take=False)
    token = grant["grantId"]
    actual = post(client, gran, "/v1/sleep-current", {"target": token})
    assert actual == post(client, owner, "/v1/sleep-current", {"target": "preview:" + token})
    post(client, gran, GRANTS + "/take", {"grantId": token})
    wake = sleep(token) | {"sleepId": actual["items"][0]["sleepId"]}
    post(client, gran, "/v1/sleep-end", wake | {"occurred": earlier}, 409)
    assert len(post(client, gran, "/v1/sleep-end", wake)["history"]) == 1
    with ThreadPoolExecutor(2) as pool:
        with engine.begin() as conn:
            conn.execute(
                text(
                    "update care_grants set ends_at=clock_timestamp()+interval '0.5 second' where grant_id=:id"
                ),
                {"id": token},
            )
            a = pool.submit(post, client, gran, "/v1/sleep-current", {"target": token}, 409)
            b = pool.submit(post, client, gran, "/v1/sleep-start", sleep(token), 409)
            wait(0.7)
        a.result()
        b.result()
    post(client, gran, GRANTS + "/take", {"grantId": token}, 409)
    assert items(client, owner, "/v1/care-options")[0]["recipients"]


def test_legacy_upgrade():
    from alembic import command
    from alembic.config import Config
    from fastapi.testclient import TestClient

    from yangyang.main import create_app

    with isolated_database() as db, TestClient(create_app(engine=db)) as c:
        owner, _, gran = bootstrap(c, db, 9753)
        body = request_for(c, owner, gran, category="food")
        grant = post(c, owner, GRANTS, body)
        assert grant["historyMs"] > 0
        answer(c, gran, grant, take=False)
        record = feed(grant["grantId"])
        post(c, gran, WRITE, record, 409)
        cfg = Config("alembic.ini")
        with pytest.raises(RuntimeError, match="已有换班邀请"), db.begin() as conn:
            cfg.attributes["connection"] = conn
            command.downgrade(cfg, "0083")
        with db.begin() as conn:
            cfg.attributes["connection"] = conn
            conn.execute(text("update care_grants set history_from=null"))
            command.downgrade(cfg, "0083")
            assert conn.scalar(text("select count(*) from care_grants")) == 1
            command.upgrade(cfg, "head")
        old = post(c, owner, GRANTS, body)
        assert old["historyMs"] == 0 and old["grantId"] == grant["grantId"]
        assert len(post(c, gran, WRITE, record)["items"]) == 1
        explicit = request_for(c, owner, gran) | {"historyMs": 0}
        normal = post(c, owner, GRANTS, explicit)
        assert normal == post(c, owner, GRANTS, explicit)
        answer(c, gran, normal, take=False)
        post(c, gran, "/v1/sleep-start", sleep(normal["grantId"]), 409)


def test_hidden_merge_and_expired_owner(client, engine):
    owner, _, gran = bootstrap(client, engine, 9761)
    key = target(items(client, owner, "/v1/managed-children")[0])
    now = datetime.now(UTC)

    def entry(minutes):
        return feed(key) | {"occurred": (now - timedelta(minutes=minutes)).isoformat()}

    original = post(client, owner, WRITE, entry(61))["items"][0]
    post(client, owner, WRITE, entry(59) | {"decision": "merge", "candidate": original["id"]})
    grant = post(
        client,
        owner,
        GRANTS,
        request_for(client, owner, gran, "view", "food")
        | {"historyMs": int((now.timestamp() - 3600) * 1000)},
    )
    answer(client, gran, grant)
    scope = {"target": grant["grantId"]}
    preview = {"target": "preview:" + grant["grantId"]}
    visible = post(client, gran, READ, scope)
    assert visible == post(client, owner, READ, preview)
    assert len(visible["items"]) == 1 and original["id"] not in str(visible)
    post(client, gran, WRITE, feed(scope["target"]), 403)
    with engine.begin() as conn:
        conn.execute(
            text("update child_managers set ends_at=now() where authorization_ref=:auth"),
            {"auth": key.split("/")[-1]},
        )
    post(client, gran, READ, scope, 409)
    post(client, owner, READ, preview, 409)
    assert items(client, gran) == []
