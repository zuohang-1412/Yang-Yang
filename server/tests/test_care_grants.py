from concurrent.futures import ThreadPoolExecutor
from datetime import UTC, datetime, timedelta
from uuid import uuid4

import pytest
from sqlalchemy import text

from .support import bearer
from .test_child_registration import CREATE, context, form
from .test_child_roles import actor_id, roles
from .test_elder_invitations import draft, respond, send_elder
from .test_family_relations import graph, node
from .test_invitations import register
from .test_parent_invitations import home, post, setup

OPTIONS = "/v1/care-options"
GRANTS = "/v1/care-grants"
DECIDE = GRANTS + "/decisions"
VIEW = "/v1/care-views"
SAMPLE = "/v1/care-samples"


def items(client, user, url=GRANTS):
    result = client.get(url, headers=bearer(user))
    assert result.status_code == 200, result.text
    return result.json()["items"]


def bootstrap(client, engine, n):
    primary, partner, _ = setup(client, engine, n, combined=False)
    gran = register(client, n + 2)
    respond(client, gran, send_elder(client, primary, draft(client, primary, gran)))
    return primary, partner, gran


def request_for(client, primary, gran, access="record", category="sleep"):
    current = home(client, primary)
    tree = graph(client, primary, current)
    now = datetime.now(UTC)
    return context(current) | {
        "requestId": str(uuid4()),
        "childRef": node(tree, "豆豆")["memberRef"],
        "recipientRef": node(tree, gran["profile"]["nickname"])["memberRef"],
        "category": category,
        "access": access,
        "startsAt": (now - timedelta(seconds=10)).isoformat(),
        "endsAt": (now + timedelta(hours=1)).isoformat(),
    }


def answer(client, viewer, grant, decision="accept", status=200, *, take=True):
    result = post(
        client, viewer, DECIDE, {"grantId": grant["grantId"], "decision": decision}, status
    )
    if take and decision == "accept" and status == 200:
        return post(client, viewer, GRANTS + "/take", {"grantId": grant["grantId"]})
    return result


def test_specific_caregiver_must_accept_and_alone_can_record(client, engine):
    owner, partner, gran = bootstrap(client, engine, 701)
    grandpa = register(client, 704)
    respond(
        client,
        grandpa,
        send_elder(client, owner, draft(client, owner, grandpa, "maternal_grandfather")),
    )
    request = request_for(client, owner, gran)
    assert client.get(GRANTS).status_code == 401
    assert not items(client, partner, OPTIONS) and not items(client, gran, OPTIONS)
    (options,) = items(client, owner, OPTIONS)
    assert options["childName"] == "豆豆"
    assert {p["role"] for p in options["recipients"]} == {
        "maternal_grandmother",
        "maternal_grandfather",
    }
    assert options["childRef"] == request["childRef"]
    assert {p["yangyangId"] for p in options["recipients"]} == {
        gran["profile"]["yangyangId"],
        grandpa["profile"]["yangyangId"],
    }
    post(client, partner, GRANTS, request, 404)
    post(client, gran, GRANTS, request, 404)
    with ThreadPoolExecutor(max_workers=2) as pool:
        grants = list(pool.map(lambda _: post(client, owner, GRANTS, request), range(2)))
    grant = grants[0]
    assert grants[1] == grant and grant["status"] == "pending"
    assert grant["direction"] == "sent" and grant["childName"] == "豆豆"
    url = GRANTS + "/household"
    assert post(client, owner, url, {"familyId": request["familyId"]})["items"] == [grant]
    assert not post(client, gran, url, {"familyId": str(uuid4())})["items"]
    assert not post(client, grandpa, url, {"familyId": request["familyId"]})["items"]
    assert grant["access"] == "record" and grant["category"] == "sleep"
    assert (
        len(items(client, owner)) == 1 and not items(client, partner) and not items(client, grandpa)
    )
    (received,) = items(client, gran)
    assert received == grant | {"direction": "received"}
    assert not ({"familyId", "childRef", "recipientRef", "accountId", "yangyangId"} & set(received))
    scope = {"grantId": grant["grantId"], "category": "sleep"}
    event = int((datetime.now(UTC).timestamp() - 3) * 1000)
    sample = scope | {"requestId": str(uuid4()), "occurredMs": event}
    for bad in [owner, partner, grandpa]:
        answer(client, bad, grant, status=404)
    post(client, gran, VIEW, scope, 409)
    post(client, gran, SAMPLE, sample, 409)
    accepted = answer(client, gran, grant)
    assert accepted["status"] == "accepted"
    assert answer(client, gran, grant) == accepted
    for bad in [owner, partner, grandpa]:
        post(client, bad, SAMPLE, sample, 404)
    post(client, grandpa, VIEW, scope, 404)
    post(client, gran, SAMPLE, sample | {"author": partner["profile"]["nickname"]}, 422)
    post(client, gran, SAMPLE, sample | {"childRef": str(uuid4())}, 422)
    post(client, gran, SAMPLE, sample | {"category": "food"}, 404)
    post(client, gran, VIEW, scope | {"category": "food"}, 404)
    with ThreadPoolExecutor(max_workers=2) as pool:
        saved = list(pool.map(lambda _: post(client, gran, SAMPLE, sample), range(2)))
    assert saved[0] == saved[1]
    assert saved[0]["occurredMs"] == event
    assert datetime.fromisoformat(saved[0]["recordedAt"]).timestamp() * 1000 > event
    for change in (-60000, 60000, 1):
        post(client, gran, SAMPLE, sample | {"occurredMs": event + change}, 409)
    for change in (-60000, 60000):
        invalid = sample | {"occurredMs": event + change, "requestId": str(uuid4())}
        post(client, gran, SAMPLE, invalid, 409)
    assert saved[0]["authorName"] == gran["profile"]["nickname"]
    assert saved[0]["childName"] == "豆豆" and saved[0]["category"] == "sleep"
    for user in [owner, gran]:
        assert post(client, user, VIEW, scope)["samples"] == saved[:1]
    assert not roles(client, gran)
    assert len(home(client, partner)["members"]) == 4


