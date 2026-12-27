from concurrent.futures import ThreadPoolExecutor
from datetime import UTC, datetime, timedelta
from uuid import uuid4

import pytest
from sqlalchemy import text

from .conftest import isolated_database
from .support import bearer
from .test_care_grants import answer, items
from .test_families import families
from .test_family_relations import graph
from .test_feeding import target
from .test_parent_invitations import home, post, public, setup
from .test_sleep import READ, WRITE, sleep
from .test_stop_care import stop

INVITE = "/v1/temporary-care"
CLAIM = INVITE + "/claim"
MANAGED = "/v1/managed-children"


@pytest.fixture(scope="module")
def engine():
    with isolated_database() as db:
        yield db


def arrange(client, engine, n):
    owner, partner, _ = setup(client, engine, n)
    worker, wrong, _ = setup(client, engine, n + 2)
    (child,) = items(client, owner, MANAGED)
    now = datetime.now(UTC)
    body = {k: child[k] for k in ("familyId", "childRef", "rosterVersion")} | {
        "recipientRef": child["authorizationRef"],
        "publicId": public(worker),
        "requestId": str(uuid4()),
        "category": "sleep",
        "access": "record",
        "startsAt": (now - timedelta(seconds=10)).isoformat(),
        "endsAt": (now + timedelta(hours=1)).isoformat(),
        "historyMs": int((now - timedelta(hours=2)).timestamp() * 1000),
    }
    return owner, partner, worker, wrong, child, body


def test_temporary(client, engine):
    owner, partner, worker, wrong, child, body = arrange(client, engine, 9311)
    from .test_elder_invitations import KINDS, counts, respond, send_elder
    from .test_elder_invitations import draft as invitation_draft
    from .test_invitations import register
    from .test_parent_invitations import decide, invitation

    decide(client, partner, invitation(client, partner), "father")
    elders = []
    for n, kind in enumerate(KINDS, 9315):
        elder = register(client, n)
        elders.append(elder)
        respond(
            client, elder, send_elder(client, owner, invitation_draft(client, owner, elder, kind))
        )
    before = home(client, owner)
    body["rosterVersion"] = before["rosterVersion"]
    assert counts(engine, before)[:2] == (7, 6)
    post(client, elders[0], INVITE, body, 409)
    unrelated = families(client, worker)
    for actor in (partner, worker, wrong):
        post(
            client,
            actor,
            INVITE,
            body | {"publicId": public(owner) if actor == worker else public(worker)},
            409,
        )
    post(client, owner, INVITE, body | {"familyId": unrelated[0]["familyId"]}, 409)
    post(client, owner, INVITE, body | {"publicId": public(partner)}, 409)
    sent = post(client, owner, INVITE, body)
    assert sent == post(client, owner, INVITE, body)
    g = sent["invitation"]
    token = g["grantId"]
    assert g["claimUntil"] and not items(client, worker)
    preview = post(client, worker, "/v1/me/closure/preview", {"password": "fictional-test-9313"})
    assert token[-6:] not in str(preview)
    answer(client, worker, g, status=409)
    code = {"code": sent["code"]}
    post(client, wrong, CLAIM, code, 404)
    with ThreadPoolExecutor(2) as pool:
        replies = list(
            pool.map(lambda _: client.post(CLAIM, json=code, headers=bearer(worker)), range(2))
        )
    assert sorted(r.status_code for r in replies) == [200, 404]
    assert not items(client, owner)[0]["claimUntil"]
    post(client, worker, READ, {"target": token}, 409)
    answer(client, worker, g)
    assert home(client, owner) == before and families(client, worker) == unrelated
    assert counts(engine, before)[:2] == (7, 6)
    assert all(not items(client, elder) for elder in elders)
    graph(client, worker, before, 404)
    assert items(client, worker, MANAGED)[0]["familyId"] == unrelated[0]["familyId"]
    post(client, worker, READ, {"target": target(child)}, 404)
    post(client, worker, "/v1/feed-history", {"target": token}, 404)
    post(client, worker, "/v1/care-checklist", {"grantId": token}, 404)
    post(client, wrong, READ, {"target": token}, 404)
    post(client, worker, "/v1/bowel-history", {"target": token}, 404)
    post(client, worker, "/v1/medication-history", {"target": token}, 404)
    draft = sleep(token)
    with ThreadPoolExecutor(2) as pool:
        a, b = pool.map(lambda _: post(client, worker, WRITE, draft), range(2))
    assert a == b == post(client, owner, READ, {"target": target(child)})
    assert len(a["items"]) == 1 and a["items"][0]["author"] == worker["profile"]["nickname"]
    stop(client, owner, g)
    assert not items(client, worker)
    post(client, worker, WRITE, sleep(token), 409)
    assert post(client, owner, READ, {"target": target(child)}) == a


