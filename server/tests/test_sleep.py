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
        post(
            client,
            gran,
            END,
            sleep(token) | {"sleepId": row["items"][0]["sleepId"]},
            404 if category == "food" else 403,
        )
        if category == "food":
            post(client, gran, READ, {"target": token}, 404)
        else:
            assert not post(client, gran, READ, {"target": token})["items"]
            post(client, gran, WRITE, sleep(token), 403)
        stop(client, owner, grant)


@pytest.mark.parametrize("wake", [False, True])
def test_expiry_while_waiting(client, engine, wake):
    from time import monotonic
    from time import sleep as pause

    from sqlalchemy import text

    owner, _, gran = bootstrap(client, engine, 8950 + 10 * wake)
    grant = post(client, owner, GRANTS, request_for(client, owner, gran))
    answer(client, gran, grant)
    pending = sleep(grant["grantId"])
    if wake:
        row = post(client, gran, WRITE, pending)["items"][0]
        pending = sleep(grant["grantId"]) | {"sleepId": row["sleepId"]}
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
            future = pool.submit(post, client, gran, END if wake else WRITE, pending, 409)
            deadline = monotonic() + 2
            while not conn.scalar(
                text("select count(*) from pg_locks where locktype='advisory' and not granted")
            ):
                assert monotonic() < deadline
                pause(0.02)
            pause(2.1)
        future.result()
    with engine.begin() as conn:
        assert conn.scalar(
            text("select count(*) from sleep_starts where child_id=:c and ended is null"),
            {"c": child},
        ) == int(wake)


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
    second = post(client, owner, WRITE, body)
    assert not second["conflict"]
    post(client, owner, END, sleep(key) | {"sleepId": first["items"][0]["sleepId"]}, 409)
    assert post(client, owner, READ, {"target": key}) == second
    pending = sleep(key) | {"sleepId": second["items"][0]["sleepId"]}
    with engine.begin() as c:
        c.execute(
            text("update child_managers set ends_at=now() where authorization_ref=:auth"),
            {"auth": key.split("/")[-1]},
        )
    post(client, owner, READ, {"target": key}, 404)
    post(client, owner, WRITE, body, 404)
    post(client, owner, END, pending, 404)


END = "/v1/sleep-end"


def test_cross_midnight_upgrade():
    from fastapi.testclient import TestClient

    from yangyang.main import create_app

    with isolated_database() as engine, TestClient(create_app(engine=engine)) as client:
        check_cross_midnight(client, engine)


def check_cross_midnight(client, engine):
    from alembic import command
    from alembic.config import Config
    from sqlalchemy import text

    owner, partner, _ = bootstrap(client, engine, 8126)
    key = target(items(client, owner, "/v1/managed-children")[0])
    body = sleep(key, 2)
    body["occurred"] = (
        datetime.fromisoformat(body["occurred"]).replace(hour=15, minute=59).isoformat()
    )
    late = sleep(key, 3)
    cfg = Config("alembic.ini")
    with engine.begin() as c:
        cfg.attributes["connection"] = c
        command.downgrade(cfg, "0075")
        c.execute(
            text("""insert into sleep_starts
        select :id,:family,m.person_id,a.account_id,:req,'昨夜',:key,:stamp,now()
        from memberships m cross join accounts a where m.member_ref=:ref and a.public_id=:public"""),
            {
                "id": uuid4(),
                "family": key.split("/")[0],
                "ref": key.split("/")[1],
                "req": body["requestId"],
                "key": key,
                "stamp": body["occurred"],
                "public": owner["profile"]["yangyangId"],
            },
        )
        command.upgrade(cfg, "head")
    row = post(client, owner, READ, {"target": key})["items"][0]
    wake = sleep(key) | {"sleepId": row["sleepId"]}
    post(client, partner, END, wake, 404)
    post(client, owner, END, wake | {"occurred": late["occurred"]}, 409)
    post(client, owner, END, wake | {"occurred": "2020-01-01T12:00:00"}, 422)
    post(client, owner, END, wake | {"occurred": sleep(key, -1)["occurred"]}, 409)
    assert post(client, owner, READ, {"target": key})["items"] == [row]
    from datetime import timezone

    end = datetime.fromisoformat(body["occurred"]) + timedelta(minutes=3)
    wake["occurred"] = end.astimezone(timezone(timedelta(hours=8))).isoformat()
    state = post(client, owner, END, wake)
    assert not state["items"]
    assert state["history"][0]["author"] == "昨夜"
    assert datetime.fromisoformat(state["history"][0]["ended"]) == end
    with pytest.raises(RuntimeError, match="丢失"), engine.begin() as c:
        cfg.attributes["connection"] = c
        command.downgrade(cfg, "0075")
    assert post(client, owner, READ, {"target": key}) == state
    assert post(client, owner, WRITE, body) == state
    post(client, owner, WRITE, late, 409)
    post(client, owner, WRITE, sleep(key) | {"occurred": body["occurred"]}, 409)
    newer = post(client, owner, WRITE, sleep(key))
    assert newer["items"] and newer["history"] == state["history"]
    assert post(client, owner, END, wake) == newer
    other = wake | {"requestId": str(uuid4())}
    conflict = post(client, owner, END, other)
    assert conflict["conflict"] and conflict["history"][0]["notes"][0]["disputed"]
    assert post(client, owner, END, other) == conflict
    post(client, owner, END, wake | {"sleepId": newer["items"][0]["sleepId"]}, 409)
    assert post(client, owner, READ, {"target": key}) == conflict | {"conflict": False}
    with pytest.raises(RuntimeError, match="结束冲突"), engine.begin() as c:
        cfg.attributes["connection"] = c
        command.downgrade(cfg, "0086")