def test_read_only_decline_and_out_of_period(client, engine):
    owner, _, gran = bootstrap(client, engine, 705)
    body = request_for(client, owner, gran, "view", "food")
    first = post(client, owner, GRANTS, body)
    assert answer(client, gran, first, "decline")["status"] == "declined"
    answer(client, gran, first, status=409)
    post(client, gran, VIEW, {"grantId": first["grantId"], "category": "food"}, 409)
    second = post(client, owner, GRANTS, body | {"requestId": str(uuid4())})
    answer(client, gran, second)
    scope = {"grantId": second["grantId"], "category": "food"}
    data = post(client, gran, VIEW, scope)
    assert not data["samples"] and data["category"] == "food"
    post(client, gran, SAMPLE, scope | {"requestId": str(uuid4())}, 403)
    future = post(
        client,
        owner,
        GRANTS,
        request_for(client, owner, gran)
        | {"startsAt": (datetime.now(UTC) + timedelta(minutes=20)).isoformat()},
    )
    answer(client, gran, future, take=False)
    future_scope = {"grantId": future["grantId"], "category": "sleep"}
    post(client, gran, VIEW, future_scope, 409)
    post(client, gran, SAMPLE, future_scope | {"requestId": str(uuid4())}, 409)


def test_eligibility_matches_family_child_and_confirmed_elder(client, engine):
    owner, partner, gran = bootstrap(client, engine, 708)
    initial = home(client, owner)
    old = request_for(client, owner, gran)
    post(client, owner, CREATE, form(client, engine, owner, initial) | {"nickname": "暖暖"})
    body = request_for(client, owner, gran)
    house = home(client, owner)
    other = node(graph(client, owner, house), "暖暖")["memberRef"]
    post(client, owner, GRANTS, old, 409)
    post(client, owner, GRANTS, body | {"childRef": other}, 404)
    for patch in [
        {"category": "medical"},
        {"access": "edit"},
        {"endsAt": body["startsAt"]},
        {"authorName": "阿远"},
    ]:
        post(client, owner, GRANTS, body | patch, 422)
    invite = send_elder(
        client,
        owner,
        draft(
            client,
            owner,
            gran,
            index=next(i for i, c in enumerate(house["children"]) if c["childRef"] == other),
        ),
    )
    post(client, owner, GRANTS, body | {"childRef": other}, 404)
    assert not items(client, gran)
    grant = post(client, owner, GRANTS, body)
    respond(client, gran, invite)
    answer(client, gran, grant)
    assert len(items(client, owner, OPTIONS)) == 2
    assert [g["childName"] for g in items(client, gran)] == ["豆豆"]
    assert not items(client, partner)
    assert not roles(client, gran)