def test_expiry(client, engine):
    owner, _, worker, _, child, body = arrange(client, engine, 9321)

    def issue():
        return post(client, owner, INVITE, body | {"requestId": str(uuid4())})

    def age(sent):
        with engine.begin() as conn:
            conn.execute(
                text(
                    "UPDATE care_grants SET created_at=now()-interval '10 minutes' WHERE grant_id=:id"
                ),
                {"id": sent["invitation"]["grantId"]},
            )

    first = issue()
    age(first)
    assert items(client, owner)[0]["status"] == "expired"
    post(client, worker, CLAIM, {"code": first["code"]}, 404)
    second = issue()
    g = post(client, worker, CLAIM, {"code": second["code"]})
    age(second)
    assert items(client, worker)[0]["status"] == "pending"
    answer(client, worker, g, "decline")
    assert not items(client, worker)
    answer(client, worker, g, status=409)
    third = issue()
    g = post(client, worker, CLAIM, {"code": third["code"]})
    answer(client, worker, g)
    draft = sleep(g["grantId"])
    with engine.begin() as conn:
        conn.execute(
            text("UPDATE care_grants SET ends_at=now() WHERE grant_id=:id"), {"id": g["grantId"]}
        )
    post(client, worker, WRITE, draft, 409)
    assert not items(client, worker)
    fourth = issue()
    g = post(client, worker, CLAIM, {"code": fourth["code"]})
    answer(client, worker, g)
    with engine.begin() as conn:
        conn.execute(
            text(
                "UPDATE child_managers SET authorization_ref=gen_random_uuid() WHERE authorization_ref=:ref"
            ),
            {"ref": child["authorizationRef"]},
        )
    assert not items(client, worker)
    post(client, worker, READ, {"target": g["grantId"]}, 409)


def test_history_and_private_spaces(client, engine):
    import json
    from datetime import timezone

    from .test_backups import manifest
    from .test_feeding import feed

    owner, _, worker, _, child, body = arrange(client, engine, 9331)

    def snapshot():
        return [
            client.get(url, headers=bearer(worker)).json()
            for url in ("/v1/families", "/v1/spaces", "/v1/life", "/v1/expenses", "/v1/me/records")
        ]

    before = snapshot()
    diary = {"kind": "diary", "record": str(uuid4())}
    record = diary | {
        "version": 0,
        "payload": json.dumps(
            {
                "author": public(owner),
                "body": "仅本人可见",
                "photo": "",
                "subject": "自己",
                "time": "2026-12-23T09:00:00",
                "date": False,
            }
        ),
    }
    assert (
        client.put(
            "/v1/me/records", headers=bearer(owner), json={"items": [record], "importing": True}
        ).status_code
        == 200
    )
    midnight = (datetime.now(timezone(timedelta(hours=8))) - timedelta(days=1)).replace(
        hour=0, minute=0, second=0, microsecond=0
    )
    for delta in (-1, 0):
        post(
            client,
            owner,
            "/v1/feed-record",
            feed(target(child))
            | {
                "occurred": (midnight + timedelta(seconds=delta)).isoformat(),
                "amount": 120 + delta,
            },
        )
    body.update(category="food", historyMs=int(midnight.timestamp() * 1000))
    post(client, owner, INVITE, body | {"historyMs": body["historyMs"] - 7 * 86400000}, 422)
    sent = post(client, owner, INVITE, body)
    grant = post(client, worker, CLAIM, {"code": sent["code"]})
    answer(client, worker, grant)
    key = grant["grantId"]
    visible = post(client, worker, "/v1/feed-history", {"target": key})
    assert [i["amount"] for i in visible["items"]] == [120]
    post(client, worker, "/v1/feed-record", feed(key) | {"occurred": midnight.isoformat()}, 409)
    assert snapshot() == before
    post(client, worker, "/v1/me/records/read", diary, 404)
    assert post(
        client,
        worker,
        "/v1/me/records/overview",
        {"startMs": 1797984000000, "endMs": 1798070400000},
    ) == {"todayTasks": 0, "tasks": [], "recent": []}
    space = items(client, owner, "/v1/spaces")[0]
    post(
        client,
        worker,
        "/v1/photos/list",
        {"family": space["familyId"], "member": space["member"]},
        403,
    )
    post(
        client,
        worker,
        "/v1/backups",
        manifest(owner, b"z" * 262144, child["familyId"]) | {"action": "get"},
        403,
    )


