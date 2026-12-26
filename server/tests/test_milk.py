from concurrent.futures import ThreadPoolExecutor
from datetime import UTC, datetime, timedelta
from uuid import uuid4

import pytest
from alembic import command
from alembic.config import Config
from sqlalchemy import text

from .conftest import isolated_database
from .support import bearer
from .test_care_grants import GRANTS, answer, bootstrap, items, request_for
from .test_feeding import target
from .test_parent_invitations import post
from .test_stop_care import stop


@pytest.fixture
def engine():
    with isolated_database() as db:
        yield db


def test_milk(client, engine):
    owner, partner, gran = bootstrap(client, engine, 8492)
    key = target(items(client, owner, "/v1/managed-children")[0])
    write, read = "/v1/milk-record", "/v1/milk-history"
    body = {
        "target": key,
        "occurred": (datetime.now(UTC) - timedelta(hours=12)).isoformat(),
        "requestId": str(uuid4()),
        "kind": "吸奶",
        "lastSide": "右",
        "leftSeconds": 10,
        "rightSeconds": 20,
        "leftMl": 30,
        "rightMl": 50,
        "batch": "",
        "used": 0,
    }
    post(client, partner, write, body, 404)
    post(client, owner, write, body | {"kind": "亲喂"}, 422)
    with ThreadPoolExecutor(2) as pool:
        first, retry = pool.map(lambda _: post(client, owner, write, body), range(2))
    assert first == retry and len(first["items"]) == 1
    row = first["items"][0]
    assert row["remaining"] == 80
    take = body | {
        "kind": "取用",
        "occurred": datetime.now(UTC).isoformat(),
        "batch": row["id"],
        "lastSide": "",
        "leftSeconds": 0,
        "rightSeconds": 0,
        "leftMl": 0,
        "rightMl": 0,
        "used": 50,
        "requestId": str(uuid4()),
    }
    with ThreadPoolExecutor(2) as pool:
        a, b = pool.map(lambda _: post(client, owner, write, take), range(2))
    assert a == b and a["items"][-1]["remaining"] == 30
    post(client, owner, write, take | {"used": 10}, 409)
    post(client, owner, write, take | {"requestId": str(uuid4())}, 409)
    grant = post(client, owner, GRANTS, request_for(client, owner, gran, category="food"))
    answer(client, gran, grant)
    scope = {"target": grant["grantId"]}
    assert post(client, gran, read, scope)["items"] == []
    post(
        client,
        gran,
        write,
        take
        | scope
        | {"requestId": str(uuid4()), "used": 1, "occurred": datetime.now(UTC).isoformat()},
        409,
    )

    fresh = body | scope | {"requestId": str(uuid4()), "occurred": datetime.now(UTC).isoformat()}
    batch = post(client, gran, write, fresh)["items"][0]["id"]
    assert len(post(client, gran, read, scope)["items"]) == 1
    attempts = [
        take
        | {
            "target": k,
            "requestId": str(uuid4()),
            "batch": batch,
            "occurred": datetime.now(UTC).isoformat(),
        }
        for k in (key, scope["target"])
    ]
    with ThreadPoolExecutor(2) as pool:
        responses = list(
            pool.map(
                lambda pair: client.post(write, json=pair[1], headers=bearer(pair[0])),
                zip((owner, gran), attempts, strict=True),
            )
        )
    assert sorted(r.status_code for r in responses) == [200, 409]
    assert post(client, gran, read, scope)["items"][-1]["remaining"] == 30
    stop(client, owner, grant)
    post(client, gran, read, scope, 409)
    post(client, gran, write, fresh, 409)
    post(client, gran, write, attempts[1], 409)
    assert post(client, owner, read, {"target": key})["items"][1]["remaining"] == 30

    cfg = Config("alembic.ini")
    with pytest.raises(RuntimeError, match="储奶"), engine.begin() as conn:
        cfg.attributes["connection"] = conn
        command.downgrade(cfg, "0093")
    with engine.begin() as conn:
        assert conn.scalar(text("select version_num from alembic_version")) == "0095"
        assert conn.scalar(text("select count(*) from milk_events")) == 4


def test_milk_access(client, engine):
    owner, _, gran = bootstrap(client, engine, 8495)
    key = target(items(client, owner, "/v1/managed-children")[0])
    grant = post(
        client, owner, GRANTS, request_for(client, owner, gran, access="view", category="food")
    )
    answer(client, gran, grant)
    scope = {"target": grant["grantId"]}
    body = {
        "target": key,
        "requestId": str(uuid4()),
        "occurred": datetime.now(UTC).isoformat(),
        "kind": "亲喂",
        "leftSeconds": 1,
        "rightSeconds": 0,
        "lastSide": "左",
        "leftMl": 0,
        "rightMl": 0,
        "batch": "",
        "used": 0,
    }
    post(client, owner, "/v1/milk-record", body)
    assert len(post(client, gran, "/v1/milk-history", scope)["items"]) == 1
    post(client, gran, "/v1/milk-record", body | scope, 403)
    for index in (0, 1, 2):
        parts = key.split("/")
        parts[index] = str(uuid4())
        wrong = {"target": "/".join(parts)}
        post(client, owner, "/v1/milk-history", wrong, 404)
        post(client, owner, "/v1/milk-record", body | wrong, 404)
    with engine.begin() as c:
        c.execute(
            text(
                "UPDATE care_grants SET starts_at=now()-interval '2 hours', ends_at=now()-interval '1 hour' WHERE grant_id=:id"
            ),
            {"id": grant["grantId"]},
        )
        c.execute(
            text("UPDATE child_managers SET ends_at=now() WHERE authorization_ref=:auth"),
            {"auth": key.split("/")[-1]},
        )
    post(client, gran, "/v1/milk-history", scope, 409)
    post(client, owner, "/v1/milk-record", body, 404)
