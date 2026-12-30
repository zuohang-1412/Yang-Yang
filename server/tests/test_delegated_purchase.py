from concurrent.futures import ThreadPoolExecutor
from uuid import uuid4

import pytest

from .conftest import isolated_database
from .test_care_grants import GRANTS, answer, bootstrap, post, request_for

LIMIT = "/v1/expenses/delegated"


@pytest.fixture(scope="module")
def engine():
    with isolated_database() as db:
        yield db


def test_weekly_purchase_race_and_regrant(client, engine):
    owner, other, recipient = bootstrap(client, engine, 9701)
    grant = post(client, owner, GRANTS, request_for(client, owner, recipient))
    answer(client, recipient, grant)

    monday = post(
        client,
        owner,
        LIMIT,
        {"grantId": grant["grantId"], "action": "view", "requestId": str(uuid4())},
    )["monday"]

    def act(user, action, **data):
        return post(
            client,
            user,
            LIMIT,
            dict(
                monday=monday,
                grantId=grant["grantId"],
                action=action,
                requestId=str(uuid4()),
                **data,
            ),
        )

    issued = act(owner, "issue")
    ref = issued["authorizationId"]
    first = {
        "monday": monday,
        "grantId": grant["grantId"],
        "action": "record",
        "authorizationId": ref,
        "requestId": str(uuid4()),
        "cents": 8000,
    }
    post(client, other, LIMIT, first, 404)
    result = post(client, recipient, LIMIT, first)
    assert result["remaining"] == 2000
    assert post(client, recipient, LIMIT, first) == result
    with ThreadPoolExecutor(max_workers=2) as pool:
        pair = list(
            pool.map(lambda _: act(recipient, "record", authorizationId=ref, cents=1500), range(2))
        )
    assert sorted(item["status"] for item in pair) == ["pending", "recorded"]
    pending = next(item for item in pair if item["status"] == "pending")
    replay = post(client, recipient, LIMIT, first)
    assert replay["entryId"] == result["entryId"] and replay["status"] == "recorded"
    assert replay["remaining"] == 500
    revoked = act(owner, "revoke", authorizationId=ref)
    renewed = act(owner, "issue", revision=revoked["revision"])
    assert renewed["authorizationId"] != ref
    assert renewed["remaining"] == 500 and not renewed["entries"]
    post(client, recipient, LIMIT, first, 404)
    from sqlalchemy import text

    with engine.connect() as conn:
        audit = conn.scalar(
            text("select journal from purchase_weeks where journal->>'grant'=:id"),
            {"id": grant["grantId"]},
        )
        assert any(
            event["entry"] == result["entryId"] and event["outcome"] == "recorded"
            for event in audit["requests"].values()
        )
    post(
        client,
        owner,
        LIMIT,
        {
            "grantId": grant["grantId"],
            "monday": monday,
            "action": "approve",
            "authorizationId": ref,
            "requestId": str(uuid4()),
            "entryId": pending["entries"][-1]["entryId"],
        },
        404,
    )


def test_temporary_excluded(client, engine):
    from .test_temporary import CLAIM, INVITE, arrange

    owner, _, worker, _, _, body = arrange(client, engine, 9751)
    sent = post(client, owner, INVITE, body)
    grant = sent["invitation"]
    post(client, worker, CLAIM, {"code": sent["code"]})
    answer(client, worker, grant)
    for actor in (owner, worker):
        post(
            client,
            actor,
            LIMIT,
            {"grantId": grant["grantId"], "requestId": str(uuid4()), "action": "view"},
            404,
        )