@pytest.mark.parametrize("temporary", [False, True])
def test_binding_ends_care_scope(client, engine, temporary):
    from .support import credentials
    from .test_binding import URL
    from .test_care_grants import GRANTS, SAMPLE, VIEW, bootstrap, request_for
    from .test_child_roles import actor_id

    if temporary:
        owner, _, worker, _, _, body = arrange(client, engine, 9530)
        sent = post(client, owner, INVITE, body)
        post(client, worker, CLAIM, {"code": sent["code"]})
        g = sent["invitation"]
    else:
        owner, _, worker = bootstrap(client, engine, 9540)
        g = post(client, owner, GRANTS, request_for(client, owner, worker))
    scope = {"grantId": g["grantId"], "category": "sleep"}
    sample = scope | {
        "requestId": str(uuid4()),
        "occurredMs": int(datetime.now(UTC).timestamp() * 1000) - 1000,
    }
    answer(client, worker, g, take=False)
    post(client, worker, VIEW, scope)
    post(client, worker, SAMPLE, sample, 409)
    post(client, worker, GRANTS + "/take", {"grantId": g["grantId"]})
    post(client, worker, SAMPLE, sample)
    with engine.begin() as c:
        a = actor_id(c, owner)
        k = c.scalar(text("select child_id from child_managers where account_id=:a"), {"a": a})
        c.execute(
            text(
                "insert into guardian_verifications(child_id,account_id,state,version,verified_at) values (:k,:a,'verified',1,now()) on conflict do nothing"
            ),
            {"k": k, "a": a},
        )
        c.execute(
            text(
                "update child_origins set birth_date=current_date-interval '8 years' where child_id=:k"
            ),
            {"k": k},
        )
    ref = client.get("/v1/home-joins", headers=bearer(owner)).json()["choices"][0]["authorization"]
    start = post(client, owner, URL, {"authorization": ref})
    login = credentials(9561 if temporary else 9562)
    result = client.post(
        URL + "/accept",
        json={
            "ref": start["ref"],
            "code": start["code"],
            "existing": False,
            "consent": True,
            "phone": login["phone"],
            "password": login["password"],
        },
    )
    assert (
        post(
            client,
            owner,
            URL + "/review",
            {"ref": start["ref"], "target": result.json()["target"], "approve": True},
        )["status"]
        == "bound"
    )
    with engine.begin() as c:
        assert (
            c.scalar(
                text("select status from care_grants where grant_id=:g and ends_at>now()"),
                {"g": g["grantId"]},
            )
            == "accepted"
        )
    post(client, worker, VIEW, scope, 409)
    post(client, worker, SAMPLE, sample, 409)
    assert not items(client, worker)
    child = client.post("/v1/sessions", json=login).json()
    device = client.get("/v1/devices", headers=bearer(child)).json()["here"]
    post(
        client,
        child,
        "/v1/devices",
        {"password": login["password"], "code": device["code"], "recover": True},
    )

    def check():
        manager, history = items(client, child, "/v1/family-permissions")
        assert manager["kind"] == "家长协助"
        assert history["kind"] == "家人照护" and history["name"] == worker["profile"]["nickname"]
        assert "绑定账号" in history["scope"] and "现在不能查看或代记" in history["scope"]
        assert "睡眠" in history["scope"] and not history["mine"]
        assert ("临时照护" in history["scope"]) == temporary
        post(
            client,
            child,
            "/v1/family-permissions",
            {"token": history["token"], "revision": 0, "adjust": True},
            409,
        )

    check()
    with engine.begin() as c:
        c.execute(text("delete from guardian_verifications where child_id=:k"), {"k": k})
    check()
