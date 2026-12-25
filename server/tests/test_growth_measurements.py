from concurrent.futures import ThreadPoolExecutor
from uuid import uuid4

from sqlalchemy import text

from .support import bearer
from .test_home_joins import setup_join
from .test_parent_invitations import post


def test_measurements(client, engine):
    other, user, _, kid, _ = setup_join(client, engine, 7217)

    def cards(who):
        return client.get("/v1/growth", headers=bearer(who)).json()["items"]

    url = "/v1/growth/measurements"
    body = {
        "ticket": cards(user)[0]["ticket"],
        "requestId": str(uuid4()),
        "measured": "2025-12-01T07:09+08:00",
        "cm": "102.0",
        "kg": "16.25",
        "confirmed": True,
    }

    def send(_):
        post(client, user, url, body)

    with ThreadPoolExecutor(2) as pool:
        list(pool.map(send, range(2)))
    post(client, user, url, body | {"cm": "103"}, 409)
    post(client, other, url, body, 409)
    assert not cards(other)[0]["entries"]
    for change in [
        {"cm": "", "kg": ""},
        {"cm": "0"},
        {"kg": "12斤"},
        {"kg": "1.2345"},
        {"cm": "301"},
        {"confirmed": False},
        {"measured": "2025-02-29T12:00Z"},
        {"measured": "2099-01-01T12:00+00:00"},
        {"measured": "2025-01-01T12:00"},
    ]:
        post(client, user, url, body | change, 422)
    evening = body | {
        "requestId": str(uuid4()),
        "measured": "2025-12-01T19:09+08:00",
        "cm": "",
        "kg": "16.300",
    }
    post(client, user, url, evening)
    post(client, user, url, evening | {"requestId": str(uuid4()), "kg": "", "cm": "102"})
    rows = cards(user)[0]["entries"]
    assert len(rows) == 3
    assert all(row["recorder"] == "我" for row in rows)
    assert any("体重 未记录" in x["fact"] for x in rows)
    assert any("16.300 kg" in x["fact"] and "19:09" in x["fact"] for x in rows)
    assert any("102.0 cm" in x["fact"] and "07:09" in x["fact"] for x in rows)
    with engine.begin() as c:
        c.execute(text("update child_managers set ends_at=now() where child_id=:k"), {"k": kid})
    assert not cards(user)
    post(client, user, url, body, 409)