def test_wake_race(client, engine):
    owner, _, gran = bootstrap(client, engine, 8132)
    key = target(items(client, owner, "/v1/managed-children")[0])
    grant = post(client, owner, GRANTS, request_for(client, owner, gran))
    answer(client, gran, grant)
    token = grant["grantId"]
    row = post(client, owner, WRITE, sleep(key))["items"][0]
    pairs = [(u, sleep(k) | {"sleepId": row["sleepId"]}) for u, k in [(owner, key), (gran, token)]]
    with ThreadPoolExecutor(2) as pool:
        replies = list(pool.map(lambda p: post(client, p[0], END, p[1]), pairs))
    assert sorted(r["conflict"] for r in replies) == [False, True]
    win = next(i for i, r in enumerate(replies) if not r["conflict"])
    latest = post(client, owner, READ, {"target": key})
    assert latest == replies[1 - win] | {"conflict": False}
    (note,) = latest["history"][0]["notes"]
    assert note["disputed"] and note["author"] == pairs[1 - win][0]["profile"]["nickname"]
    assert datetime.fromisoformat(note["occurred"]) == datetime.fromisoformat(
        pairs[1 - win][1]["occurred"]
    )
    assert post(client, *[pairs[1 - win][0], END, pairs[1 - win][1]]) == replies[1 - win]
    assert replies[0]["history"][0]["endAuthor"] == pairs[win][0]["profile"]["nickname"]
    assert post(client, pairs[win][0], END, pairs[win][1]) == latest
    stop(client, owner, grant)
    post(client, gran, END, pairs[1][1], 409)


