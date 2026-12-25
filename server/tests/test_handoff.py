from concurrent.futures import ThreadPoolExecutor
from datetime import UTC, datetime, timedelta
from time import sleep as wait
from uuid import uuid4

import pytest
from sqlalchemy import text

from .conftest import isolated_database
from .test_care_grants import GRANTS, answer, bootstrap, items, request_for
from .test_feeding import READ, WRITE, feed, target
from .test_parent_invitations import post
from .test_sleep import sleep
from .test_stop_care import stop


@pytest.fixture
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
    link = {"grantId": grant["grantId"]}
    checklist = "/v1/care-checklist"
    preview_list = post(client, owner, checklist, link)
    assert len(preview_list["items"]) == 2 and "虚构早餐" not in str(preview_list)
    (item,) = [row for row in preview_list["items"] if not row["todo"]]
    assert item["key"] == "feed:" + expected["items"][0]["id"]
    sent = post(
        client,
        owner,
        checklist + "/send",
        link | {"version": 0, "selection": [{"key": item["key"]}]},
    )
    post(client, other, READ, preview, 404)
    post(client, gran, READ, preview, 404)
    post(client, owner, WRITE, feed(preview["target"]), 403)
    post(client, gran, READ, scope, 409)
    answer(client, gran, grant, take=False)
    assert post(client, gran, READ, scope) == expected
    assert post(client, gran, checklist, link) == sent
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
    checklist = "/v1/care-checklist"
    selection = {
        "grantId": token,
        "version": 0,
        "selection": [{"key": f"finished:{wake['sleepId']}"}],
    }
    sent = post(client, owner, checklist + "/send", selection)
    assert sent["sent"]
    assert post(client, gran, checklist, {"grantId": token}) == sent
    (row,) = sent["items"]
    assert datetime.fromisoformat(row["ended"]) == datetime.fromisoformat(wake["occurred"])
    assert datetime.fromisoformat(row["occurred"]) == datetime.fromisoformat(earlier)
    assert "睡了 20 分钟" in row["detail"]
    night = sleep(key) | {
        "sleepId": wake["sleepId"],
        "occurred": (now - timedelta(minutes=15)).isoformat(),
        "resumed": (now - timedelta(minutes=10)).isoformat(),
    }
    path = "/v1/sleep-night"
    post(client, gran, path, night | {"target": token}, 409)
    saved = post(client, owner, path, night)
    assert post(client, owner, path, night) == saved
    post(client, owner, path, night | {"occurred": earlier}, 409)
    post(
        client,
        owner,
        path,
        night
        | {
            "requestId": str(uuid4()),
            "occurred": (now - timedelta(minutes=12)).isoformat(),
            "resumed": (now - timedelta(minutes=7)).isoformat(),
        },
    )
    updated = post(client, gran, checklist, {"grantId": token})
    assert "睡了 12 分钟" in updated["items"][0]["detail"]
    assert "家人9744" in row["detail"] and "家人9746" in row["detail"]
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
    for who in (owner, gran):
        post(client, who, checklist, {"grantId": token}, 409)
    post(client, owner, checklist + "/send", selection, 409)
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
    for actor in (owner, gran):
        post(client, actor, "/v1/care-checklist", {"grantId": grant["grantId"]}, 409)
    assert items(client, gran) == []


def test_checklist(client, engine):
    from alembic import command
    from alembic.config import Config

    owner, other, gran = bootstrap(client, engine, 9781)
    key = target(items(client, owner, "/v1/managed-children")[0])
    post(client, owner, WRITE, feed(key))
    post(client, owner, "/v1/sleep-start", sleep(key))
    grant = post(
        client,
        owner,
        GRANTS,
        request_for(client, owner, gran)
        | {"historyMs": int((datetime.now(UTC).timestamp() - 600) * 1000)},
    )
    scope = {"grantId": grant["grantId"]}
    read = "/v1/care-checklist"
    send = read + "/send"
    before = post(client, owner, read, scope)
    assert len(before["items"]) == 3 and "喂养" not in str(before)
    post(client, other, read, scope, 404)
    post(client, gran, read, scope, 409)
    answer(client, gran, grant, take=False)
    assert post(client, gran, read, scope) == {"items": [], "sent": False, "version": 0}
    post(client, owner, send, scope | {"version": 0, "selection": [{"key": "药箱"}]}, 409)
    body = scope | {
        "version": 0,
        "selection": [{"key": i["key"]} for i in before["items"] if i["key"] != "take"],
    }
    with ThreadPoolExecutor(2) as pool:
        a, b = pool.map(lambda _: post(client, owner, send, body), range(2))
    assert a == b and len(a["items"]) == 2 and sum(i["selected"] for i in a["items"]) == 2
    post(client, owner, send, scope | {"version": 0, "selection": [{"key": "take"}]}, 409)
    post(client, gran, send, body, 404)
    assert post(client, gran, read, scope) == a
    post(client, gran, read + "/candidates", scope, 404)
    choices = post(client, owner, read + "/candidates", scope)
    assert choices["version"] == 1 and len(choices["items"]) == 3
    update = scope | {"version": 1, "selection": [{"key": "take"}]}
    newer = post(client, owner, send, update)
    assert newer["version"] == 2 and len(newer["items"]) == 1
    post(client, owner, send, body, 409)
    assert post(client, gran, read, scope) == newer
    post(client, gran, READ, {"target": grant["grantId"]}, 404)
    post(client, gran, "/v1/medication-history", {"target": grant["grantId"]}, 404)
    with pytest.raises(RuntimeError, match="已有交班清单"), engine.begin() as c:
        cfg = Config("alembic.ini")
        cfg.attributes["connection"] = c
        command.downgrade(cfg, "0084")
    stop(client, owner, grant)
    post(client, gran, read, scope, 409)
    post(client, owner, send, body, 409)