def test_review_and_expiry(client, engine, monkeypatch):
    from datetime import UTC, datetime, timedelta

    from sqlalchemy import text

    from yangyang.family import delegated

    from .support import bearer
    from .test_care_grants import draft, register, respond, send_elder

    owner, _, recipient = bootstrap(client, engine, 9761)
    other = register(client, 9764)
    respond(
        client,
        other,
        send_elder(client, owner, draft(client, owner, other, "maternal_grandfather")),
    )
    grant = post(client, owner, GRANTS, request_for(client, owner, recipient))
    base = {"grantId": grant["grantId"]}

    def send(user, action, expected=200, **kw):
        return post(
            client, user, LIMIT, base | dict(requestId=str(uuid4()), action=action, **kw), expected
        )

    answer(client, recipient, grant, take=False)
    send(owner, "view", 404)
    post(client, recipient, GRANTS + "/take", base)
    base["monday"] = send(owner, "view")["monday"]
    send(recipient, "view", 404)
    base["authorizationId"] = send(owner, "issue")["authorizationId"]
    from .test_child_roles import actor_id

    with engine.begin() as conn:
        conn.execute(
            text("update people set nickname=:name where account_id=:account"),
            {"name": recipient["profile"]["nickname"], "account": actor_id(conn, other)},
        )
    denied = send(other, "record", 404, cents=1)
    assert denied == {"code": "purchase_unavailable"}
    send(owner, "record", 404, cents=1)
    books = client.get("/v1/expenses", headers=bearer(recipient)).json()
    view = send(recipient, "record", cents=10000)
    assert view["remaining"] == 0
    assert set(view) == {
        "monday",
        "authorizationId",
        "revision",
        "replacing",
        "remaining",
        "entries",
        "status",
        "entryId",
        "expiresAt",
    }
    pending = [send(recipient, "record", cents=n)["entries"][-1] for n in (1, 2)]
    for action, item in zip(("reject", "approve"), pending):
        assert set(item) == {"status", "entryId", "cents"} and item["status"] == "pending"
        send(recipient, action, 404, entryId=item["entryId"])
        decided = send(owner, action, entryId=item["entryId"])
        assert decided["entryId"] == item["entryId"]
        assert decided["status"] == ("approved" if action == "approve" else "rejected")
        send(owner, action, 404, entryId=item["entryId"])
    assert books == client.get("/v1/expenses", headers=bearer(recipient)).json()
    boundary = datetime(2026, 12, 27, 16, tzinfo=UTC)
    week = delegated.week_at
    assert week(boundary - timedelta(microseconds=1))[1] == boundary
    assert week(boundary)[0] == "2026-12-28"
    with monkeypatch.context() as m:
        m.setattr(delegated, "week_at", lambda now: week(now + timedelta(days=7)))
        send(recipient, "record", 404, cents=1)
        send(recipient, "view", 404)
    with engine.begin() as conn:
        conn.execute(
            text("update care_grants set ends_at=clock_timestamp() where grant_id=:id"),
            {"id": base["grantId"]},
        )
    send(recipient, "view", 404)


def test_handover_replacement(client, engine):
    from .test_care_grants import draft, register, respond, send_elder

    owner, _, first = bootstrap(client, engine, 9771)
    second = register(client, 9774)
    respond(
        client,
        second,
        send_elder(client, owner, draft(client, owner, second, "maternal_grandfather")),
    )

    def shift(user):
        grant = post(client, owner, GRANTS, request_for(client, owner, user))
        answer(client, user, grant)
        return grant["grantId"]

    old = shift(first)
    new = shift(second)

    def command(actor, grant, action, status=200, **kw):
        return post(
            client,
            actor,
            LIMIT,
            dict(grantId=grant, requestId=str(uuid4()), action=action, **kw),
            status,
        )

    monday = command(owner, old, "view")["monday"]
    original = command(owner, old, "issue", monday=monday)
    ref = original["authorizationId"]
    command(first, old, "record", monday=monday, authorizationId=ref, cents=8000)
    command(first, old, "record", monday=monday, authorizationId=ref, cents=2100)
    command(owner, new, "issue", 404, monday=monday)
    state = command(owner, new, "view")
    assert state["replacing"] and not state["entries"]
    new_ref = command(owner, new, "issue", monday=monday, revision=state["revision"])[
        "authorizationId"
    ]
    command(first, old, "view", 404)
    command(first, old, "record", 404, monday=monday, authorizationId=ref, cents=1)
    result = command(second, new, "view")
    assert not result["entries"] and result["remaining"] == 2000
    post(client, owner, GRANTS + "/revocations", {"grantId": new})
    command(second, new, "record", 404, monday=monday, authorizationId=new_ref, cents=1)
