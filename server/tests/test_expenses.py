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
