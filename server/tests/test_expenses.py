from concurrent.futures import ThreadPoolExecutor
from uuid import uuid4

from .support import bearer
from .test_child_registration import pair
from .test_families import ACCEPT, send
from .test_invitations import register
from .test_parent_invitations import post

URL = "/v1/expenses"


def test_expenses(client):
    a, b, h = pair(client, 9884)
    x = register(client, 9886)

    def books(user):
        return client.get(URL, headers=bearer(user)).json()["books"]

    book = books(a)[0]
    body = {
        "author": book["owner"],
        "relation": book["relation"],
        "operation": str(uuid4()),
        "label": "车票",
        "cents": 12000,
        "ownPaid": 7000,
        "peerPaid": 5000,
        "beneficiary": "peer",
        "uses": [{"label": "旅行", "cents": 8000}, {"label": "餐饮", "cents": 4000}],
    }
    for u in (x, b):
        post(client, u, URL, body, 404)
    for patch in [
        {"ownPaid": 6999},
        {"uses": body["uses"][:1]},
        {"cents": 12000.0},
        {"peerPaid": -1},
        {"label": " "},
        {"label": "👍🏽" * 30},
        {"uses": [{"label": "👍🏽" * 30, "cents": 12000}]},
    ]:
        post(client, a, URL, body | patch, 422)

    def submit(data):
        return client.post(URL, json=data, headers=bearer(a)).status_code

    with ThreadPoolExecutor(4) as pool:
        assert list(pool.map(submit, [body] * 4)) == [200] * 4
        assert books(b)[0]["entries"] == [body]
        assert submit(body | {"label": "改名"}) == 409
        assert submit(body | {"operation": str(uuid4())}) == 200
        race = body | {
            "operation": str(uuid4()),
            "cents": 1,
            "ownPaid": 1,
            "peerPaid": 0,
            "uses": [{"label": "旅行", "cents": 1}],
        }
        pending = pool.submit(submit, race)
        post(
            client,
            b,
            "/v1/partnership",
            {"familyId": h["familyId"], "action": "end", "rosterVersion": 1},
        )
        status = pending.result()
        assert status in (200, 404)
    assert submit(body) == 200 and submit(race) == status
    assert submit(body | {"operation": str(uuid4())}) == 404
    assert books(x) == []
    post(client, x, ACCEPT, send(client, a, x))
    assert submit(body) == 200
    assert submit(body | {"operation": str(uuid4())}) == 404
    assert books(x)[0]["entries"] == []
    assert books(a)[0]["active"] and not books(a)[0]["entries"]
    for who in (a, b):
        old = books(who)[-1]
        assert not old["active"]
        assert sum(r["cents"] for r in old["entries"]) == 24000 + (status == 200)


def test_refunds(client):
    a, b, h = pair(client, 9890)
    x = register(client, 9892)

    def book(user):
        return client.get(URL, headers=bearer(user)).json()["books"][0]

    first, second = book(a), book(b)
    ticket = {
        "author": first["owner"],
        "relation": first["relation"],
        "operation": str(uuid4()),
        "label": "车票",
        "cents": 30000,
        "ownPaid": 30000,
        "peerPaid": 0,
        "beneficiary": "both",
        "uses": [{"label": "旅行", "cents": 30000}],
    }
    post(client, a, URL, ticket)
    refund = {
        "author": second["owner"],
        "relation": first["relation"],
        "operation": str(uuid4()),
        "originalAuthor": ticket["author"],
        "originalOperation": ticket["operation"],
        "cents": 5000,
    }

    def send_refund(data, user=b):
        return client.post(URL + "/refunds", headers=bearer(user), json=data).status_code

    assert send_refund(refund, x) == 404
    assert send_refund(refund | {"originalAuthor": second["owner"]}) == 404
    post(client, b, URL, ticket | {"author": second["owner"]})
    for n in [0, -1, 0.5, True]:
        assert send_refund(refund | {"cents": n}) == 422
    with ThreadPoolExecutor(4) as pool:
        assert list(pool.map(send_refund, [refund] * 4)) == [200] * 4
        assert send_refund(refund | {"cents": 1}) == 409
        assert send_refund(refund | {"operation": str(uuid4())}) == 200
        for user in (a, b):
            rows = book(user)["refunds"]
            assert len(rows) == 2 and len({r["operation"] for r in rows}) == 2
            assert all(r["originalAuthor"] == ticket["author"] for r in rows)
            assert 30000 - sum(r["cents"] for r in rows) == 20000
            assert ticket in book(user)["entries"]

        def fresh(n):
            return refund | {"operation": str(uuid4()), "cents": n}

        assert sorted(pool.map(send_refund, [fresh(19999), fresh(19999)])) == [200, 409]
        assert send_refund(fresh(2)) == 409
        assert send_refund(fresh(1)) == 200
        assert send_refund(fresh(1)) == 409
        assert send_refund(fresh(30000) | {"originalAuthor": second["owner"]}) == 200
    unspent = ticket | {"operation": str(uuid4())}
    post(client, a, URL, unspent)
    post(
        client,
        b,
        "/v1/partnership",
        {"familyId": h["familyId"], "action": "end", "rosterVersion": 1},
    )
    assert send_refund(refund) == 200 and send_refund(fresh(1)) == 404
    assert not book(b)["active"] and len(book(b)["refunds"]) == 5
    post(client, x, ACCEPT, send(client, a, x))
    new = book(a)
    assert new["refunds"] == book(x)["refunds"] == []
    assert send_refund(fresh(1) | {"author": new["owner"], "relation": new["relation"]}, a) == 404
    for identity, user in [(second, b), (new, a)]:
        attempt = fresh(1) | {
            "author": identity["owner"],
            "relation": identity["relation"],
            "originalAuthor": first["owner"] if user == b else new["owner"],
            "originalOperation": unspent["operation"],
        }
        assert send_refund(attempt, user) == 404
    assert book(x)["refunds"] == [] and len(book(b)["refunds"]) == 5
