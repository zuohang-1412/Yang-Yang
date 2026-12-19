from concurrent.futures import ThreadPoolExecutor
from uuid import uuid4

import pytest
from sqlalchemy import text

from .support import bearer, request_code
from .test_care_grants import GRANTS, SAMPLE, VIEW, answer, bootstrap, items, request_for
from .test_child_roles import actor_id
from .test_parent_invitations import home, post

STOP = GRANTS + "/revocations"


def stop(client, user, grant, status=200):
    return post(client, user, STOP, {"grantId": grant["grantId"]}, status)


def another_device(client, engine, n):
    # 此处仅调整隔离测试 schema 的重发计时。
    with engine.begin() as conn:
        conn.execute(text("UPDATE sms_challenges SET retry_at=now()"))
    return client.post("/v1/sessions", json=request_code(client, n) | {"device": "android"}).json()


@pytest.mark.parametrize("end", ["manual", "expired"])
def test_stop_every_session_without_losing_attribution_or_relationship(client, engine, end):
    n = 751 if end == "manual" else 754
    owner, partner, gran = bootstrap(client, engine, n)
    second = another_device(client, engine, n + 2)
    assert gran["profile"] == second["profile"] and gran["token"] != second["token"]
    family = home(client, owner)
    grant = post(client, owner, GRANTS, request_for(client, owner, gran))
    answer(client, gran, grant)
    scope = {"grantId": grant["grantId"], "category": "sleep"}
    submitted = scope | {"requestId": str(uuid4())}
    offline = scope | {"requestId": str(uuid4())}
    receipt = post(client, gran, SAMPLE, submitted)
    for viewer in [gran, second, owner]:
        assert post(client, viewer, VIEW, scope)["samples"] == [receipt]
    for other in [partner, gran, second]:
        stop(client, other, grant, 404)
    if end == "manual":
        result = stop(client, owner, grant)
        assert result["status"] == "revoked" and result["revokedAt"]
        assert stop(client, owner, grant) == result
        state = "revoked"
    else:
        with engine.begin() as conn:
            conn.execute(
                text(
                    "UPDATE care_grants SET starts_at=now()-interval '2 hours', ends_at=now() WHERE grant_id=:id"
                ),
                {"id": grant["grantId"]},
            )
        state = "expired"
        stop(client, owner, grant, 409)
    for viewer in [gran, second, owner]:
        (card,) = items(client, viewer)
        assert card["status"] == state
        assert bool(card["revokedAt"]) == (end == "manual")
        post(client, viewer, VIEW, scope, 409)
    for viewer in [gran, second]:
        post(client, viewer, SAMPLE, submitted, 409)
        post(client, viewer, SAMPLE, offline, 409)
        answer(client, viewer, grant, status=409)
    assert home(client, owner) == family
    # 再授权的结果不能让旧草稿通过。
    fresh = post(client, owner, GRANTS, request_for(client, owner, gran))
    answer(client, second, fresh)
    assert fresh["grantId"] != grant["grantId"]
    post(client, second, SAMPLE, offline, 409)
    assert not post(client, gran, VIEW, scope | {"grantId": fresh["grantId"]})["samples"]
    with engine.connect() as conn:
        assert conn.scalars(
            text("SELECT author_id FROM care_samples WHERE grant_id=:id"), {"id": grant["grantId"]}
        ).all() == [actor_id(conn, gran)]


def test_withdraw_before_accept_and_leave_other_categories_untouched(client, engine):
    owner, _, gran = bootstrap(client, engine, 757)
    pending = post(client, owner, GRANTS, request_for(client, owner, gran))
    food = post(client, owner, GRANTS, request_for(client, owner, gran, category="food"))
    answer(client, gran, food)
    stop(client, owner, pending)
    answer(client, gran, pending, status=409)
    assert len(items(client, gran)) == 2
    post(
        client,
        gran,
        SAMPLE,
        {"grantId": food["grantId"], "category": "food", "requestId": str(uuid4())},
    )
    assert (
        len(post(client, owner, VIEW, {"grantId": food["grantId"], "category": "food"})["samples"])
        == 1
    )


def test_concurrent_stop_and_write_leave_no_new_access(client, engine):
    owner, _, gran = bootstrap(client, engine, 760)
    grant = post(client, owner, GRANTS, request_for(client, owner, gran))
    answer(client, gran, grant)
    sample = {"grantId": grant["grantId"], "category": "sleep", "requestId": str(uuid4())}
    with ThreadPoolExecutor(max_workers=2) as pool:
        write = pool.submit(client.post, SAMPLE, json=sample, headers=bearer(gran))
        revoke = pool.submit(stop, client, owner, grant)
    assert revoke.result()["status"] == "revoked"
    assert write.result().status_code in (200, 409)
    post(client, gran, SAMPLE, sample, 409)
    with engine.connect() as conn:
        rows = (
            conn.execute(
                text(
                    "SELECT recorded_at<=revoked_at FROM care_samples JOIN care_grants USING(grant_id) WHERE grant_id=:id"
                ),
                {"id": grant["grantId"]},
            )
            .scalars()
            .all()
        )
    assert rows == ([True] if write.result().status_code == 200 else [])