@pytest.mark.parametrize("kind", ["manager", "recipient", "link"])
def test_recheck_before_accept_or_read_and_write(client, engine, kind):
    owner, _, gran = bootstrap(
        client, engine, {"manager": 711, "recipient": 714, "link": 717}[kind]
    )
    grant = post(client, owner, GRANTS, request_for(client, owner, gran))
    pending = post(client, owner, GRANTS, request_for(client, owner, gran, category="food"))
    answer(client, gran, grant)
    scope = {"grantId": grant["grantId"], "category": "sleep"}
    with engine.begin() as conn:
        if kind == "manager":
            conn.execute(
                text("UPDATE child_managers SET ends_at=now() WHERE account_id=:a"),
                {"a": actor_id(conn, owner)},
            )
        if kind == "recipient":
            conn.execute(
                text("UPDATE accounts SET active=false WHERE account_id=:a"),
                {"a": actor_id(conn, gran)},
            )
        if kind == "link":
            conn.execute(
                text("UPDATE elder_invitations SET status='stale' WHERE recipient_id=:a"),
                {"a": actor_id(conn, gran)},
            )
    status = 401 if kind == "recipient" else 409
    answer(client, gran, pending, status=status)
    post(client, gran, VIEW, scope, status)
    post(client, gran, SAMPLE, scope | {"requestId": str(uuid4())}, status)


def test_mismatch_duplicate_and_expired_invitation(client, engine):
    owner, _, gran = bootstrap(client, engine, 720)
    request = request_for(client, owner, gran)
    post(
        client,
        owner,
        GRANTS,
        request | {"endsAt": (datetime.now(UTC) - timedelta(seconds=5)).isoformat()},
        409,
    )
    grant = post(client, owner, GRANTS, request)
    post(client, owner, GRANTS, request | {"category": "food"}, 409)
    post(client, owner, GRANTS, request | {"requestId": str(uuid4())}, 409)
    assert items(client, gran) == [grant | {"direction": "received"}]
    with engine.begin() as conn:
        conn.execute(
            text(
                "UPDATE care_grants SET starts_at=now()-interval '2 hours', ends_at=now()-interval '1 hour' WHERE grant_id=:id"
            ),
            {"id": grant["grantId"]},
        )
    answer(client, gran, grant, status=409)
    assert items(client, gran)[0]["status"] == "expired"


def test_other_household_references_are_not_reusable(client, engine):
    owner, _, gran = bootstrap(client, engine, 723)
    another, _, other_gran = bootstrap(client, engine, 726)
    first = request_for(client, owner, gran)
    second = request_for(client, another, other_gran)
    for key in ("familyId", "childRef", "recipientRef"):
        post(client, owner, GRANTS, first | {key: second[key]}, 404)
    grant = post(client, owner, GRANTS, first)
    answer(client, gran, grant)
    assert not items(client, another) and not items(client, other_gran)
    for viewer in [another, other_gran]:
        post(client, viewer, VIEW, {"grantId": grant["grantId"], "category": "sleep"}, 404)
    with engine.begin() as conn:
        conn.execute(
            text("UPDATE accounts SET active=false WHERE account_id=:a"),
            {"a": actor_id(conn, owner)},
        )
    assert not items(client, gran)
    post(client, gran, VIEW, {"grantId": grant["grantId"], "category": "sleep"}, 409)


def test_simultaneous_accept_and_decline_produce_one_answer(client, engine):
    owner, _, gran = bootstrap(client, engine, 729)
    grant = post(client, owner, GRANTS, request_for(client, owner, gran))

    def decide(action):
        return client.post(
            DECIDE, headers=bearer(gran), json={"grantId": grant["grantId"], "decision": action}
        )

    with ThreadPoolExecutor(max_workers=2) as pool:
        results = list(pool.map(decide, ["accept", "decline"]))
    assert sorted(r.status_code for r in results) == [200, 409]
    result = next(r.json() for r in results if r.status_code == 200)
    assert result["status"] in ("accepted", "declined")
    assert items(client, gran) == [result]
    assert items(client, owner) == [result | {"direction": "sent"}]
