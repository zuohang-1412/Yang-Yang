from concurrent.futures import ThreadPoolExecutor
from datetime import UTC, datetime, timedelta
from uuid import uuid4

import pytest
from sqlalchemy import text

from .test_care_grants import GRANTS, answer, bootstrap, items, request_for
from .test_parent_invitations import post
from .test_stop_care import stop

WRITE = "/v1/feed-record"
READ = "/v1/feed-history"


def target(child):
    return "/".join(child[k] for k in ("familyId", "childRef", "authorizationRef"))


def feed(key, unit="毫升"):
    return {
        "target": key,
        "occurred": datetime.now(UTC).isoformat(),
        "amount": 120,
        "unit": unit,
        "note": "虚构早餐",
        "feeder": "姥姥",
        "requestId": str(uuid4()),
        "decision": "check",
        "candidate": "",
    }


@pytest.mark.parametrize("unit", ["毫升", "分钟"])
def test_feed(client, engine, unit):
    owner, partner, gran = bootstrap(client, engine, 8451 if unit == "毫升" else 8454)
    key = target(items(client, owner, "/v1/managed-children")[0])
    body = feed(key, unit)
    for value in [0, -1, 10001, "1", True]:
        post(client, owner, WRITE, body | {"amount": value}, 422)
    post(client, owner, WRITE, body | {"author": "冒名"}, 422)
    post(client, partner, WRITE, body, 404)
    post(client, partner, READ, {"target": key}, 404)
    with ThreadPoolExecutor(2) as pool:
        first, retry = pool.map(lambda _: post(client, owner, WRITE, body), range(2))
    assert first == retry and len(first["items"]) == 1
    row = first["items"][0]
    assert row["author"] == owner["profile"]["nickname"] and row["feeder"] == "姥姥"
    post(client, owner, WRITE, body | {"note": "改写"}, 409)
    grant = post(client, owner, GRANTS, request_for(client, owner, gran, category="food"))
    scope = {"target": grant["grantId"]}
    post(client, gran, READ, scope, 409)
    answer(client, gran, grant)
    second = feed(scope["target"], unit)
    conflict = post(client, gran, WRITE, second)
    assert conflict["conflict"] == row["id"]
    merged = post(client, gran, WRITE, second | {"decision": "merge", "candidate": row["id"]})
    assert merged["items"][0]["mergedInto"] == row["id"]
    assert merged["items"][0]["author"] == gran["profile"]["nickname"]
    kept = post(
        client,
        gran,
        WRITE,
        feed(scope["target"], unit) | {"decision": "keep", "candidate": row["id"]},
    )
    assert len(kept["items"]) == 3 and not kept["items"][0]["mergedInto"]
    stop(client, owner, grant)
    post(client, gran, WRITE, second, 409)
    post(client, gran, READ, scope, 409)
    assert len(post(client, owner, READ, {"target": key})["items"]) == 3
    with engine.begin() as c:
        c.execute(
            text("update child_managers set ends_at=now() where authorization_ref=:auth"),
            {"auth": key.split("/")[-1]},
        )
    post(client, owner, READ, {"target": key}, 404)
    post(client, owner, WRITE, body, 404)


@pytest.mark.parametrize("unit", ["毫升", "分钟"])
def test_feed_period(client, engine, unit):
    owner, _, gran = bootstrap(client, engine, 8461 if unit == "毫升" else 8464)
    key = target(items(client, owner, "/v1/managed-children")[0])
    now = datetime.now(UTC)
    old = feed(key, unit) | {"occurred": (now - timedelta(minutes=1)).isoformat()}
    ref = post(client, owner, WRITE, old)["items"][0]["id"]
    post(client, owner, WRITE, feed(key, unit) | {"decision": "merge", "candidate": ref})
    for category in ("sleep", "food"):
        grant = post(client, owner, GRANTS, request_for(client, owner, gran, "view", category))
        answer(client, gran, grant)
        token = grant["grantId"]
        if category == "sleep":
            post(client, gran, READ, {"target": token}, 404)
        else:
            visible = post(client, gran, READ, {"target": token})
            assert len(visible["items"]) == 1 and ref not in str(visible)
            post(client, gran, WRITE, feed(token, unit), 403)
        stop(client, owner, grant)


@pytest.mark.parametrize("unit", ["毫升", "分钟"])
def test_offline_food_recheck_and_concurrent_conflict(client, engine, unit):
    owner, _, gran = bootstrap(client, engine, 8471 if unit == "分钟" else 8491)
    key = target(items(client, owner, "/v1/managed-children")[0])
    grant = post(client, owner, GRANTS, request_for(client, owner, gran, category="food"))
    answer(client, gran, grant)
    token = grant["grantId"]
    pending = feed(token, unit)
    post(
        client,
        gran,
        WRITE,
        pending | {"occurred": (datetime.now(UTC) - timedelta(days=1)).isoformat()},
        409,
    )
    post(client, gran, WRITE, pending | {"unit": "秒"}, 422)
    with ThreadPoolExecutor(2) as pool:
        submissions = [(owner, feed(key, unit)), (gran, pending)]
        replies = list(pool.map(lambda pair: post(client, pair[0], WRITE, pair[1]), submissions))
    assert sum(bool(result["conflict"]) for result in replies) == 1
    assert all(len(result["items"]) == 1 for result in replies)
    draft = feed(token, unit) | {"amount": 18}
    stop(client, owner, grant)
    post(client, gran, WRITE, draft, 409)
    assert len(post(client, owner, READ, {"target": key})["items"]) == 1


def test_nursing_duration(client, engine):
    owner, other, _ = bootstrap(client, engine, 8481)
    key = target(items(client, owner, "/v1/managed-children")[0])
    bottle = feed(key)
    ref = post(client, owner, WRITE, bottle)["items"][0]["id"]
    nursing = feed(key) | {"unit": "分钟", "note": "", "feeder": ""}
    for amount in (0, -1, 1.5, 1441, True, "12"):
        post(client, owner, WRITE, nursing | {"amount": amount}, 422)
    post(client, other, WRITE, nursing, 404)
    post(client, owner, WRITE, nursing | {"decision": "merge", "candidate": ref}, 409)
    with ThreadPoolExecutor(2) as pool:
        a, b = pool.map(lambda _: post(client, owner, WRITE, nursing), range(2))
    assert a == b and not a["conflict"]
    assert [r["unit"] for r in a["items"]] == ["分钟", "毫升"]
    yesterday = datetime.now(UTC) - timedelta(days=1)
    old = nursing | {"requestId": str(uuid4()), "occurred": yesterday.isoformat()}
    assert len(post(client, owner, WRITE, old)["items"]) == 3
    midnight = yesterday.replace(hour=0, minute=0, second=0, microsecond=0)
    before = feed(key, "分钟") | {
        "amount": 12,
        "occurred": (midnight - timedelta(minutes=1)).isoformat(),
    }
    after = feed(key, "分钟") | {
        "amount": 12,
        "occurred": (midnight + timedelta(minutes=1)).isoformat(),
    }
    first = post(client, owner, WRITE, before)
    candidate = post(client, owner, WRITE, after)["conflict"]
    assert candidate == first["items"][-1]["id"]
    kept = post(client, owner, WRITE, after | {"decision": "keep", "candidate": candidate})
    assert len(kept["items"]) == 5
    assert all(not row["mergedInto"] for row in kept["items"])
