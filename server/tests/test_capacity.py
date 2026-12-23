from concurrent.futures import ThreadPoolExecutor
from datetime import UTC, datetime, timedelta
from uuid import uuid4

from yangyang.identity import capacity

from .support import bearer
from .test_invitations import register


def test_capacity(client, monkeypatch):
    now = datetime(2028, 1, 31, 12, tzinfo=UTC)
    monkeypatch.setattr(capacity, "clock", lambda: now)
    url = "/v1/me/quota/"

    def get(user, path="capacity"):
        return client.get(url + path, headers=user).json()

    def post(user, data):
        return client.post(url + "capacity", headers=user, json=data)

    users = [bearer(register(client, n)) for n in (8921, 8922)]
    receipt = str(uuid4())
    orders = [
        {
            "owner": get(u)["owner"],
            "number": 1,
            "receipt": receipt,
            "extra": 50,
            "months": 1,
            "cents": 300,
        }
        for u in users
    ]
    with ThreadPoolExecutor(2) as pool:
        results = list(pool.map(post, users, orders))
    assert sorted(r.status_code for r in results) == [200, 409]
    i = next(i for i, r in enumerate(results) if r.status_code == 200)
    a, b = users[i], users[1 - i]
    order = orders[i]
    assert post(b, orders[1 - i]).status_code == 409
    assert post(b, order).status_code == 409
    assert get(b)["number"] == 0 and get(b, "usage")["limitBytes"] == 5000
    assert post(a, order | {"cents": 1}).status_code == 409
    assert post(a, order).json() == get(a)
    assert get(a, "usage")["limitBytes"] == 55000
    for n in (91, 92):
        assert client.post(
            url + "samples", headers=a, json={"sample": n, "content": "a" * 3000}
        ).json()["accepted"]
    end = datetime(2028, 2, 29, 12, tzinfo=UTC)
    now = end - timedelta(microseconds=1)
    assert get(a)["active"]
    now = end
    assert not get(a)["active"] and datetime.fromisoformat(get(a)["graceEnd"]) == now + timedelta(
        days=90
    )
    assert get(a, "usage")["limitBytes"] == 5000
    assert not client.post(url + "samples", headers=a, json={"sample": 93, "content": "a"}).json()[
        "accepted"
    ]
    assert client.post(url + "export", headers=a, json={"sample": 91}).status_code == 200
    new = [
        order | {"number": 2, "receipt": str(uuid4()), "extra": 200, "months": 12, "cents": 9000}
        for _ in range(2)
    ]
    with ThreadPoolExecutor(2) as pool:
        results = list(pool.map(post, [a, a], new))
    assert sorted(r.status_code for r in results) == [200, 409]
    latest = get(a)
    assert datetime.fromisoformat(latest["expires"]) == datetime(2029, 2, 28, 12, tzinfo=UTC)
    assert post(a, order).status_code == 409 and get(a) == latest
    assert get(a, "usage")["limitBytes"] == 205000
