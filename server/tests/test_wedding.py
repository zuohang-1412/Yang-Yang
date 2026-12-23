from concurrent.futures import ThreadPoolExecutor
from uuid import uuid4

from .support import bearer
from .test_child_registration import pair
from .test_family_relations import LABEL, graph
from .test_invitations import register
from .test_parent_invitations import home, post

READ = "/v1/wedding"
CONFIRM = READ + "/confirm"


def test_wedding(client):
    a, b, h = pair(client, 9860)
    scope = {"familyId": h["familyId"]}
    before = graph(client, a, h)
    first = post(client, a, READ, scope)
    vote = scope | {"relation": first["relation"], "revision": 0, "day": "2020-02-29"}
    stranger = register(client, 9862)
    post(client, stranger, READ, scope, 404)
    post(client, stranger, CONFIRM, vote, 404)
    for day in ["2021-02-29", "9999-01-01", ""]:
        post(client, a, CONFIRM, vote | {"day": day}, 422)
    post(client, a, CONFIRM, vote | {"relation": str(uuid4())}, 409)
    assert post(client, a, CONFIRM, vote)["status"] == "waiting"
    peer = post(client, b, READ, scope)
    assert peer["status"] == "requested" and not peer["myDay"]
    different = vote | {"day": "2021-01-01"}
    conflict = post(client, b, CONFIRM, different)
    assert conflict["status"] == "conflict" and vote["day"] not in str(conflict)
    post(client, b, CONFIRM, vote, 409)
    assert post(client, b, CONFIRM, vote | {"revision": 1})["status"] == "confirmed"
    post(client, b, CONFIRM, different | {"revision": 2}, 409)
    assert home(client, a) == h and graph(client, a, h) == before
    for actor, state, label in [(a, first, "先生"), (b, peer, "爱人")]:
        post(
            client,
            actor,
            LABEL,
            scope | {"rosterVersion": 1, "memberRef": state["partnerRef"], "label": label},
        )
    assert post(client, a, READ, scope)["label"] == "先生"
    assert post(client, b, READ, scope)["label"] == "爱人"
    post(client, a, "/v1/partnership", scope | {"action": "end", "rosterVersion": 1})
    post(client, b, READ, scope, 404)
    post(client, a, CONFIRM, vote, 404)


def test_concurrent_votes(client):
    a, b, h = pair(client, 9863)
    scope = {"familyId": h["familyId"]}
    state = post(client, a, READ, scope)
    vote = scope | {"relation": state["relation"], "day": "2024-01-01", "revision": 0}
    with ThreadPoolExecutor(4) as pool:
        results = list(pool.map(lambda user: post(client, user, CONFIRM, vote), [a, b, a, b]))
    assert all(row["revision"] == 1 for row in results)
    for user in (a, b):
        assert post(client, user, READ, scope)["status"] == "confirmed"


def test_stale_device_and_end_race(client):
    a, b, h = pair(client, 9865)
    scope = {"familyId": h["familyId"]}
    state = post(client, a, READ, scope)
    vote = scope | {"relation": state["relation"], "revision": 0}

    def submit(day):
        return client.post(CONFIRM, json=vote | {"day": day}, headers=bearer(a)).status_code

    with ThreadPoolExecutor(2) as pool:
        assert sorted(pool.map(submit, ["2020-01-01", "2021-01-01"])) == [200, 409]
        day = post(client, a, READ, scope)["myDay"]
        retry = pool.submit(submit, day)
        post(client, b, "/v1/partnership", scope | {"action": "end", "rosterVersion": 1})
        assert retry.result() in (200, 404)
    post(client, a, READ, scope, 404)
