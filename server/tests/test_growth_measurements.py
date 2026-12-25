from concurrent.futures import ThreadPoolExecutor
from datetime import date
from uuid import uuid4

import pytest
from alembic import command
from alembic.config import Config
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


def test_vaccination(client, engine):
    other, user, _, kid, _ = setup_join(client, engine, 7221)

    def card():
        return client.get("/v1/growth", headers=bearer(user)).json()["items"][0]

    url = "/v1/growth/vaccinations"
    body = {
        "ticket": card()["ticket"],
        "requestId": str(uuid4()),
        "project": "星苗",
        "dose": 2,
        "given": "2025-02-28",
        "clinic": "云门诊",
    }
    for change in [
        {"dose": 0},
        {"given": "2025-02-29"},
        {"given": "2099-01-01"},
        {"project": " "},
        {"clinic": "x\ny"},
    ]:
        post(client, user, url, body | change, 422)
    post(client, other, url, body, 409)

    def send(i):
        return client.post(
            url, headers=bearer(user), json=body | {"requestId": str(uuid4())}
        ).json()

    with ThreadPoolExecutor(2) as pool:
        results = list(pool.map(send, range(2)))
    assert sorted(r["previous"] for r in results) == ["", card()["entries"][0]["fact"]]
    assert len(card()["entries"]) == 1
    second = body | {"dose": 3}
    for _ in range(2):
        assert not client.post(url, headers=bearer(user), json=second).json()["previous"]
    post(client, user, url, second | {"clinic": "另一家"}, 409)
    post(
        client,
        user,
        "/v1/growth",
        {"ticket": body["ticket"], "activity": "vaccine", "amount": 1, "vaccine": 1},
    )
    legacy = body | {"requestId": str(uuid4()), "project": "疫苗A", "dose": 1}
    assert post(client, user, url, legacy)["previous"] == "疫苗 A 第 1 剂"
    with engine.begin() as c:
        c.execute(text("update child_managers set ends_at=now() where child_id=:k"), {"k": kid})
    post(client, user, url, second, 409)


def test_clinic(client, engine):
    other, user, _, kid, _ = setup_join(client, engine, 7228)

    def card(who=user):
        return client.get("/v1/growth", headers=bearer(who)).json()["items"][0]

    url = "/v1/growth/clinic"
    first = {
        "ticket": card()["ticket"],
        "requestId": str(uuid4()),
        "revision": 0,
        "day": "2025-02-04",
    }
    post(client, user, url, first | {"day": "2030-02-29"}, 422)
    post(client, user, url, first)
    post(client, user, url, first)
    post(client, other, url, first, 409)
    assert card(other)["clinicDay"] == ""
    post(client, user, url, first | {"day": "2025-02-07"}, 409)
    edits = [
        first | {"requestId": str(uuid4()), "revision": 1, "day": d}
        for d in ["2025-02-07", "2025-02-08"]
    ]

    def send(body):
        return client.post(url, json=body, headers=bearer(user)).status_code

    with ThreadPoolExecutor(2) as pool:
        codes = list(pool.map(send, edits))
    assert sorted(codes) == [200, 409]
    post(client, user, url, first)
    assert card()["clinicDay"] == edits[codes.index(200)]["day"]
    post(client, user, url, first | {"requestId": str(uuid4()), "revision": 2, "day": ""})
    post(client, user, url, edits[codes.index(200)])
    assert card()["clinicRevision"] == 3 and not card()["clinicDay"] and not card()["entries"]

    cfg = Config("alembic.ini")
    with pytest.raises(RuntimeError, match="门诊"), engine.begin() as conn:
        cfg.attributes["connection"] = conn
        command.downgrade(cfg, "0091")
    with engine.begin() as conn:
        assert conn.scalar(text("select version_num from alembic_version")) == "0092"
        assert conn.execute(
            text(
                "select day from clinic_changes where member_ref=("
                "select member_ref from clinic_changes where operation=:op) order by revision"
            ),
            {"op": first["requestId"]},
        ).scalars().all() == [
            date.fromisoformat(first["day"]),
            date.fromisoformat(edits[codes.index(200)]["day"]),
            None,
        ]
        conn.execute(text("update child_managers set ends_at=now() where child_id=:k"), {"k": kid})
    post(client, user, url, first, 409)
    assert not client.get("/v1/growth", headers=bearer(user)).json()["items"]