def test_two_writers_and_recheck(client, engine):
    owner, partner, gran = bootstrap(client, engine, 8155)
    key = target(items(client, owner, "/v1/managed-children")[0])
    now = datetime.now(UTC)
    start = now - timedelta(hours=2)
    row = post(client, owner, WRITE, sleep(key) | {"occurred": start.isoformat()})["items"][0]
    grant = post(
        client,
        owner,
        GRANTS,
        request_for(client, owner, gran)
        | {
            "startsAt": (now - timedelta(hours=1)).isoformat(),
            "historyMs": int(start.timestamp() * 1000),
        },
    )
    token = grant["grantId"]
    answer(client, gran, grant)
    path = "/v1/sleep-night"

    def note(scope, a, b):
        return sleep(scope) | {
            "sleepId": row["sleepId"],
            "occurred": (now - timedelta(minutes=a)).isoformat(),
            "resumed": (now - timedelta(minutes=b)).isoformat(),
        }

    first = note(key, 65, 45)
    second = note(token, 50, 30)
    post(client, partner, path, first, 404)
    post(client, gran, path, note(token, 61, 50), 409)
    post(client, gran, path, note(token, 20, 25), 409)
    post(client, owner, path, first)
    saved = post(client, gran, path, second)
    assert saved == post(client, owner, READ, {"target": key})
    assert [n["author"] for n in saved["items"][0]["notes"]] == [
        x["profile"]["nickname"] for x in (owner, gran)
    ]
    end = sleep(key) | {"sleepId": row["sleepId"]}
    post(client, owner, END, end | {"occurred": second["occurred"]}, 409)
    closed = post(client, owner, END, end)
    assert post(client, gran, path, second) == closed
    stop(client, owner, grant)
    post(client, gran, path, second, 409)
    post(client, gran, path, note(token, 25, 10), 409)
    assert post(client, owner, READ, {"target": key}) == closed


def test_managed_trend_full_history(client, engine):
    owner, partner, gran = bootstrap(client, engine, 8699)
    key = target(items(client, owner, "/v1/managed-children")[0])
    scope = {"target": key}
    path = "/v1/sleep-trend"
    post(client, partner, path, scope, 404)
    grant = post(client, owner, GRANTS, request_for(client, owner, gran))
    post(client, gran, path, {"target": grant["grantId"]}, 404)
    for i in range(32):
        at = datetime.now(UTC) - timedelta(hours=33 - i)
        row = post(client, owner, WRITE, sleep(key) | {"occurred": at.isoformat()})
        post(
            client,
            owner,
            END,
            sleep(key)
            | {
                "occurred": (at + timedelta(minutes=20)).isoformat(),
                "sleepId": row["items"][0]["sleepId"],
            },
        )
    assert len(post(client, owner, READ, scope)["history"]) == 30
    assert len(post(client, owner, path, scope)["history"]) == 32


def test_sibling_sleep_never_retargets_after_regrant(client, engine):
    from sqlalchemy import text

    from .test_care_grants import OPTIONS
    from .test_child_registration import CREATE, form
    from .test_elder_families import joined
    from .test_elder_invitations import draft, respond, send_elder
    from .test_parent_invitations import home

    parent, _, elder = bootstrap(client, engine, 9261)
    post(
        client,
        parent,
        CREATE,
        form(client, engine, parent, home(client, parent)) | {"nickname": "弟弟"},
    )
    invite = send_elder(client, parent, draft(client, parent, elder, index=1))
    assert len(joined(client, elder)[0]["ties"]) == 1
    respond(client, elder, invite)
    ties = joined(client, elder)[0]["ties"]
    first, second = items(client, parent, OPTIONS)
    assert first["childName"] == "豆豆" and second["childName"] == "弟弟"

    def allow(option):
        req = request_for(client, parent, elder) | {"childRef": option["childRef"]}
        grant = post(client, parent, GRANTS, req)
        answer(client, elder, grant)
        return grant

    a = allow(first)
    b = allow(second)
    assert [a["relationId"], b["relationId"]] == [t["relationId"] for t in ties]
    body = sleep(a["grantId"])
    post(client, parent, WRITE, body, 404)
    with ThreadPoolExecutor(2) as pool:
        replies = list(pool.map(lambda _: post(client, elder, WRITE, body), range(2)))
    assert replies[0] == replies[1]
    post(client, elder, WRITE, body | {"target": b["grantId"]}, 409)
    assert not post(client, elder, READ, {"target": b["grantId"]})["items"]
    stop(client, parent, a)
    renewed = allow(first)
    assert renewed["relationId"] == a["relationId"] and renewed["grantId"] != a["grantId"]
    post(client, elder, WRITE, body, 409)
    post(client, elder, WRITE, body | {"target": renewed["grantId"]}, 409)
    with engine.begin() as conn:
        conn.execute(
            text("UPDATE care_grants SET ends_at=now() WHERE grant_id=:id"), {"id": b["grantId"]}
        )
    post(client, elder, WRITE, sleep(b["grantId"]), 409)
